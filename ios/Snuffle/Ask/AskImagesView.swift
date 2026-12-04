import SnuffleKit
import SwiftUI
import UIKit

/// The pictures an answer shows from pull requests and issues (a design, a screenshot): one across the answer, several
/// side by side. Tapped, they open full screen to zoom and share. Each is fetched with the person's own sign-in and
/// kept with its turn (`AskStore.image`).
struct AskImagesView: View {
    var turnId: UUID
    var ids: [String]
    @State private var pictures: [String: Picture] = [:]
    @State private var opened: Opened?

    enum Picture: Equatable {
        case loading, shown(UIImage), failed
    }

    struct Opened: Identifiable {
        var index: Int
        var id: Int { index }
    }

    var body: some View {
        Group {
            if ids.count == 1 {
                tile(0, height: nil)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(ids.indices, id: \.self) { tile($0, height: 180) }
                    }
                    .padding(.horizontal, 20)
                }
                .padding(.horizontal, -20)
                .scrollClipDisabled()
            }
        }
        .fullScreenCover(item: $opened) { opened in
            AskImageViewer(images: shown, start: shown.firstIndex { $0.id == ids[opened.index] } ?? 0)
        }
    }

    /// The pictures that loaded, in the answer's order, for the viewer.
    private var shown: [AskImageViewer.Shown] {
        ids.compactMap { id in
            if case .shown(let image) = pictures[id] { AskImageViewer.Shown(id: id, image: image) } else { nil }
        }
    }

    /// A picture: across the answer (`height` nil) or in a row of that height.
    private func tile(_ index: Int, height: CGFloat?) -> some View {
        let id = ids[index]
        let picture = pictures[id] ?? .loading
        return Button {
            if case .shown = picture { opened = Opened(index: index) }
        } label: {
            Group {
                switch picture {
                case .shown(let image):
                    if let height {
                        // In a row, as wide as the picture is at the row's height, within reason, so the next peeks in.
                        let ratio = image.size.height > 0 ? image.size.width / image.size.height : 1
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: height * min(max(ratio, 0.5), 1.78), height: height)
                            .clipped()
                    } else {
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxHeight: 440)
                    }
                case .loading:
                    placeholder(height: height).overlay(ProgressView())
                case .failed:
                    placeholder(height: height).overlay(
                        Image(systemName: "photo.badge.exclamationmark")
                            .font(.system(size: 22))
                            .foregroundStyle(Palette.mute)
                    )
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.line, lineWidth: 0.5))
            .frame(maxWidth: height == nil ? .infinity : nil, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(picture == .failed ? String(localized: "读不出这张图片") : String(localized: "图片"))
        .accessibilityIdentifier("askImage-\(index + 1)")
        .task(id: id) {
            guard pictures[id] == nil else { return }
            pictures[id] = .loading
            let data = await ask.image(id, of: turnId)
            let image = await data.flatMap(UIImage.init(data:))?.byPreparingForDisplay()
            pictures[id] = image.map(Picture.shown) ?? .failed
        }
    }

    /// Where a picture goes while it loads, or when it cannot be read.
    private func placeholder(height: CGFloat?) -> some View {
        Palette.pill.frame(width: height.map { $0 * 0.75 }, height: height ?? 200)
    }

    @Environment(AskStore.self) private var ask
}

/// A picture alone, to look at closely: pinch or double-tap to zoom, swipe to the next, share.
private struct AskImageViewer: View {
    struct Shown: Identifiable {
        var id: String
        var image: UIImage
    }

    var images: [Shown]
    @State var start: Int
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.ignoresSafeArea()
            TabView(selection: $start) {
                ForEach(images.indices, id: \.self) { index in
                    ZoomableImage(image: images[index].image)
                        .ignoresSafeArea()
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: images.count > 1 ? .automatic : .never))
            .ignoresSafeArea()
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.5), in: Circle())
                }
                .accessibilityLabel(String(localized: "关闭"))
                .accessibilityIdentifier("askImageClose")
                Spacer()
                if images.indices.contains(start) {
                    let image = Image(uiImage: images[start].image)
                    ShareLink(item: image, preview: SharePreview(String(localized: "图片"), image: image)) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .background(.black.opacity(0.5), in: Circle())
                    }
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
        }
        .statusBarHidden()
    }
}

/// A picture in a scroll view that zooms: pinch, or double-tap to zoom in and back.
private struct ZoomableImage: UIViewRepresentable {
    var image: UIImage

    func makeUIView(context: Context) -> ZoomingView {
        let view = ZoomingView()
        view.picture.image = image
        return view
    }

    func updateUIView(_ view: ZoomingView, context: Context) {
        view.picture.image = image
    }

    final class ZoomingView: UIScrollView, UIScrollViewDelegate {
        let picture = UIImageView()
        private var fitted = CGSize.zero

        override init(frame: CGRect) {
            super.init(frame: frame)
            delegate = self
            maximumZoomScale = 4
            showsVerticalScrollIndicator = false
            showsHorizontalScrollIndicator = false
            contentInsetAdjustmentBehavior = .never
            picture.contentMode = .scaleAspectFit
            picture.isAccessibilityElement = true
            picture.accessibilityLabel = String(localized: "图片")
            addSubview(picture)
            let tap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
            tap.numberOfTapsRequired = 2
            addGestureRecognizer(tap)
        }

        required init?(coder: NSCoder) { fatalError() }

        /// At zoom 1 the picture fits the screen, whenever the screen's size changes.
        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != fitted, bounds.width > 0 else { return }
            fitted = bounds.size
            zoomScale = 1
            picture.frame = CGRect(origin: .zero, size: bounds.size)
            contentSize = bounds.size
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }

        @objc private func doubleTapped(_ tap: UITapGestureRecognizer) {
            if zoomScale > 1 {
                setZoomScale(1, animated: true)
            } else {
                let point = tap.location(in: picture)
                let size = CGSize(width: bounds.width / 2.5, height: bounds.height / 2.5)
                zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height), animated: true)
            }
        }
    }
}
