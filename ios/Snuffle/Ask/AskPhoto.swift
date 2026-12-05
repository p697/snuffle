import AVFoundation
import ImageIO
import PhotosUI
import SnuffleKit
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

struct AskPhotoButton: View {
    @Binding var photos: [AskPhoto]
    @Binding var loading: Bool
    @State private var panel = false
    /// Chosen in the panel; the camera opens once the panel has gone.
    @State private var wantsCamera = false
    @State private var camera = false
    @State private var selection: [PhotosPickerItem] = []
    @State private var capture: UIImage?
    @State private var problem: Problem?
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase

    private enum Problem { case camera, permission, image }

    var body: some View {
        Button { panel = true } label: {
            Image(systemName: "plus")
                .font(.navIcon)
                .foregroundStyle(Palette.ink)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("添加照片"))
        .accessibilityIdentifier("askAddPhoto")
        .sheet(isPresented: $panel, onDismiss: {
            if wantsCamera { Task { await openCamera() } }
            wantsCamera = false
        }) {
            AskPhotoPanel(limit: max(1, AskPhoto.limit - photos.count)) {
                wantsCamera = true
                panel = false
            } add: { items in
                selection = items
                panel = false
            }
        }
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
        .alert(problem == .image ? Text("读不出这张图片") : Text("相机不可用"), isPresented: Binding(
            get: { problem != nil && phase == .active }, set: { if !$0 { problem = nil } }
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

/// The plus's half sheet: the camera, then the library inline (the system's picker, so no library permission), picked
/// in order and added in one go. Pull it up for the whole library.
private struct AskPhotoPanel: View {
    var limit: Int
    var camera: () -> Void
    var add: ([PhotosPickerItem]) -> Void
    @State private var picked: [PhotosPickerItem] = []

    var body: some View {
        // Full height only: in a medium sheet the loaded inline picker lays itself out over the whole screen and
        // blanks the page above. The bar sits at the bottom, under the thumb.
        VStack(spacing: 0) {
            GeometryReader { space in
                PhotosPicker(selection: $picked, maxSelectionCount: limit, selectionBehavior: .continuousAndOrdered,
                             matching: .images) {
                    EmptyView()
                }
                .photosPickerStyle(.inline)
                .photosPickerDisabledCapabilities(.selectionActions)
                .photosPickerAccessoryVisibility(.hidden, edges: .all)
                .frame(width: space.size.width, height: space.size.height)
            }
            .clipped()
            bar
        }
        .presentationBackground(Palette.card)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private var bar: some View {
        HStack {
            Button(action: camera) {
                Label("拍照", systemImage: "camera")
                    .font(.system(size: 15, weight: .semibold))
                    .padding(.horizontal, 16)
                    .frame(height: 44)
                    .background(Palette.track, in: Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.ink)
            .accessibilityIdentifier("askPhotoCamera")
            Spacer()
            Button { add(picked) } label: {
                HStack(spacing: 6) {
                    Text("添加")
                    if !picked.isEmpty { Text(verbatim: Format.number(picked.count)).monospacedDigit() }
                }
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(Palette.paper)
                .padding(.horizontal, 20)
                .frame(height: 44)
                .background(Palette.ink.opacity(picked.isEmpty ? 0.22 : 1), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(picked.isEmpty)
            .accessibilityIdentifier("askPhotoAdd")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}
