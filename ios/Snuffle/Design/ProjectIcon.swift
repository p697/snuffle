import ImageIO
import PhotosUI
import SnuffleKit
import SwiftUI
import UIKit

/// The project's square: its picture when the person chose one, otherwise the first letter on its colour.
struct ProjectBadge: View {
    var project: Project
    var size: CGFloat
    @State private var loaded: (key: ProjectIcons.Key, image: UIImage)?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
        let key = project.iconVersion.map { ProjectIcons.Key(projectId: project.id, version: $0) }
        Group {
            if let key, let image = ProjectIcons.cached(key) ?? (loaded?.key == key ? loaded?.image : nil) {
                // On a white tile with a hairline, like an icon on the Home Screen: pictures with a clear or white
                // ground keep their edge, whatever is behind the badge.
                Image(uiImage: image).resizable().scaledToFill()
                    .background(Color.white)
                    .overlay(shape.strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5))
            } else if let key {
                monogram.task(id: key) {
                    guard let image = await ProjectIcons.load(key), !Task.isCancelled else { return }
                    loaded = (key, image)
                }
            } else {
                monogram
            }
        }
        .frame(width: size, height: size)
        .clipShape(shape)
        .accessibilityHidden(true)
    }

    /// Native menus require a flat, original-color image. A rendered badge cannot run its own
    /// loading task, so warm the same versioned cache used by on-screen badges before rendering.
    @MainActor
    static func menuImage(for project: Project, scheme: ColorScheme, scale: CGFloat) async -> UIImage? {
        if let version = project.iconVersion {
            _ = await ProjectIcons.load(.init(projectId: project.id, version: version))
        }
        guard !Task.isCancelled else { return nil }
        let badge = ProjectBadge(project: project, size: 24).environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: badge)
        renderer.scale = scale
        return renderer.uiImage?.withRenderingMode(.alwaysOriginal)
    }

    private var monogram: some View {
        Text(project.monogram)
            .font(.system(size: size * 0.54, weight: .heavy))
            .foregroundStyle(project.tint.textColor)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(project.tint.color)
    }
}

/// Project pictures on disk, cropped square and kept small. Read through a cache so lists do not decode them again.
enum ProjectIcons {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 64 // Each saved icon is 256 pixels square (about 256 KiB decoded).
        return cache
    }()
    nonisolated static let pixelSize: CGFloat = 256

    nonisolated struct Key: Hashable, Sendable {
        let projectId: UUID
        let version: Int
        var cacheKey: NSString { "\(projectId.uuidString)-\(version)" as NSString }
    }

    private static var loading: [Key: Task<UIImage?, Never>] = [:]

    static func cached(_ key: Key) -> UIImage? { cache.object(forKey: key.cacheKey) }

    /// Share a cold read between visible badges. Only the owning task publishes and removes it.
    static func load(_ key: Key) async -> UIImage? {
        if let image = cached(key) { return image }
        if let task = loading[key] { return await task.value }
        let task = Task { () -> UIImage? in
            let image = await reader.read(key)
            defer { loading[key] = nil }
            // Editing may have staged a newer picture for this same version during the read.
            if let staged = cached(key) { return staged }
            if let image { cache.setObject(image, forKey: key.cacheKey) }
            return image
        }
        loading[key] = task
        return await task.value
    }

    private static let reader = Reader()

    private actor Reader {
        func read(_ key: Key) -> UIImage? {
            let url = SharedContainer.projectIcon(key.projectId, version: key.version)
            guard let image = UIImage(contentsOfFile: url.path()) else { return nil }
            return image.preparingForDisplay() ?? image
        }

        func processAndWrite(data: Data, projectId: UUID, version: Int) throws -> UIImage {
            let decoded: UIImage?
            if let source = CGImageSourceCreateWithData(data as CFData, nil) {
                // Downsample huge camera photos directly to a small thumbnail instead of allocating a full 48 MP bitmap.
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: Int(ProjectIcons.pixelSize * 2)
                ]
                if let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                    decoded = UIImage(cgImage: thumb)
                } else {
                    decoded = UIImage(data: data)
                }
            } else {
                decoded = UIImage(data: data)
            }
            guard let decoded else { throw CocoaError(.fileReadCorruptFile) }
            return try processAndWrite(image: decoded, projectId: projectId, version: version)
        }

        func processAndWrite(image: UIImage, projectId: UUID, version: Int) throws -> UIImage {
            let square = ProjectIcons.squared(image)
            guard let jpeg = square.jpegData(compressionQuality: 0.85) else { throw CocoaError(.fileWriteUnknown) }
            let url = SharedContainer.projectIcon(projectId, version: version)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try jpeg.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return square.preparingForDisplay() ?? square
        }
    }

    /// Saves raw photo bytes off the main thread without decoding the full-resolution bitmap.
    static func save(data: Data, for project: Project) async throws -> Int {
        let version = (project.iconVersion ?? 0) + 1
        let prepared = try await reader.processAndWrite(data: data, projectId: project.id, version: version)
        cache.setObject(prepared, forKey: Key(projectId: project.id, version: version).cacheKey)
        return version
    }

    /// Saves a UIImage off the main thread and warms the cache.
    static func saveAsync(_ image: UIImage, for project: Project) async throws -> Int {
        let version = (project.iconVersion ?? 0) + 1
        let prepared = try await reader.processAndWrite(image: image, projectId: project.id, version: version)
        cache.setObject(prepared, forKey: Key(projectId: project.id, version: version).cacheKey)
        return version
    }

    /// Saves a picture for the project and returns the version to store on it.
    static func save(_ image: UIImage, for project: Project) throws -> Int {
        guard let staged = stage(image, for: project) else { throw CocoaError(.fileWriteUnknown) }
        try write(staged.data, for: project.id, version: staged.version)
        return staged.version
    }

    /// A picture for a project not saved yet: shown from memory under the next version, written by `write` once the
    /// project is kept, so a project that is not leaves nothing behind.
    static func stage(_ image: UIImage, for project: Project) -> (version: Int, data: Data)? {
        let version = (project.iconVersion ?? 0) + 1
        let square = squared(image)
        guard let data = square.jpegData(compressionQuality: 0.85) else { return nil }
        cache.setObject(square, forKey: Key(projectId: project.id, version: version).cacheKey)
        return (version, data)
    }

    static func write(_ data: Data, for projectId: UUID, version: Int) throws {
        let url = SharedContainer.projectIcon(projectId, version: version)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Which connected store can supply a project's icon.
    enum StoreSource: Hashable, Sendable {
        case appStore(appId: String, countries: [String])
        case googlePlay(packageName: String)

        var connector: ConnectorID {
            switch self {
            case .appStore: .appStore
            case .googlePlay: .googlePlay
            }
        }
    }

    /// Downloads the store icon image bytes for `source`, trying `knownURL` first when available.
    static func fetchStoreIconData(from source: StoreSource, knownURL: URL? = nil, http: HTTPClient = HTTPClient()) async -> Data? {
        if let knownURL, let data = await downloadImage(from: knownURL, connector: source.connector, http: http) {
            return data
        }
        guard !Task.isCancelled else { return nil }
        let url: URL? = switch source {
        case .appStore(let appId, let countries):
            await PublicAppStoreClient(http: http).iconURL(
                appId: appId,
                countries: countries,
                home: PublicAppStoreClient.home(region: Locale.current.region?.identifier)
            )
        case .googlePlay(let packageName):
            await StorePageClient(http: http).googlePlayIcon(
                packageName: packageName,
                countries: [Locale.current.region?.identifier.lowercased(), "us"].compactMap { $0 }
            )
        }
        guard let url, !Task.isCancelled else { return nil }
        return await downloadImage(from: url, connector: source.connector, http: http)
    }

    private static func downloadImage(from url: URL, connector: ConnectorID, http: HTTPClient) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        guard let data = try? await http.send(request, connector: connector),
              !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { return nil }
        return data
    }

    /// The centre square, scaled down to `pixelSize`.
    private nonisolated static func squared(_ image: UIImage) -> UIImage {
        let side = min(image.size.width, image.size.height)
        let origin = CGPoint(x: (side - image.size.width) / 2, y: (side - image.size.height) / 2)
        let target = CGSize(width: pixelSize, height: pixelSize)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            let scale = pixelSize / side
            image.draw(in: CGRect(x: origin.x * scale, y: origin.y * scale, width: image.size.width * scale, height: image.size.height * scale))
        }
    }
}

/// The badge with a small camera: choose a photo, take one, sync from a connected store, or go back to the letter.
struct ProjectIconPicker: View {
    @Binding var project: Project
    var size: CGFloat = 56
    var onEdit: (() -> Void)? = nil
    @Environment(\.accent) private var accent
    @State private var choosingPhoto = false
    @State private var photo: PhotosPickerItem?
    @State private var takingPhoto = false
    @State private var syncing = false
    @State private var syncTask: Task<Void, Never>?
    @State private var error: String?

    var body: some View {
        Menu {
            Button("从相册选", systemImage: "photo") { choosingPhoto = true }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button("拍一张", systemImage: "camera") { takingPhoto = true }
            }
            ForEach(project.iconStoreSources, id: \.self) { source in
                Button(String(localized: "同步 \(source.connector.displayName) 图标"), systemImage: "arrow.clockwise") {
                    syncFromStore(source)
                }
            }
            if project.iconVersion != nil {
                Button("用回首字母", systemImage: "textformat") {
                    syncTask?.cancel()
                    syncing = false
                    project.iconVersion = nil
                    project.iconCustomized = true
                    onEdit?()
                }
            }
        } label: {
            let shape = RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
            ProjectBadge(project: project, size: size)
                .overlay {
                    if syncing {
                        shape.fill(Color.black.opacity(0.35))
                            .overlay { ProgressView().tint(.white) }
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "camera.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Palette.onAccent)
                        .frame(width: 26, height: 26)
                        .background(accent, in: Circle())
                        .overlay(Circle().strokeBorder(Palette.card, lineWidth: 2))
                        .offset(x: 7, y: 7)
                }
                .frame(width: size + 8, height: size + 8, alignment: .topLeading)
        }
        .accessibilityLabel("更换项目图标")
        .accessibilityIdentifier("projectIcon")
        .photosPicker(isPresented: $choosingPhoto, selection: $photo, matching: .images)
        .onChange(of: photo) { _, item in
            guard let item else { return }
            syncTask?.cancel()
            syncing = false
            Task {
                defer { photo = nil }
                guard let data = try? await item.loadTransferable(type: Data.self) else {
                    error = String(localized: "读不出这张图片")
                    return
                }
                do {
                    project.iconVersion = try await ProjectIcons.save(data: data, for: project)
                    project.iconCustomized = true
                    onEdit?()
                } catch {
                    self.error = String(localized: "读不出这张图片")
                }
            }
        }
        .fullScreenCover(isPresented: $takingPhoto) {
            CameraPicker { image in
                takingPhoto = false
                if let image {
                    syncTask?.cancel()
                    syncing = false
                    Task { await use(image) }
                }
            }
            .ignoresSafeArea()
        }
        .alert("没能换图标", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好") {}
        } message: {
            Text(error ?? "")
        }
        .onDisappear { syncTask?.cancel() }
    }

    private func use(_ image: UIImage) async {
        do {
            project.iconVersion = try await ProjectIcons.saveAsync(image, for: project)
            project.iconCustomized = true
            onEdit?()
        } catch {
            self.error = describe(error)
        }
    }

    private func syncFromStore(_ source: ProjectIcons.StoreSource) {
        syncTask?.cancel()
        syncing = true
        syncTask = Task {
            defer { syncing = false }
            guard let data = await ProjectIcons.fetchStoreIconData(from: source) else {
                guard !Task.isCancelled else { return }
                error = String(localized: "在 \(source.connector.displayName) 上没读到图标")
                return
            }
            guard !Task.isCancelled else { return }
            do {
                project.iconVersion = try await ProjectIcons.save(data: data, for: project)
                project.iconCustomized = false
                onEdit?()
            } catch {
                guard !Task.isCancelled else { return }
                self.error = String(localized: "读不出这张图片")
            }
        }
    }
}

extension Project {
    /// Connected stores that can supply this project's icon, in display order.
    var iconStoreSources: [ProjectIcons.StoreSource] {
        var sources: [ProjectIcons.StoreSource] = []
        if let app = appStore { sources.append(.appStore(appId: app.appId, countries: app.countries)) }
        if let play = googlePlay { sources.append(.googlePlay(packageName: play.packageName)) }
        return sources
    }

    func iconStoreSource(for platform: ConnectorID) -> ProjectIcons.StoreSource? {
        switch platform {
        case .appStore: appStore.map { .appStore(appId: $0.appId, countries: $0.countries) }
        case .googlePlay: googlePlay.map { .googlePlay(packageName: $0.packageName) }
        default: nil
        }
    }

    func matchesIconSource(_ source: ProjectIcons.StoreSource) -> Bool {
        switch source {
        case .appStore(let appId, _): appStore?.appId == appId
        case .googlePlay(let packageName): googlePlay?.packageName == packageName
        }
    }
}

/// The system camera, for "拍一张".
struct CameraPicker: UIViewControllerRepresentable {
    var allowsEditing = true
    var done: (UIImage?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.allowsEditing = allowsEditing
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(done: done) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let done: (UIImage?) -> Void

        init(done: @escaping (UIImage?) -> Void) { self.done = done }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            done((info[.editedImage] ?? info[.originalImage]) as? UIImage)
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { done(nil) }
    }
}
