import Photos
import SwiftUI
import UniformTypeIdentifiers

/// All destinations receive the JPEG or PNG stored with the conversation.
nonisolated struct AskPictureFile: Transferable {
    let bytes: Data
    var type: UTType { bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? .png : .jpeg }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { (file: Self) in file.bytes }
            .exportingCondition { $0.type == .png }
        DataRepresentation(exportedContentType: .jpeg) { (file: Self) in file.bytes }
            .exportingCondition { $0.type == .jpeg }
    }

    init(_ bytes: Data) { self.bytes = bytes }

    func saveToPhotos() async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: bytes, options: nil)
        }
    }
}

@Observable final class AskPictureActions {
    enum Action { case copy, photos, files }
    var busy = false
    var message: String?
    var permissionDenied = false
    var exporting = false
    var file: AskPictureFile?

    func run(_ action: Action, source: AskPicture, store: AskStore) {
        guard !busy else { return }
        busy = true
        message = nil
        Task {
            defer { busy = false }
            guard let bytes = await source.data(from: store) else {
                message = String(localized: "读不出这张图片")
                return
            }
            let picture = AskPictureFile(bytes)
            switch action {
            case .copy:
                UIPasteboard.general.setData(bytes, forPasteboardType: picture.type.identifier)
                message = String(localized: "已复制")
            case .photos:
                let permission = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                guard permission == .authorized || permission == .limited else {
                    permissionDenied = true
                    return
                }
                do {
                    try await picture.saveToPhotos()
                    message = String(localized: "已保存")
                } catch {
                    message = String(localized: "无法保存照片")
                }
            case .files:
                file = picture
                exporting = true
            }
        }
    }
}

struct AskPictureMenu: View {
    let preview: AskPicturePreview
    let actions: AskPictureActions
    @Environment(AskStore.self) private var store

    var body: some View {
        Group {
            Button("存储到照片", systemImage: "square.and.arrow.down") { perform(.photos) }
            Button("存储到文件", systemImage: "folder") { perform(.files) }
            Button("复制", systemImage: "doc.on.doc") { perform(.copy) }
                .accessibilityIdentifier("askPictureCopy")
        }
        .disabled(actions.busy || preview.failed)
    }

    private func perform(_ action: AskPictureActions.Action) {
        actions.run(action, source: preview.source, store: store)
    }
}

struct AskPictureFeedback: ViewModifier {
    @Bindable var actions: AskPictureActions
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content
            .overlay {
                if actions.busy || actions.message != nil {
                    Group {
                        if let message = actions.message {
                            Text(message).font(.subheadline.weight(.medium))
                        } else { ProgressView() }
                    }
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .background(.regularMaterial, in: Capsule())
                    .allowsHitTesting(false)
                    .task(id: actions.message) {
                        guard let message = actions.message else { return }
                        AccessibilityNotification.Announcement(message).post()
                        try? await Task.sleep(for: .seconds(3))
                        if !Task.isCancelled { actions.message = nil }
                    }
                }
            }
            .alert("无法保存照片", isPresented: $actions.permissionDenied) {
                Button("设置") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
                Button("取消", role: .cancel) {}
            }
            .fileExporter(isPresented: $actions.exporting, item: actions.file,
                          contentTypes: [actions.file?.type ?? .jpeg], defaultFilename: "Snuffle") { result in
                switch result {
                case .success: actions.message = String(localized: "已保存")
                case .failure: actions.message = String(localized: "无法保存照片")
                }
                actions.file = nil
            } onCancellation: {
                actions.file = nil
            }
    }
}
