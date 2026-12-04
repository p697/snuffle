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

struct AskPhotoButton: View {
    @Binding var photos: [AskPhoto]
    @Binding var loading: Bool
    @State private var menu = false
    @State private var next: Source?
    @State private var library = false
    @State private var camera = false
    @State private var selection: [PhotosPickerItem] = []
    @State private var capture: UIImage?
    @State private var problem: Problem?
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase

    private enum Source { case camera, photos }
    private enum Problem { case camera, permission, image }

    var body: some View {
        Button { menu = true } label: {
            Image(systemName: "plus")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(Palette.ink)
                .frame(width: 36, height: 36)
                .background(Palette.pill, in: Circle())
                .frame(width: 44, height: 46)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .popover(isPresented: $menu, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 0) {
                row(String(localized: "相机"), icon: "camera", source: .camera)
                row(String(localized: "照片"), icon: "photo", source: .photos)
            }
            .padding(8)
            .presentationCompactAdaptation(.popover)
            .onDisappear {
                switch next {
                case .camera: Task { await openCamera() }
                case .photos: library = true
                case nil: break
                }
                next = nil
            }
        }
        .accessibilityLabel(Text("添加照片"))
        .accessibilityIdentifier("askAddPhoto")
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
        .alert(problem == .image ? Text("读不出这张图片") : Text("相机不可用"), isPresented: Binding(
            get: { problem != nil && phase == .active }, set: { if !$0 { problem = nil } }
        )) {
            if problem == .permission {
                Button("设置") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
            }
            Button("好", role: .cancel) {}
        }
    }

    private func row(_ label: String, icon: String, source: Source) -> some View {
        Button {
            next = source
            menu = false
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.body.weight(.medium))
                    .frame(width: 34, height: 34)
                    .background(Palette.pill, in: Circle())
                Text(label)
                    .font(.body.weight(.medium))
            }
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 8)
            .frame(minWidth: 192, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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

struct AskPhotoThumbnail: View {
    let data: Data
    let size: CGFloat
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "photo").foregroundStyle(Palette.mute)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .accessibilityLabel(Text("照片"))
        .task(id: data) {
            let thumbnail = await Task.detached(priority: .utility) { [data, size] in
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceThumbnailMaxPixelSize: Int(size * 3)
                      ] as CFDictionary) else { return nil as UIImage? }
                return UIImage(cgImage: cgImage)
            }.value
            if !Task.isCancelled { image = thumbnail }
        }
    }
}

struct AskTurnPhoto: View {
    let id: UUID
    let index: Int
    @Environment(AskStore.self) private var ask
    @State private var data: Data?
    @State private var expanded = false

    var body: some View {
        Group {
            if let data {
                Button { expanded = true } label: {
                    AskPhotoThumbnail(data: data, size: 108)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("askSentPhoto")
                .fullScreenCover(isPresented: $expanded) {
                    if let image = UIImage(data: data) {
                        AskImageViewer(images: [.init(id: id.uuidString, image: image)], start: 0)
                    }
                }
            } else {
                Image(systemName: "photo").accessibilityLabel(Text("照片"))
            }
        }
        .task(id: id) {
            let url = ask.photoURL(id, index)
            data = await Task.detached(priority: .utility) { try? Data(contentsOf: url) }.value
        }
    }
}
