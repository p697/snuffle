import ImageIO
import SnuffleKit
import SwiftUI

extension AskConversation {
    /// What a conversation was about, as lists and its title show it.
    enum Subject: Equatable {
        /// A scheduled task's results.
        case task(UUID)
        /// The first photo the person sent, by its turn.
        case photo(UUID)
        /// The projects its answers read, the most read first (two at most); or the project it was asked about.
        case projects([UUID])
        /// Nothing was read: a chat with 问问 itself.
        case chat
    }

    /// The first that fits: its task, a photo sent in it, the projects its answers actually read, the project it was
    /// asked about, else a chat. `existing` are the projects still on the phone. Reads every step once.
    func subject(existing: Set<UUID>) -> Subject {
        if let taskId { return .task(taskId) }
        if let turn = turns.first(where: { ($0.photoCount ?? 0) > 0 }) { return .photo(turn.id) }
        var reads: [UUID: Int] = [:]
        var order: [UUID] = []
        for turn in turns {
            // A task or memory tool changed what 问问 keeps; it read nothing.
            for step in turn.steps where step.own != true {
                guard let id = step.projectId, existing.contains(id) else { continue }
                if reads[id] == nil { order.append(id) }
                reads[id, default: 0] += 1
            }
        }
        // Most read first; a tie goes to the one read first.
        let read = order.enumerated().sorted { a, b in
            let (x, y) = (reads[a.element] ?? 0, reads[b.element] ?? 0)
            return x != y ? x > y : a.offset < b.offset
        }.map(\.element)
        if !read.isEmpty { return .projects(Array(read.prefix(2))) }
        if let projectId, existing.contains(projectId) { return .projects([projectId]) }
        return .chat
    }
}

/// A conversation's icon (`AskConversation.Subject`): its task's badge, the photo sent in it, the project or two its
/// answers read, or 问问's own bubble.
struct AskConversationIcon: View {
    var conversation: AskConversation
    var size: CGFloat
    /// A chat shows 问问's bubble; off, it shows nothing (a conversation's title, where it is plain).
    var showsChat = true
    @Environment(AppModel.self) private var model
    @Environment(TaskStore.self) private var tasks

    var body: some View {
        switch conversation.subject(existing: Set(model.projects.map(\.id))) {
        case .task(let id):
            TaskBadge(kind: tasks.task(id)?.kind ?? .brief, size: size)
        case .photo(let turn):
            AskSentPhotoThumb(turn: turn, size: size)
        case .projects(let ids):
            let projects = ids.compactMap { id in model.projects.first { $0.id == id } }
            if projects.count > 1 {
                ProjectPairBadge(projects: projects, size: size)
            } else if let project = projects.first {
                ProjectBadge(project: project, size: size)
            }
        case .chat:
            if showsChat {
                TabBarGlyph.trendBubble.image(selected: false, size: size * 0.62)
                    .foregroundStyle(Palette.ink)
                    .frame(width: size, height: size)
                    .background(Palette.pill, in: RoundedRectangle(cornerRadius: size * 0.29, style: .continuous))
                    .accessibilityHidden(true)
            }
        }
    }
}

/// Two projects, one over the other.
struct ProjectPairBadge: View {
    var projects: [Project]
    var size: CGFloat

    var body: some View {
        let small = size * 0.7
        ZStack {
            ForEach(Array(projects.prefix(2).enumerated()), id: \.element.id) { index, project in
                ProjectBadge(project: project, size: small)
                    .padding(1.5)
                    .background(Palette.card, in: RoundedRectangle(cornerRadius: (small + 3) * 0.29, style: .continuous))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: index == 0 ? .topLeading : .bottomTrailing)
                    .zIndex(Double(-index))
            }
        }
        .frame(width: size + 2, height: size + 2)
        .accessibilityHidden(true)
    }
}

/// The first photo sent in a turn, small, as the icon of its conversation. Read from the phone once per turn and size,
/// off the main thread; a list of every conversation holds at most `AskStore.keep`.
private struct AskSentPhotoThumb: View {
    var turn: UUID
    var size: CGFloat
    @Environment(AskStore.self) private var ask
    @Environment(\.displayScale) private var scale
    @State private var image: UIImage?

    private static let cache = NSCache<NSString, UIImage>()

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.29, style: .continuous)
        Palette.pill
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Image(systemName: "photo").font(.system(size: size * 0.45, weight: .medium)).foregroundStyle(Palette.mute)
                }
            }
            .frame(width: size, height: size)
            .clipShape(shape)
            .overlay(shape.strokeBorder(.primary.opacity(0.08)))
            .accessibilityHidden(true)
            .task(id: turn) { image = await load() }
    }

    private func load() async -> UIImage? {
        let key = "\(turn.uuidString)-\(Int(size))" as NSString
        if let cached = Self.cache.object(forKey: key) { return cached }
        let url = ask.photoURL(turn, 0)
        let pixels = Int(size * scale)
        let image = await Task.detached(priority: .utility) { () -> UIImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: pixels
                  ] as CFDictionary) else { return nil }
            return UIImage(cgImage: thumbnail)
        }.value
        if let image { Self.cache.setObject(image, forKey: key) }
        return image
    }
}
