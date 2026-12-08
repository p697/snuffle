import ImageIO
import SnuffleKit
import SwiftUI

enum AskPicture: Equatable {
    case draft(UUID, Data)
    case sent(UUID, Int)
    case answer(UUID, String)

    /// Compare drafts by UUID so SwiftUI diffing never byte-compares multi-megabyte JPEG data on every keystroke.
    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.draft(let a, _), .draft(let b, _)): a == b
        case (.sent(let a, let i), .sent(let b, let j)): a == b && i == j
        case (.answer(let a, let i), .answer(let b, let j)): a == b && i == j
        default: false
        }
    }

    func data(from store: AskStore) async -> Data? {
        switch self {
        case .draft(_, let data): return data
        case .sent(let turn, let index):
            let url = store.photoURL(turn, index)
            return await Task.detached { try? Data(contentsOf: url) }.value
        case .answer(let turn, let id): return await store.image(id, of: turn)
        }
    }
}

@Observable final class AskPicturePreview {
    let source: AskPicture
    var thumbnail: UIImage?
    var ratio: CGFloat?
    var failed = false

    init(_ source: AskPicture) { self.source = source }

    func load(from store: AskStore) async {
        guard thumbnail == nil, !failed, !Task.isCancelled else { return }
        let data = await source.data(from: store)
        guard !Task.isCancelled else { return }
        let edge: Int = if case .draft = source { 384 } else { 768 }
        let image = await Task.detached(priority: .utility) {
            guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let pixels = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceThumbnailMaxPixelSize: edge
                  ] as CFDictionary) else { return nil as UIImage? }
            return UIImage(cgImage: pixels)
        }.value
        guard !Task.isCancelled else { return }
        if let image { ratio = image.size.width / image.size.height }
        thumbnail = image
        failed = image == nil
    }
}

struct AskPictureTile: View {
    let preview: AskPicturePreview
    let size: CGSize
    var radius: CGFloat = 20

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius)
        Palette.card
            .frame(width: size.width, height: size.height)
            .overlay {
                if let image = preview.thumbnail {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if preview.failed {
                    Image(systemName: "photo.badge.exclamationmark").foregroundStyle(Palette.mute)
                } else {
                    ProgressView()
                }
            }
            .clipShape(shape)
            .overlay { shape.strokeBorder(.primary.opacity(0.12), lineWidth: 1) }
            .contentShape(shape)
            .contentShape(.contextMenuPreview, shape)
    }
}

struct AskImagesView: View {
    let sources: [AskPicture]
    var remove: ((UUID) -> Void)?
    @Environment(AskStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.layoutDirection) private var direction
    @Namespace private var zoom
    @State private var previews: [AskPicturePreview] = []
    @State private var slot: Int?
    @State private var visible = false
    @State private var opened = false
    @State private var actions = AskPictureActions()

    private var sent: Bool { if case .sent = sources.first { true } else { false } }
    private var count: Int { previews.count }
    private var stacked: Bool { remove == nil && count > 1 }
    private var current: Int { (slot ?? 0) % max(count, 1) }

    var body: some View {
        ScrollViewReader { reader in
            VStack(alignment: sent ? .trailing : .leading, spacing: 8) {
                if let remove {
                    draft(remove: remove)
                } else if stacked {
                    deck(reader)
                    Label {
                        Text(verbatim: "\(Format.number(current + 1)) / \(Format.number(count))")
                            .monospacedDigit()
                    } icon: { Image(systemName: "photo.stack") }
                    .font(.subheadline)
                    .foregroundStyle(Palette.mute)
                    .accessibilityIdentifier("askAlbumPosition")
                } else if let first = previews.first {
                    let ratio = min(5, max(0.2, first.ratio ?? 1))
                    let width = min(280, 320 * ratio)
                    tile(0, size: CGSize(width: width, height: width / ratio))
                }
            }
            .frame(maxWidth: .infinity, alignment: sent ? .trailing : .leading)
            .modifier(AskPictureFeedback(actions: actions))
            .fullScreenCover(isPresented: $opened) {
                let viewer = AskImageViewer(previews: previews, index: current) { index in
                    place(stacked ? count + index : index, reader)
                }
                .presentationBackground(.clear)
                if reduced { viewer }
                else { viewer.navigationTransition(.zoom(sourceID: slot ?? 0, in: zoom)) }
            }
            .onChange(of: sources, initial: true) { _, items in
                previews = items.map { item in previews.first { $0.source == item } ?? AskPicturePreview(item) }
                if !opened { slot = stacked ? count : 0 }
            }
            // The transcript measures every turn. Keep its geometry, but release offscreen pixels.
            .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
            .task(id: visible || opened || remove != nil ? previews.map(\.source) : []) {
                guard visible || opened || remove != nil else {
                    for preview in previews { preview.thumbnail = nil }
                    return
                }
                await withTaskGroup(of: Void.self) { group in
                    for preview in previews {
                        group.addTask { await preview.load(from: store) }
                    }
                }
            }
        }
    }

    private func tile(_ position: Int, size: CGSize) -> some View {
        let index = position % count
        let preview = previews[index]
        return Button {
            slot = position
            opened = true
        } label: {
            AskPictureTile(preview: preview, size: size, radius: remove == nil ? 20 : 15)
        }
        .buttonStyle(.plain)
        .matchedTransitionSource(id: position, in: zoom)
        .accessibilityLabel(preview.failed ? String(localized: "读不出这张图片") : String(localized: "图片"))
        .accessibilityValue(Text(verbatim: count > 1 ? "\(Format.number(index + 1)) / \(Format.number(count))" : ""))
        .accessibilityIdentifier(sent ? "askSentPhoto" : "askImage-\(index + 1)")
        .contextMenu {
            AskPictureMenu(preview: preview, actions: actions)
        }
    }

    private func draft(remove: @escaping (UUID) -> Void) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(previews.indices, id: \.self) { index in
                    if case .draft(let id, _) = previews[index].source {
                        tile(index, size: CGSize(width: 88, height: 88))
                            .overlay(alignment: .topTrailing) {
                                Button { remove(id) } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.white)
                                        .frame(width: 22, height: 22)
                                        .background(.black.opacity(0.65), in: Circle())
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(Text("移除"))
                                .accessibilityIdentifier("askRemovePhoto")
                            }
                            .id(index)
                    }
                }
            }
            .padding(.horizontal, 8)
        }
        .scrollIndicators(.hidden)
        .padding(.top, 8)
    }

    /// Three runs share one thumbnail per image. Recenter at rest for continuous paging.
    private func deck(_ reader: ScrollViewProxy) -> some View {
        let ratio = min(2, max(2.0 / 3, previews[0].ratio ?? 0.75))
        let width = min(204, 286 * ratio)
        let size = CGSize(width: width.rounded(), height: (width / ratio).rounded())
        let depth = CGFloat(min(2, count - 1))
        let side: CGFloat = sent == (direction == .leftToRight) ? -1 : 1
        let reduced = reduced
        return ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(0..<(3 * count), id: \.self) { position in
                    tile(position, size: size)
                        .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
                        .visualEffect { card, geometry in
                            let x = geometry.frame(in: .scrollView(axis: .horizontal)).minX
                            let page = x / size.width
                            let layer = min(depth, max(0, page))
                            let exit = min(1, max(0, -page))
                            return card
                                .scaleEffect(1 - layer * 0.04)
                                .rotationEffect(.degrees(reduced ? 0 : side * layer * 4))
                                .offset(x: -x + side * layer * 21 - (reduced ? 0 : exit * size.width * 0.35),
                                        y: layer * 25)
                                .opacity(max(0, min(1 - exit * 1.4, depth + 1 - page)))
                        }
                        .allowsHitTesting(position == slot)
                        .accessibilityHidden(position != slot)
                        .accessibilityAdjustableAction { direction in
                            place(count + (current + count + (direction == .increment ? 1 : -1)) % count, reader)
                        }
                        .zIndex(-Double(position))
                        .id(position)
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $slot)
        .scrollClipDisabled()
        .frame(width: size.width, height: size.height)
        .padding(side < 0 ? .leading : .trailing, 53)
        .padding(.bottom, depth * 25 + 6)
        .padding(.top, 6)
        .environment(\.layoutDirection, .leftToRight)
        .sensoryFeedback(.selection, trigger: current)
        .onAppear { place(count + current, reader) }
        .onScrollPhaseChange { _, phase in
            if phase == .idle, !opened, !(count..<2 * count).contains(slot ?? 0) {
                place(count + current, reader)
            }
        }
    }

    private func place(_ position: Int, _ reader: ScrollViewProxy) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            reader.scrollTo(position, anchor: stacked ? .leading : .center)
            slot = position
        }
    }
}
