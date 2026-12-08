import SnuffleKit
import SwiftUI

struct AskImageViewer: View {
    // Freeze the order even if the picker or an answer is still delivering images.
    @State var previews: [AskPicturePreview]
    @State var index: Int
    let turned: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var store
    @State private var loaded: [Int: (image: UIImage, file: AskPictureFile)] = [:]
    @State private var failed: Int?
    @State private var retry = false
    @State private var actions = AskPictureActions()
    @State private var holding = false
    @State private var hidden = false
    @State private var pull: CGFloat = 0

    private var multiple: Bool { previews.count > 1 }
    private var animation: Animation? { reduced ? nil : .snappy(duration: 0.28) }
    private var controlsOpacity: Double { hidden ? 0 : max(0, 1 - Double(pull) / 48) }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black.opacity(1 - min(0.6, pull / 600)).ignoresSafeArea()
                TabView(selection: $index) {
                    ForEach(previews.indices, id: \.self) { page in
                        pageView(page, safeArea: geometry.safeAreaInsets)
                            .ignoresSafeArea()
                            .tag(page)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                .ignoresSafeArea()
                .scaleEffect(reduced ? 1 : 1 - min(0.15, pull / 2400))
                .offset(y: pull)
                controls.opacity(controlsOpacity)
            }
        }
        .modifier(AskPictureFeedback(actions: actions))
        .environment(\.colorScheme, .dark)
        .environment(\.layoutDirection, .leftToRight)
        .statusBarHidden()
        .onChange(of: index) { _, page in turned(page) }
        .task(id: "\(index)-\(retry)") { await load(index) }
        .confirmationDialog("图片", isPresented: $holding, titleVisibility: .hidden) {
            AskPictureMenu(preview: previews[index], actions: actions)
        }
        .accessibilityAction(.escape) { dismiss() }
    }

    private func load(_ page: Int) async {
        failed = nil
        // Keep only the current page and its immediate neighbors in full resolution to bound memory.
        loaded = loaded.filter { abs($0.key - page) <= 1 }
        if loaded[page] == nil {
            let decoded = await decodePage(page)
            guard !Task.isCancelled else { return }
            if let decoded {
                loaded[page] = decoded
                let preview = previews[page]
                if preview.failed {
                    preview.failed = false
                    await preview.load(from: store)
                }
            } else {
                failed = page
                hidden = false
                return
            }
        }
        // Pre-warm adjacent pages off-screen so swiping between images never flashes blurry thumbnails.
        for neighbor in [page + 1, page - 1] where previews.indices.contains(neighbor) && loaded[neighbor] == nil {
            guard !Task.isCancelled else { return }
            if let decoded = await decodePage(neighbor), !Task.isCancelled {
                loaded[neighbor] = decoded
            }
        }
    }

    private func decodePage(_ page: Int) async -> (image: UIImage, file: AskPictureFile)? {
        let preview = previews[page]
        let data = await preview.source.data(from: store)
        guard !Task.isCancelled, let data else { return nil }
        guard let image = await UIImage(data: data)?.byPreparingForDisplay(), !Task.isCancelled else { return nil }
        return (image, AskPictureFile(data))
    }

    @ViewBuilder private func pageView(_ page: Int, safeArea: EdgeInsets) -> some View {
        let image = loaded[page]?.image ?? previews[page].thumbnail
        ZStack {
            if let image {
                AskZoomPage(image: image, insets: UIEdgeInsets(
                    top: safeArea.top + 60, left: safeArea.leading + 16,
                    bottom: safeArea.bottom + (multiple ? 76 : 60), right: safeArea.trailing + 16
                ), tap: { withAnimation(animation) { hidden.toggle() } },
                   hold: { holding = true }, drag: handlePull)
            } else if failed != page {
                ProgressView()
            }
            if failed == page {
                VStack(spacing: 16) {
                    Label("读不出这张图片", systemImage: "photo.badge.exclamationmark")
                    Button("重试") { retry.toggle() }.buttonStyle(.bordered)
                }
                .padding()
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            }
        }
    }

    private func handlePull(_ distance: CGFloat, _ velocity: CGFloat?) {
        guard let velocity else { pull = distance; return }
        if distance > 140 || velocity > 900 { dismiss() }
        else { withAnimation(animation) { pull = 0 } }
    }

    private var controls: some View {
        VStack {
            HStack {
                if !multiple { Spacer() }
                Button { dismiss() } label: { glyph("xmark") }
                    .accessibilityLabel("关闭")
                    .accessibilityIdentifier("askImageClose")
                if multiple {
                    Spacer()
                    Text(verbatim: "\(Format.number(index + 1)) / \(Format.number(previews.count))")
                        .font(.subheadline.monospacedDigit().weight(.medium))
                        .padding(.horizontal, 14).frame(height: 36)
                        .background(.ultraThinMaterial, in: Capsule())
                        .accessibilityIdentifier("askImagePosition")
                    Spacer()
                    Menu { destinations } label: { glyph("ellipsis") }
                        .accessibilityLabel("更多")
                        .accessibilityIdentifier("askImageMore")
                }
            }
            .padding(.horizontal, 16).padding(.top, 8)
            Spacer()
            if multiple {
                strip.padding(.bottom, 10)
            } else {
                HStack(spacing: 12) { destinations }
                    .labelStyle(.iconOnly)
                    .buttonStyle(PictureButtonStyle())
                    .padding(.bottom, 8)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }

    @ViewBuilder private var destinations: some View {
        AskPictureMenu(preview: previews[index], actions: actions)
        if let entry = loaded[index] {
            ShareLink(item: entry.file, preview: SharePreview(String(localized: "图片"), image: Image(uiImage: entry.image)))
        }
    }

    private struct PictureButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.font(.system(size: 18, weight: .medium))
                .frame(width: 52, height: 52)
                .background(.regularMaterial, in: Circle())
                .contentShape(Circle())
                .scaleEffect(configuration.isPressed ? 0.92 : 1)
                .opacity(configuration.isPressed ? 0.72 : 1)
                .animation(.snappy(duration: 0.16), value: configuration.isPressed)
        }
    }

    @ViewBuilder private func glyph(_ symbol: String) -> some View {
        let icon = Image(systemName: symbol).font(.navIcon)
            .frame(width: 44, height: 44).contentShape(Circle())
        if #available(iOS 26, *) { icon.glassEffect(.regular.interactive(), in: Circle()) }
        else { icon.background(.regularMaterial, in: Circle()) }
    }

    private var strip: some View {
        GeometryReader { geometry in
            ScrollViewReader { reader in
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(previews.indices, id: \.self) { page in
                            Button {
                                model.feedback.select()
                                withAnimation(animation) { index = page }
                            } label: {
                                AskPictureTile(preview: previews[page], size: CGSize(width: 48, height: 48), radius: 8)
                                    .overlay {
                                        if page == index { RoundedRectangle(cornerRadius: 8).strokeBorder(.white, lineWidth: 2) }
                                    }
                                    .opacity(page == index ? 1 : 0.55)
                            }
                            .buttonStyle(TactilePressStyle(scale: 0.92))
                            .accessibilityLabel(Text("图片"))
                            .accessibilityValue(Format.number(page + 1))
                            .accessibilityAddTraits(index == page ? [.isSelected] : [])
                            .accessibilityIdentifier("askThumbnail-\(page + 1)")
                            .id(page)
                        }
                    }
                    .padding(.horizontal, max(0, (geometry.size.width - 48) / 2))
                }
                .scrollIndicators(.hidden)
                .onAppear { reader.scrollTo(index, anchor: .center) }
                .onChange(of: index) { _, page in
                    withAnimation(animation) { reader.scrollTo(page, anchor: .center) }
                }
            }
        }
        .frame(height: 48)
    }
}

private struct AskZoomPage: UIViewRepresentable {
    let image: UIImage
    let insets: UIEdgeInsets
    let tap: () -> Void
    let hold: () -> Void
    let drag: (CGFloat, CGFloat?) -> Void

    func makeUIView(context: Context) -> PictureScrollView { PictureScrollView() }

    func updateUIView(_ view: PictureScrollView, context: Context) {
        view.tap = tap
        view.hold = hold
        view.drag = drag
        view.show(image, insets: insets)
    }
}

/// Use fitted points as the scroll view's coordinate space. Replacing the thumbnail
/// with a sharper decode leaves both zoom and the point under the fingers intact.
private final class PictureScrollView: UIScrollView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    var tap: (() -> Void)?
    var hold: (() -> Void)?
    var drag: ((CGFloat, CGFloat?) -> Void)?
    private let picture = UIImageView()
    private var margins = UIEdgeInsets.zero
    private var fitted = CGRect.zero
    private lazy var dismissal = UIPanGestureRecognizer(target: self, action: #selector(pullDown))

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        contentInsetAdjustmentBehavior = .never
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        maximumZoomScale = 6
        picture.contentMode = .scaleAspectFit
        picture.clipsToBounds = true
        addSubview(picture)

        let double = UITapGestureRecognizer(target: self, action: #selector(magnify))
        double.numberOfTapsRequired = 2
        let single = UITapGestureRecognizer(target: self, action: #selector(toggleControls))
        single.require(toFail: double)
        addGestureRecognizer(single)
        addGestureRecognizer(double)
        addGestureRecognizer(UILongPressGestureRecognizer(target: self, action: #selector(longPress)))
        dismissal.maximumNumberOfTouches = 1
        dismissal.delegate = self
        addGestureRecognizer(dismissal)
        panGestureRecognizer.require(toFail: dismissal)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ image: UIImage, insets: UIEdgeInsets) {
        guard picture.image !== image || margins != insets else { return }
        picture.image = image
        margins = insets
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let area = CGRect(origin: .zero, size: bounds.size).inset(by: margins)
        guard let size = picture.image?.size, !area.isEmpty else { return }
        if fitted != area {
            let previous = zoomScale
            let focus = CGPoint(x: bounds.midX / max(1, contentSize.width), y: bounds.midY / max(1, contentSize.height))
            fitted = area
            zoomScale = 1
            let factor = min(area.width / size.width, area.height / size.height)
            picture.frame = CGRect(x: 0, y: 0, width: size.width * factor, height: size.height * factor)
            contentSize = picture.frame.size
            zoomScale = previous
            centerPicture()
            if previous > 1 {
                contentOffset = CGPoint(
                    x: max(-contentInset.left, min(contentSize.width - bounds.width + contentInset.right, focus.x * contentSize.width - bounds.width / 2)),
                    y: max(-contentInset.top, min(contentSize.height - bounds.height + contentInset.bottom, focus.y * contentSize.height - bounds.height / 2))
                )
            }
        }
        maximumZoomScale = max(6, size.width / max(1, picture.bounds.width))
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerPicture() }

    private func centerPicture() {
        let width = max(0, bounds.width - contentSize.width)
        let height = max(0, bounds.height - contentSize.height)
        let left = min(width, max(0, fitted.midX - contentSize.width / 2))
        let top = min(height, max(0, fitted.midY - contentSize.height / 2))
        contentInset = UIEdgeInsets(top: top, left: left, bottom: height - top, right: width - left)
        if width > 0 { contentOffset.x = -left }
        if height > 0 { contentOffset.y = -top }
        picture.layer.cornerRadius = 10 / zoomScale
    }

    override func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        if gesture === dismissal {
            let velocity = dismissal.velocity(in: self)
            return zoomScale <= 1.01 && velocity.y > abs(velocity.x)
        }
        return super.gestureRecognizerShouldBegin(gesture)
    }

    @objc private func pullDown(_ gesture: UIPanGestureRecognizer) {
        let distance = max(0, gesture.translation(in: window).y)
        switch gesture.state {
        case .changed: drag?(distance, nil)
        case .ended: drag?(distance, gesture.velocity(in: window).y)
        case .cancelled: drag?(0, 0)
        default: break
        }
    }

    @objc private func toggleControls() { tap?() }
    @objc private func longPress(_ gesture: UILongPressGestureRecognizer) {
        if gesture.state == .began { hold?() }
    }

    @objc private func magnify(_ gesture: UITapGestureRecognizer) {
        let animated = !UIAccessibility.isReduceMotionEnabled
        if zoomScale > 1.01 {
            setZoomScale(1, animated: animated)
        } else {
            let point = gesture.location(in: picture)
            let width = bounds.width / 3
            let height = bounds.height / 3
            zoom(to: CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height), animated: animated)
        }
    }
}
