import AVFoundation
import ImageIO
import PhotosUI
import SwiftUI

/// A rendered JPEG without the source metadata. Ten JPEGs fit alongside the text and
/// tools in the model route's 4 MiB envelope, including photos used for follow-ups.
nonisolated struct AskPhoto: Transferable, Identifiable {
    static let limit = 10
    let id = UUID()
    static let byteLimit = 192 * 1024
    let jpeg: Data

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { file in
            guard let source = CGImageSourceCreateWithURL(file.file as CFURL, nil),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: 1600
                  ] as CFDictionary) else { throw CocoaError(.fileReadCorruptFile) }
            return try Self(image: UIImage(cgImage: thumbnail))
        }
    }

    init(image: UIImage) throws {
        guard image.size.width > 0, image.size.height > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        format.preferredRange = .standard
        for edge in [1600, 1200, 900, 640] {
            let scale = min(1, CGFloat(edge) / max(image.size.width, image.size.height))
            let size = CGSize(width: max(1, (image.size.width * scale).rounded()), height: max(1, (image.size.height * scale).rounded()))
            let pixels = UIGraphicsImageRenderer(size: size, format: format).image { context in
                UIColor.white.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                image.draw(in: CGRect(origin: .zero, size: size))
            }
            for quality in [0.84, 0.62] {
                if let data = pixels.jpegData(compressionQuality: quality), data.count <= Self.byteLimit {
                    jpeg = data
                    return
                }
            }
        }
        throw CocoaError(.fileReadCorruptFile)
    }
}

struct AskAttachmentMenu: View {
    @Binding var photos: [AskPhoto]
    @Binding var loading: Bool
    var canAttachData: Bool
    var attachData: () -> Void

    private var canAddPhotos: Bool { !loading && photos.count < AskPhoto.limit }

    @State private var library = false
    @State private var camera = false
    @State private var selection: [PhotosPickerItem] = []
    @State private var capture: UIImage?
    @State private var problem: Problem?
    @Environment(\.openURL) private var openURL

    private enum Problem { case camera, permission, image }

    var body: some View {
        Menu {
            Button("拍照", image: .attachCamera) { Task { await openCamera() } }
                .disabled(!canAddPhotos)
                .accessibilityIdentifier("askPhotoCamera")
            Button("从相册选", image: .attachPhotoLibrary) { library = true }
                .disabled(!canAddPhotos)
                .accessibilityIdentifier("askPhotoLibrary")
            Button("附上图表或数字", image: .attachChart, action: attachData)
                .disabled(!canAttachData)
                .accessibilityIdentifier("askAttach")
        } label: {
            Group {
                if loading { ProgressView() }
                else { Image(systemName: "plus").font(.navIcon) }
            }
            .foregroundStyle(Palette.ink)
            .frame(width: 36, height: 36)
            .background(Palette.pill, in: Circle())
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .menuOrder(.fixed)
        .buttonStyle(.plain)
        .disabled(!canAddPhotos && !canAttachData)
        .accessibilityLabel(Text("附上"))
        .accessibilityIdentifier("askAddAttachment")
        .photosPicker(isPresented: $library, selection: $selection, maxSelectionCount: max(1, AskPhoto.limit - photos.count),
                      selectionBehavior: .ordered, matching: .images)
        .fullScreenCover(isPresented: $camera) {
            CameraPicker(allowsEditing: false) { image in
                camera = false
                capture = image
                loading = image != nil
            }
            .ignoresSafeArea()
        }
        .onChange(of: selection) { _, items in if !items.isEmpty { loading = true } }
        .task(id: selection) {
            guard !selection.isEmpty else { return }
            var failed = false
            for item in selection.prefix(AskPhoto.limit - photos.count) {
                let image = try? await item.loadTransferable(type: AskPhoto.self)
                guard !Task.isCancelled else { return }
                if let image { photos.append(image) } else { failed = true }
            }
            selection = []
            loading = false
            if failed { problem = .image }
        }
        .task(id: capture) {
            guard let capture else { return }
            let result = await Task.detached(priority: .userInitiated) { try? AskPhoto(image: capture) }.value
            guard !Task.isCancelled else { return }
            if let result, photos.count < AskPhoto.limit { photos.append(result) } else { problem = .image }
            self.capture = nil
            loading = false
        }
        // The system camera prompt can briefly deactivate the scene after returning
        // its decision. Keep the alert presented until the person dismisses it.
        .alert(problem == .image ? Text("读不出这张图片") : Text("相机不可用"), isPresented: Binding(
            get: { problem != nil }, set: { if !$0 { problem = nil } }
        )) {
            if problem == .permission {
                Button("设置") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
            }
            Button("好", role: .cancel) {}
        }
    }

    private func openCamera() async {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .video) else { problem = .permission; return }
        case .authorized:
            break
        default:
            problem = .permission
            return
        }
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else { problem = .camera; return }
        camera = true
    }
}
