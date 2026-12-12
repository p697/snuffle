import SwiftUI
import UIKit

/// Tracks the single active selectable text view in 问问 so at most one message holds a selection and any tap outside,
/// tab switch, drawer open, or sheet dismisses it immediately.
@MainActor
final class AskTextSelection {
    static let shared = AskTextSelection()
    private(set) weak var active: SelectableTextView?

    func register(_ view: SelectableTextView) {
        if let previous = active, previous !== view {
            previous.clearSelection()
        }
        active = view
    }

    func unregister(_ view: SelectableTextView) {
        if active === view {
            active = nil
        }
    }

    func clear() {
        let current = active
        active = nil
        current?.clearSelection()
    }
}

/// Tap recognizer that ignores long presses (> 0.35 s) so finishing a long-press text selection never registers as a
/// tap-to-dismiss.
private final class ShortTapRecognizer: UITapGestureRecognizer {
    private var beganAt: TimeInterval = 0
    /// Captures custom state at touch-down (for example, whether a selection already existed before this touch).
    var onTouchDown: (() -> Void)?

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        beganAt = event.timestamp
        onTouchDown?()
        super.touchesBegan(touches, with: event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if event.timestamp - beganAt > 0.35 {
            state = .failed
            return
        }
        super.touchesEnded(touches, with: event)
    }
}

/// Dismisses any active text selection in 问问 when the user taps outside it (blank space, header, another bubble,
/// cards, or tabs) without interfering with scrolling, buttons, selection handles, or UIKit's edit menu.
struct AskSelectionDismissWatch: UIViewRepresentable {
    func makeUIView(context: Context) -> Watcher { Watcher() }
    func updateUIView(_ uiView: Watcher, context: Context) {}

    static func dismantleUIView(_ uiView: Watcher, coordinator: ()) {
        uiView.detach()
    }

    final class Watcher: UIView, UIGestureRecognizerDelegate {
        private var tap: ShortTapRecognizer?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            tap?.view?.removeGestureRecognizer(tap!)
            guard let window else { return }
            let recognizer = tap ?? {
                let created = ShortTapRecognizer(target: self, action: #selector(handleTap))
                created.cancelsTouchesInView = false
                created.delaysTouchesBegan = false
                created.delaysTouchesEnded = false
                created.delegate = self
                tap = created
                return created
            }()
            window.addGestureRecognizer(recognizer)
        }

        func detach() {
            guard let tap else { return }
            tap.view?.removeGestureRecognizer(tap)
            self.tap = nil
        }

        @objc private func handleTap() {
            AskTextSelection.shared.clear()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let active = AskTextSelection.shared.active else { return false }
            // Touches in UIKit's overlay windows (such as the edit menu) belong to the selection itself.
            guard touch.window === active.window else { return false }
            // Taps inside the active text view are handled by its own tap recognizer (clearing selection or opening a cite).
            if let hit = touch.view, hit.isDescendant(of: active) { return false }
            if let hit = touch.view, Self.isTextSelectionOverlay(hit) { return false }
            if active.isPointNearSelectionHandle(touch.location(in: active)) { return false }
            return true
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        private static func isTextSelectionOverlay(_ view: UIView) -> Bool {
            var current: UIView? = view
            while let candidate = current {
                let name = String(describing: type(of: candidate))
                if name.contains("EditMenu") || name.contains("CalloutBar") || name.contains("TextSelection")
                    || name.contains("SelectionGrabber") || name.contains("SelectionHandle") {
                    return true
                }
                current = candidate.superview
            }
            return false
        }
    }
}

extension NSAttributedString.Key {
    /// 1-based cited card number that opens when tapped.
    static let askCiteCard = NSAttributedString.Key("ai.snuffle.askCiteCard")
    /// Marks a cited number range so a highlighter band is drawn behind it.
    static let askCiteHighlight = NSAttributedString.Key("ai.snuffle.askCiteHighlight")
}

/// Optional feedback action offered in the selection edit menu for own-key answers (which have no thumbs-down button).
struct AskSelectionFeedback: Equatable {
    var reported: Bool
    var action: @MainActor () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.reported == rhs.reported
    }
}

/// Read-only `UITextView` tuned for 问问 messages: native multi-paragraph selection confined strictly to the text
/// container, highlighter bands drawn behind cited numbers, tap-to-open cited cards, and clean dismissal on tap.
final class SelectableTextView: UITextView, UIGestureRecognizerDelegate {
    var onCite: ((Int) -> Void)?
    var feedback: AskSelectionFeedback?
    var citeHighlightColor: UIColor = .clear {
        didSet {
            if citeHighlightColor != oldValue {
                updateHighlightColor()
            }
        }
    }

    private let highlightView = UIView()
    private let highlightLayer = CAShapeLayer()
    private var lastHighlightSize: CGSize = .zero
    private var highlightsDirty = true
    private var hadSelectionAtTouchDown = false
    private lazy var tapRecognizer: ShortTapRecognizer = {
        let recognizer = ShortTapRecognizer(target: self, action: #selector(handleTap(_:)))
        recognizer.cancelsTouchesInView = false
        recognizer.delaysTouchesBegan = false
        recognizer.delaysTouchesEnded = false
        recognizer.delegate = self
        recognizer.onTouchDown = { [weak self] in
            guard let self else { return }
            self.hadSelectionAtTouchDown = self.selectedTextRange.map { !$0.isEmpty } ?? false
        }
        return recognizer
    }()

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        configure()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configure()
    }

    private func configure() {
        isEditable = false
        isSelectable = true
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        textContainer.lineFragmentPadding = 0
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        adjustsFontForContentSizeCategory = false
        clipsToBounds = false
        tintColor = UIColor(Palette.ink)

        highlightView.isUserInteractionEnabled = false
        highlightView.backgroundColor = .clear
        highlightView.layer.addSublayer(highlightLayer)
        insertSubview(highlightView, at: 0)

        addGestureRecognizer(tapRecognizer)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.updateHighlightColor()
            self.tintColor = UIColor(Palette.ink)
        }
    }

    override var canBecomeFirstResponder: Bool { true }

    override func layoutSubviews() {
        super.layoutSubviews()
        if subviews.first !== highlightView {
            insertSubview(highlightView, at: 0)
        }
        highlightView.frame = bounds
        highlightLayer.frame = highlightView.bounds
        if highlightsDirty || lastHighlightSize != bounds.size {
            lastHighlightSize = bounds.size
            highlightsDirty = false
            updateHighlights()
        }
    }

    func setContent(_ attributed: NSAttributedString, maxLines: Int, highlightColor: UIColor,
                    semantic: UISemanticContentAttribute) {
        let previousSelection = selectedTextRange
        attributedText = attributed
        textContainer.maximumNumberOfLines = maxLines
        textContainer.lineBreakMode = maxLines > 0 ? .byTruncatingTail : .byWordWrapping
        semanticContentAttribute = semantic
        citeHighlightColor = highlightColor
        highlightsDirty = true
        if previousSelection != nil, selectedTextRange == nil {
            AskTextSelection.shared.unregister(self)
        }
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    func clearSelection() {
        if selectedTextRange != nil {
            selectedTextRange = nil
        }
        if isFirstResponder {
            resignFirstResponder()
        }
        AskTextSelection.shared.unregister(self)
    }

    func isPointNearSelectionHandle(_ point: CGPoint) -> Bool {
        guard let range = selectedTextRange, !range.isEmpty else { return false }
        let start = caretRect(for: range.start).insetBy(dx: -24, dy: -24)
        let end = caretRect(for: range.end).insetBy(dx: -24, dy: -24)
        return start.contains(point) || end.contains(point)
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize {
        let limit = CGSize(width: size.width.isFinite ? size.width : .greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        let savedWidth = textContainer.size.width
        let savedHeight = textContainer.size.height
        textContainer.size = limit
        defer {
            textContainer.size = CGSize(width: savedWidth, height: savedHeight)
        }
        if let tlm = textLayoutManager {
            tlm.ensureLayout(for: tlm.documentRange)
            var maxWidth: CGFloat = 0
            var maxY: CGFloat = 0
            var lines = 0
            let maxLines = textContainer.maximumNumberOfLines
            let rtl = semanticContentAttribute == .forceRightToLeft
            tlm.enumerateTextLayoutFragments(from: tlm.documentRange.location, options: [.ensuresLayout]) { fragment in
                for line in fragment.textLineFragments {
                    let frame = line.typographicBounds.offsetBy(dx: fragment.layoutFragmentFrame.minX,
                                                                dy: fragment.layoutFragmentFrame.minY)
                    maxWidth = max(maxWidth, rtl ? line.typographicBounds.width : frame.maxX)
                    maxY = max(maxY, frame.maxY)
                    lines += 1
                    if maxLines > 0, lines >= maxLines {
                        return false
                    }
                }
                if maxLines == 0 {
                    maxY = max(maxY, fragment.layoutFragmentFrame.maxY)
                }
                return true
            }
            if maxY > 0 {
                return CGSize(
                    width: min(ceil(maxWidth + textContainerInset.left + textContainerInset.right), limit.width),
                    height: ceil(maxY + textContainerInset.top + textContainerInset.bottom)
                )
            }
        }
        let fallback = super.sizeThatFits(limit)
        return CGSize(width: min(ceil(fallback.width), limit.width), height: ceil(fallback.height))
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: self)
        if hadSelectionAtTouchDown {
            guard !isPointNearSelectionHandle(point) else { return }
            clearSelection()
            return
        }
        // If double-tap just selected a word during this touch, do not open a cite or clear it.
        if let range = selectedTextRange, !range.isEmpty { return }
        if let card = citedCard(at: point) {
            onCite?(card)
        }
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }

    private func updateHighlightColor() {
        highlightLayer.fillColor = citeHighlightColor.resolvedColor(with: traitCollection).cgColor
    }

    private func updateHighlights() {
        guard let attributed = attributedText, attributed.length > 0 else {
            highlightLayer.path = nil
            return
        }
        let path = CGMutablePath()
        let full = NSRange(location: 0, length: attributed.length)
        attributed.enumerateAttribute(.askCiteHighlight, in: full) { value, range, _ in
            guard (value as? Bool) == true else { return }
            let font = attributed.attribute(.font, at: range.location, effectiveRange: nil) as? UIFont
            let glyphHeight = font?.lineHeight ?? 20
            for rect in rects(for: range) {
                guard rect.width > 0, rect.height > 0 else { continue }
                let h = min(rect.height, glyphHeight)
                let band = CGRect(
                    x: rect.minX - 1,
                    y: rect.minY + h * 0.48,
                    width: rect.width + 2,
                    height: h * 0.4
                )
                path.addPath(CGPath(roundedRect: band, cornerWidth: 2, cornerHeight: 2, transform: nil))
            }
        }
        updateHighlightColor()
        highlightLayer.path = path
    }

    /// Short numbers have the same target as a button. In overlapping padding prefer the nearer glyph.
    func citedCard(at point: CGPoint) -> Int? {
        guard let attributed = attributedText, attributed.length > 0 else { return nil }
        let full = NSRange(location: 0, length: attributed.length)
        var hit: Int?
        var nearest = CGFloat.infinity
        attributed.enumerateAttribute(.askCiteCard, in: full) { value, range, stop in
            guard let card = value as? Int else { return }
            for rect in rects(for: range) {
                let padX = max(6, (44 - rect.width) / 2)
                let padY = max(6, (44 - rect.height) / 2)
                guard rect.insetBy(dx: -padX, dy: -padY).contains(point) else { continue }
                let dx = max(0, abs(point.x - rect.midX) - rect.width / 2)
                let dy = max(0, abs(point.y - rect.midY) - rect.height / 2)
                let distance = dx * dx + dy * dy
                if distance < nearest {
                    hit = card
                    nearest = distance
                    if distance == 0 {
                        stop.pointee = true
                        return
                    }
                }
            }
        }
        return hit
    }

    private func rects(for range: NSRange) -> [CGRect] {
        if let tlm = textLayoutManager, let contentManager = tlm.textContentManager {
            let docStart = contentManager.documentRange.location
            guard let start = contentManager.location(docStart, offsetBy: range.location),
                  let end = contentManager.location(start, offsetBy: range.length),
                  let textRange = NSTextRange(location: start, end: end) else { return [] }
            tlm.ensureLayout(for: textRange)
            var result: [CGRect] = []
            let inset = textContainerInset
            tlm.enumerateTextSegments(in: textRange, type: .standard, options: .rangeNotRequired) { _, frame, _, _ in
                if frame.width > 0, frame.height > 0 {
                    result.append(frame.offsetBy(dx: inset.left, dy: inset.top))
                }
                return true
            }
            return result
        }
        guard let start = position(from: beginningOfDocument, offset: range.location),
              let end = position(from: start, offset: range.length),
              let textRange = textRange(from: start, to: end) else { return [] }
        return selectionRects(for: textRange).map(\.rect).filter { $0.width > 0 && $0.height > 0 }
    }
}

/// SwiftUI bridge for `SelectableTextView` that only mutates the underlying `UITextView` when its `contentKey`
/// changes, preserving any in-flight text selection across scroll or sibling redraws.
struct AskSelectableText<Key: Equatable>: UIViewRepresentable {
    var contentKey: Key
    var makeAttributedText: () -> NSAttributedString
    var maxLines = 0
    var fillsWidth = true
    var highlightColor: Color = .clear
    var onCite: ((Int) -> Void)?
    var feedback: AskSelectionFeedback?
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SelectableTextView {
        let view = SelectableTextView()
        view.delegate = context.coordinator
        apply(to: view, coordinator: context.coordinator, force: true)
        return view
    }

    func updateUIView(_ uiView: SelectableTextView, context: Context) {
        apply(to: uiView, coordinator: context.coordinator, force: false)
    }

    static func dismantleUIView(_ uiView: SelectableTextView, coordinator: Coordinator) {
        uiView.clearSelection()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: SelectableTextView, context: Context) -> CGSize? {
        let proposedWidth = proposal.width
        let limitWidth = proposedWidth ?? .greatestFiniteMagnitude
        let fitted = uiView.sizeThatFits(CGSize(width: limitWidth, height: .greatestFiniteMagnitude))
        let width: CGFloat
        if fillsWidth, let proposedWidth, proposedWidth.isFinite {
            width = proposedWidth
        } else {
            width = min(ceil(fitted.width), limitWidth)
        }
        return CGSize(width: width, height: ceil(fitted.height))
    }

    private func apply(to view: SelectableTextView, coordinator: Coordinator, force: Bool) {
        view.onCite = onCite
        view.feedback = feedback
        let semantic: UISemanticContentAttribute = layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
        let state = Coordinator.State(key: contentKey, maxLines: maxLines, layoutDirection: layoutDirection, colorScheme: colorScheme)
        if force || coordinator.lastState != state {
            coordinator.lastState = state
            view.setContent(makeAttributedText(), maxLines: maxLines, highlightColor: UIColor(highlightColor), semantic: semantic)
        } else {
            view.citeHighlightColor = UIColor(highlightColor)
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        struct State: Equatable {
            var key: Key
            var maxLines: Int
            var layoutDirection: LayoutDirection
            var colorScheme: ColorScheme
        }

        var lastState: State?

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard let selectable = textView as? SelectableTextView else { return }
            if let range = selectable.selectedTextRange, !range.isEmpty {
                AskTextSelection.shared.register(selectable)
            } else {
                AskTextSelection.shared.unregister(selectable)
            }
        }

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange,
                      suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard let selectable = textView as? SelectableTextView, let feedback = selectable.feedback else {
                return UIMenu(children: suggestedActions)
            }
            let report = UIAction(
                title: feedback.reported ? String(localized: "已反馈") : String(localized: "反馈这条回答"),
                image: UIImage(systemName: "flag"),
                attributes: feedback.reported ? [.disabled] : []
            ) { _ in
                feedback.action()
            }
            // Place right after the standard edit menu (Copy / Select All) so both Copy and Feedback stay on page 1.
            var children = suggestedActions
            if let standardIndex = children.firstIndex(where: { ($0 as? UIMenu)?.identifier == .standardEdit }) {
                children.insert(report, at: standardIndex + 1)
            } else {
                children.insert(report, at: 0)
            }
            return UIMenu(children: children)
        }
    }
}

/// Builds `NSAttributedString`s for 问问 prose segments and user questions, matching SwiftUI's `AskProse` and
/// `AskQuestionBubble` typography so switching from streaming to selectable prose never shifts layout.
enum AskAttributedText {
    /// A contiguous run of prose blocks (lead, body paragraphs, and bullet items) rendered as one selectable text view.
    static func prose(_ blocks: [AskParagraphs.Block], cards: Int, layoutDirection: LayoutDirection) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let ink = UIColor(Palette.ink)
        let ink2 = UIColor(Palette.ink2)
        let bulletFont = UIFont.systemFont(ofSize: 16, weight: .bold)
        let writingDirection: NSWritingDirection = layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight

        for (index, block) in blocks.enumerated() {
            let isLast = index == blocks.count - 1
            let nextIsItem = !isLast && blocks[index + 1].item
            let lineSpacing: CGFloat = block.lead ? 3 : 4.5
            // Target gap matches SwiftUI VStack(spacing: 6) between bullet items and VStack(spacing: 14) elsewhere.
            // TextKit includes lineSpacing after a paragraph's final line before paragraphSpacing, so subtract it.
            let targetGap: CGFloat = isLast ? 0 : (block.item && nextIsItem ? 6 : 14)

            let style = NSMutableParagraphStyle()
            style.lineSpacing = lineSpacing
            style.paragraphSpacing = max(0, targetGap - lineSpacing)
            style.alignment = .natural
            style.baseWritingDirection = writingDirection
            if block.item {
                style.firstLineHeadIndent = 0
                style.headIndent = 18
                style.tabStops = [NSTextTab(textAlignment: .natural, location: 18)]
            }

            let baseFont = UIFont.systemFont(ofSize: block.lead ? 18 : 16, weight: block.lead ? .semibold : .regular)
            let citeFont = UIFont.systemFont(ofSize: block.lead ? 18 : 16, weight: .semibold)

            if block.item {
                result.append(NSAttributedString(string: "•\t", attributes: [
                    .font: bulletFont,
                    .foregroundColor: ink2,
                    .paragraphStyle: style
                ]))
            }

            for piece in block.pieces {
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: piece.card != nil ? citeFont : baseFont,
                    .foregroundColor: ink,
                    .paragraphStyle: style
                ]
                if let card = piece.card {
                    attrs[.askCiteHighlight] = true
                    if card <= cards {
                        attrs[.askCiteCard] = card
                    }
                }
                result.append(NSAttributedString(string: piece.text, attributes: attrs))
            }

            if !isLast {
                result.append(NSAttributedString(string: "\n", attributes: [
                    .font: baseFont,
                    .paragraphStyle: style
                ]))
            }
        }
        return result
    }

    /// A user question inside `AskQuestionBubble`.
    static func question(_ text: String, layoutDirection: LayoutDirection) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 3
        style.alignment = .natural
        style.baseWritingDirection = layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight
        return NSAttributedString(string: text, attributes: [
            .font: UIFont.systemFont(ofSize: 16, weight: .regular),
            .foregroundColor: UIColor(Palette.ink),
            .paragraphStyle: style
        ])
    }

    /// Unfolded height of a user question at the given width, for deciding whether to offer 展开 / 收起.
    static func questionHeight(_ text: String, width: CGFloat, layoutDirection: LayoutDirection) -> CGFloat {
        guard width > 0 else { return 0 }
        let view = SelectableTextView()
        let semantic: UISemanticContentAttribute = layoutDirection == .rightToLeft ? .forceRightToLeft : .forceLeftToRight
        view.setContent(question(text, layoutDirection: layoutDirection), maxLines: 0, highlightColor: .clear, semantic: semantic)
        return view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
    }
}
