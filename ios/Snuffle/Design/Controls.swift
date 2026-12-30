import SnuffleKit
import SwiftUI

// Shared controls for the connect flow, project pages and settings, so they match the home screen instead of
// looking like system settings: paper background, white rounded cards, ink capsules and one accent.

/// The service's official mark. Marks that are not a square icon sit on a white tile; a service this build has no
/// mark for shows its initial.
struct PlatformLogo: View {
    var platform: ConnectorID
    var size: CGFloat = 36

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
        let logo = platform.connector?.logo
        Group {
            if let logo {
                Image(logo.asset)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size * logo.scale, height: size * logo.scale)
            } else {
                Text(String(platform.displayName.prefix(1)).uppercased())
                    .font(.system(size: size * 0.45, weight: .bold, design: .rounded))
                    .foregroundStyle(Palette.ink)
            }
        }
        .frame(width: size, height: size)
        .background(logo?.isSquare == true ? Color.clear : Color.white, in: shape)
        .overlay { if logo?.isSquare != true { shape.strokeBorder(Palette.line) } }
        .clipShape(shape)
        .accessibilityHidden(true)
    }
}

/// Crisp tactile press feedback: fast compression on touch-down and a tight spring release.
struct TactilePressStyle: ButtonStyle {
    var scale: CGFloat = 0.96
    var dim: Double = 0.88

    func makeBody(configuration: Configuration) -> some View {
        PressedBody(configuration: configuration, scale: scale, dim: dim)
    }

    private struct PressedBody: View {
        var configuration: Configuration
        var scale: CGFloat
        var dim: Double
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            let pressed = configuration.isPressed
            configuration.label
                .scaleEffect(pressed && !reduceMotion ? scale : 1)
                .opacity(pressed ? dim : 1)
                .animation(
                    pressed ? .easeOut(duration: 0.08) : .spring(response: 0.28, dampingFraction: 0.72),
                    value: pressed
                )
        }
    }
}

/// Subtle physical press response for full cards and tiles without distracting from their content.
struct CardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        TactilePressStyle(scale: 0.985, dim: 0.96).makeBody(configuration: configuration)
    }
}

/// A 44 pt round header button: glass like the navigation bar's own (close, back, history), or ink for the screen's
/// one primary action.
struct RoundIconButton<Icon: View>: View {
    var label: String
    var primary = false
    var action: () -> Void
    @ViewBuilder var icon: Icon

    var body: some View {
        Button(action: action) {
            let icon = icon
                .font(.navIcon)
                .foregroundStyle(primary ? Palette.paper : Palette.ink)
                .frame(width: 44, height: 44)
                .contentShape(Circle())
            if primary {
                icon.background(Palette.ink, in: Circle())
            } else {
                icon.glassBackground(in: Circle())
            }
        }
        .buttonStyle(TactilePressStyle(scale: 0.92, dim: primary ? 0.86 : 0.92))
        .accessibilityLabel(label)
    }
}

extension RoundIconButton where Icon == Image {
    init(systemName: String, label: String, primary: Bool = false, action: @escaping () -> Void) {
        self.init(label: label, primary: primary, action: action) { Image(systemName: systemName) }
    }
}

/// A back button for pages pushed inside a sheet, where the navigation bar is hidden.
struct BackButton: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        RoundIconButton(systemName: "chevron.backward", label: String(localized: "返回")) { dismiss() }
    }
}

/// Big page heading for the sheets: the same weight as the tab titles.
struct PageTitle: View {
    var title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(Typeface.title(32))
                .foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            if let subtitle {
                Text(subtitle)
                    .font(.system(size: 15))
                    .foregroundStyle(Palette.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }
}

extension View {
    /// The left-edge swipe back on a pushed page whose navigation bar is hidden, which UIKit turns off with the bar.
    func swipesBack() -> some View { background(SwipeBack()) }

    /// The paper page every sheet in the connect flow sits on, without the system navigation bar.
    func sheetPage() -> some View {
        background(Palette.paper.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .disableVerticalToolbarIfAvailable()
            .swipesBack()
    }
}

/// A switch in the app's colours: an ink track with an accent knob when on.
struct InkToggleStyle: ToggleStyle {
    @Environment(\.accent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model: AppModel?

    func makeBody(configuration: Configuration) -> some View {
        Button {
            let next = !configuration.isOn
            configuration.isOn = next
            model?.feedback.toggle(on: next)
        } label: {
            HStack(spacing: 12) {
                configuration.label
                    .font(.system(size: 15))
                    .foregroundStyle(Palette.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                SwitchVisual(isOn: configuration.isOn, accent: accent, reduceMotion: reduceMotion)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(SwitchPressStyle())
        .accessibilityValue(configuration.isOn ? String(localized: "开") : String(localized: "关"))
    }

    private struct SwitchVisual: View {
        var isOn: Bool
        var accent: Color
        var reduceMotion: Bool
        @Environment(\.switchPressed) private var pressed

        var body: some View {
            Capsule()
                .fill(isOn ? Palette.ink : Palette.line)
                .frame(width: 52, height: 32)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Capsule()
                        .fill(isOn ? accent : Palette.card)
                        .frame(width: pressed && !reduceMotion ? 32 : 26, height: 26)
                        .padding(3)
                }
                .animation(reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.25, dampingFraction: 0.78), value: isOn)
                .animation(reduceMotion ? nil : .spring(response: 0.2, dampingFraction: 0.75), value: pressed)
        }
    }

    private struct SwitchPressStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.environment(\.switchPressed, configuration.isPressed)
        }
    }
}

private extension EnvironmentValues {
    @Entry var switchPressed = false
}

/// Two to five mutually exclusive choices on a track; the chosen one is ink. A selection none of the options has
/// leaves them all unchosen.
struct ChoiceBar<Value: Hashable>: View {
    var options: [(value: Value, label: LocalizedStringKey)]
    @Binding var selection: Value
    var track = Palette.track
    @Namespace private var pill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                let chosen = option.value == selection
                Button {
                    guard selection != option.value else { return }
                    selection = option.value
                    model?.feedback.select()
                } label: {
                    Text(option.label)
                        .font(.system(size: 13, weight: chosen ? .bold : .semibold))
                        .foregroundStyle(chosen ? Palette.paper : Palette.ink2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .background {
                            if chosen {
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(Palette.ink)
                                    .matchedGeometryEffect(id: "choice", in: pill)
                            }
                        }
                        .frame(minHeight: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(TactilePressStyle(scale: 0.97, dim: chosen ? 1 : 0.7))
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .padding(3)
        .background(track, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .animation(reduceMotion ? .easeOut(duration: 0.14) : .spring(duration: 0.28, bounce: 0.12), value: selection)
    }
}

/// A rule between rows inside a card.
struct RowDivider: View {
    var body: some View { Palette.line.frame(height: 1) }
}

/// The colour dots for a project's badge.
struct TintDots: View {
    @Binding var tint: ProjectTint
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
        HStack(spacing: 4) {
            ForEach(ProjectTint.allCases, id: \.self) { item in
                let selected = tint == item
                Button {
                    guard tint != item else { return }
                    tint = item
                    model?.feedback.select()
                } label: {
                    Circle()
                        .fill(item.color)
                        .frame(width: 26, height: 26)
                        .overlay(Circle().strokeBorder(Palette.ink, lineWidth: selected ? 2.5 : 0).padding(-4))
                        .frame(width: 42, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(TactilePressStyle(scale: 0.9, dim: 0.92))
                .accessibilityLabel(item.label)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.14) : .spring(response: 0.24, dampingFraction: 0.72), value: tint)
    }
}

extension ProjectTint {
    var label: String {
        switch self {
        case .ink: String(localized: "墨黑")
        case .coral: String(localized: "珊瑚")
        case .cocoa: String(localized: "可可")
        case .ocean: String(localized: "海蓝")
        case .moss: String(localized: "苔绿")
        case .plum: String(localized: "梅紫")
        }
    }
}

/// A numbered instruction. `text` is Markdown, so `**bold**` marks what to look for on the other site.
struct NumberedStep: View {
    var number: Int
    var text: LocalizedStringKey

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(verbatim: "\(number)")
                .font(.system(size: 13, weight: .heavy))
                .foregroundStyle(Palette.paper)
                .frame(width: 26, height: 26)
                .background(Palette.ink, in: Circle())
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            Text(text)
                .font(.system(size: 15))
                .foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// "密钥没问题" and friends: a green capsule with a tick.
struct SuccessBadge: View {
    var text: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark")
            Text(text)
        }
        .font(.system(size: 13, weight: .bold))
        .foregroundStyle(Palette.up)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Palette.upSoft, in: Capsule())
    }
}

/// A pill-shaped link out to another site.
struct OutLink: View {
    var title: String
    var url: URL

    var body: some View {
        Link(destination: url) {
            HStack(spacing: 6) {
                // A page's title can run long: one line in the pill.
                Text(title).lineLimit(1)
                Image(systemName: "arrow.up.forward").font(.metaIcon)
            }
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 14)
            .frame(minHeight: 40)
            .background(Palette.pill, in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(TactilePressStyle(scale: 0.96, dim: 0.85))
    }
}

/// Red error text under a form.
struct ErrorText: View {
    var text: String?

    var body: some View {
        if let text {
            Text(text)
                .font(.system(size: 14))
                .foregroundStyle(Palette.bad)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
        }
    }
}

extension View {
    /// The page's one button, pinned under its scrolling content on the page's paper down to the screen's edge, so
    /// nothing scrolls into view through it, a dimmed button included.
    func pinnedToBottom() -> some View {
        padding(.horizontal, 16)
            .padding(.top, 8)
            .background(Palette.paper.ignoresSafeArea(edges: .bottom))
    }
}

func describe(_ error: Error) -> String {
    (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
}

extension String {
    func ifEmpty(_ fallback: String) -> String { isEmpty ? fallback : self }
}

/// Lays its children out in lines, starting a new line when the next one does not fit; each line from the leading
/// edge, or centered.
struct FlowLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat
    var centered = false

    struct Cache {
        var idealSizes: [CGSize] = []
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache(idealSizes: subviews.map { $0.sizeThatFits(.unspecified) })
    }

    func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.idealSizes = subviews.map { $0.sizeThatFits(.unspecified) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = lines(subviews, width: width, cache: cache)
        let height = rows.reduce(0) { $0 + $1.height } + CGFloat(max(0, rows.count - 1)) * lineSpacing
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        var y = bounds.minY
        for line in lines(subviews, width: bounds.width, cache: cache) {
            var x = bounds.minX + (centered ? max(0, bounds.width - line.width) / 2 : 0)
            for item in line.items {
                subviews[item.index].place(at: CGPoint(x: x, y: y + (line.height - item.size.height) / 2), proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing
            }
            y += line.height + lineSpacing
        }
    }

    private func lines(_ subviews: Subviews, width: CGFloat, cache: Cache) -> [(items: [(index: Int, size: CGSize)], width: CGFloat, height: CGFloat)] {
        var lines: [(items: [(index: Int, size: CGSize)], width: CGFloat, height: CGFloat)] = []
        for index in subviews.indices {
            let ideal = index < cache.idealSizes.count ? cache.idealSizes[index] : subviews[index].sizeThatFits(.unspecified)
            let size = ideal.width > width ? subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)) : ideal
            if let last = lines.last, last.width + spacing + size.width <= width {
                lines[lines.count - 1].items.append((index, size))
                lines[lines.count - 1].width += spacing + size.width
                lines[lines.count - 1].height = max(last.height, size.height)
            } else {
                lines.append(([(index, size)], size.width, size.height))
            }
        }
        return lines
    }
}

/// A chip in a sideways row that narrows what shows: a project's dashboards, a GitHub account's repositories. The
/// picked one is ink; a dashed one with an icon steps out of the row (every dashboard, adding repositories on GitHub).
struct FilterChip: View {
    var title: String
    var selected: Bool
    var icon: String?
    var dashed = false
    /// Waiting on what the chip started: a spinner in place of the icon, and no second tap.
    var busy = false
    var action: () -> Void
    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
        Button {
            if !selected { model?.feedback.select() }
            action()
        } label: {
            HStack(spacing: 6) {
                if busy {
                    ProgressView().controlSize(.small)
                } else if let icon {
                    Image(systemName: icon).font(.system(size: 12, weight: .bold))
                }
                Text(verbatim: title).lineLimit(1)
            }
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(selected ? Palette.card : Palette.ink)
            .padding(.horizontal, 15)
            .frame(height: 40)
            .background(selected ? Palette.ink : dashed ? Color.clear : Palette.card, in: Capsule())
            .overlay {
                if dashed { Capsule().strokeBorder(Palette.faint, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])) }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.16), value: selected)
        }
        .buttonStyle(TactilePressStyle(scale: 0.96, dim: 0.9))
        .disabled(busy)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Turns the navigation controller's edge swipe back on while the page holding it shows, for as long as there is a
/// page to go back to.
private struct SwipeBack: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        private weak var previousDelegate: (any UIGestureRecognizerDelegate)?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let pop = navigationController?.interactivePopGestureRecognizer else { return }
            if pop.delegate !== self {
                previousDelegate = pop.delegate
                pop.delegate = self
            }
            pop.isEnabled = true
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            if let pop = navigationController?.interactivePopGestureRecognizer, pop.delegate === self {
                pop.delegate = previousDelegate
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let nav = navigationController else { return false }
            return nav.viewControllers.count > 1 && nav.transitionCoordinator == nil
        }
    }
}
