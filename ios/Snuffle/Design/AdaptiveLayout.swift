import SwiftUI

/// Single source of truth for Snuffle's adaptive layout across standard slab iPhones, iPhone Duo
/// (outer 466×678 display, inner 951×669 landscape, inner 669×951 portrait, partially folded postures),
/// and Split View multitasking. Driven strictly by Size Classes, container geometry, system vertical bar
/// placement (`toolbarVerticalEdge`), and `DeviceHinge` — never hardcoded device model checks.
struct AdaptiveMetrics: Equatable, Sendable {
    enum Chrome: Equatable, Sendable {
        /// Classic floating bottom tab bar + centered yellow refresh button (standard iPhone & Split View).
        case bottomBar
        /// Side vertical refresh rail occupying iOS 27's asymmetric vertical bar strip (iPhone Duo outer display).
        case outerRail(HorizontalEdge)
        /// Persistent leading navigation rail with bottom-left refresh pedestal (iPhone Duo inner display / regular width).
        case leadingRail
    }

    var chrome: Chrome = .bottomBar
    /// Available content width after subtracting the leading rail (or outer rail) and any horizontal system safe area
    /// (such as iPhone Duo's trailing clock/signal strip on both outer display and inner landscape).
    var contentWidth: CGFloat = 393
    /// Full scene height (including top/bottom safe areas) used to detect short canvases such as the 678pt outer display.
    var sceneHeight: CGFloat = 852
    /// Horizontal size class of the scene.
    var isRegularWidth = false
    /// Physical hinge is partially open (book or tabletop posture on iPhone Duo, iOS 27.1+).
    var isPartiallyFolded = false
    /// Measured width of the system's asymmetric side safe area on the outer display; 0 elsewhere.
    var outerRailWidth: CGFloat = 0
    /// True when the system reserves a vertical side strip (camera/clock/status ring) on either horizontal edge,
    /// including iPhone Duo's outer display and unfolded inner landscape display.
    var hasHorizontalSafeAreaStrip = false

    /// True when content has room for a hinge-aligned two-pane workspace (e.g., iPhone Duo inner landscape ~787pt).
    var usesDualPane: Bool { isRegularWidth && contentWidth >= 680 }
    /// True when content is a wide single column (e.g., iPhone Duo inner portrait ~585pt).
    var usesWideSingleColumn: Bool { isRegularWidth && !usesDualPane && contentWidth >= 500 }
    /// True on shorter displays like iPhone Duo's 678pt outer screen or compact landscape heights.
    var isShortHeight: Bool { sceneHeight < 710 }
    /// True when an asymmetric vertical rail sits on one side (iPhone Duo outer display).
    var hasOuterRail: Bool {
        if case .outerRail = chrome { true } else { false }
    }
    /// True when navigation sits on either side rail rather than at the bottom.
    var usesSideRail: Bool { chrome != .bottomBar }
    /// Spacing between dual panes; widens slightly when partially folded so controls stay clear of the hinge crease.
    var paneGap: CGFloat { isPartiallyFolded ? 24 : 0 }
    /// Unified top padding for every top-level tab and dual-pane header so left and right panes align to one baseline.
    var paneTopPadding: CGFloat { isRegularWidth ? 14 : 8 }

    /// Leading navigation rail width on regular-width screens.
    static let leadingRailWidth: CGFloat = 84
    /// Minimum width for the outer display vertical rail.
    static let defaultOuterRailWidth: CGFloat = 82
    /// Top clearance inside the outer display vertical rail reserved for camera hole, vertical clock,
    /// circular status ring, and pushed navigation `<` back button.
    static let outerRailTopClearance: CGFloat = 224
    /// Comfortable reading measure for Ask transcripts, composers, and centered sheets on wide screens.
    static let readableMaxWidth: CGFloat = 580
    /// Maximum width for floating notices, landed bars, and cat nudge bubbles on wide screens.
    static let floatingBarMaxWidth: CGFloat = 390

    /// Resolves adaptive metrics purely from environment traits and window geometry.
    static func resolve(
        horizontalSizeClass: UserInterfaceSizeClass?,
        verticalSizeClass: UserInterfaceSizeClass?,
        windowSize: CGSize,
        safeAreaInsets: EdgeInsets,
        verticalToolbarEdge: HorizontalEdge?,
        hingePartiallyOpen: Bool
    ) -> AdaptiveMetrics {
        let width = max(1, windowSize.width)
        let height = max(1, windowSize.height)

        // Regular-width canvas (iPhone Duo unfolded inner display, portrait or landscape).
        if horizontalSizeClass == .regular, width >= 600 {
            let sideInsets = safeAreaInsets.leading + safeAreaInsets.trailing
            return AdaptiveMetrics(
                chrome: .leadingRail,
                contentWidth: max(0, width - sideInsets - leadingRailWidth),
                sceneHeight: height,
                isRegularWidth: true,
                isPartiallyFolded: hingePartiallyOpen,
                outerRailWidth: 0,
                hasHorizontalSafeAreaStrip: safeAreaInsets.leading >= 44 || safeAreaInsets.trailing >= 44
            )
        }

        // Compact-width canvas with an asymmetric side vertical bar (iPhone Duo outer display).
        let detectedEdge: HorizontalEdge? = {
            if let verticalToolbarEdge { return verticalToolbarEdge }
            // Asymmetric side safe area (>= 56pt on one side, < 24pt on the other) during regular vertical height
            // reliably identifies the outer display vertical chrome even inside custom navigation containers.
            guard verticalSizeClass != .compact else { return nil }
            if safeAreaInsets.trailing >= 56, safeAreaInsets.leading < 24 { return .trailing }
            if safeAreaInsets.leading >= 56, safeAreaInsets.trailing < 24 { return .leading }
            return nil
        }()

        if let edge = detectedEdge {
            let inset = edge == .trailing ? safeAreaInsets.trailing : safeAreaInsets.leading
            let railWidth = max(defaultOuterRailWidth, inset)
            return AdaptiveMetrics(
                chrome: .outerRail(edge),
                contentWidth: max(0, width - railWidth),
                sceneHeight: height,
                isRegularWidth: false,
                isPartiallyFolded: hingePartiallyOpen,
                outerRailWidth: railWidth,
                hasHorizontalSafeAreaStrip: true
            )
        }

        // Standard slab iPhone or Split View compact pane.
        return AdaptiveMetrics(
            chrome: .bottomBar,
            contentWidth: width,
            sceneHeight: height,
            isRegularWidth: false,
            isPartiallyFolded: hingePartiallyOpen,
            outerRailWidth: 0,
            hasHorizontalSafeAreaStrip: false
        )
    }
}

extension EnvironmentValues {
    @Entry var adaptive = AdaptiveMetrics()
}

/// Measures the scene's geometry, safe areas, size classes, and iOS 27.1+ Duo traits (`toolbarVerticalEdge`),
/// publishing `AdaptiveMetrics` to the entire subtree.
struct AdaptiveLayoutHost<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var windowSize = CGSize(width: 393, height: 852)
    @State private var safeAreaInsets = EdgeInsets()

    var body: some View {
        AdaptiveTraitReader(
            horizontalSizeClass: horizontalSizeClass,
            verticalSizeClass: verticalSizeClass,
            windowSize: windowSize,
            safeAreaInsets: safeAreaInsets
        ) { metrics in
            content
                .environment(\.adaptive, metrics)
        }
        .background {
            GeometryReader { proxy in
                let fullSize = CGSize(
                    width: proxy.size.width + proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing,
                    height: proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom
                )
                Color.clear
                    .onChange(of: fullSize, initial: true) { _, next in
                        if abs(next.width - windowSize.width) > 0.5 || abs(next.height - windowSize.height) > 0.5 {
                            windowSize = next
                        }
                    }
                    .onChange(of: proxy.safeAreaInsets, initial: true) { _, next in
                        if next != safeAreaInsets { safeAreaInsets = next }
                    }
            }
        }
    }
}

/// Reads iOS 27.1+ `toolbarVerticalEdge` when available while remaining fully compatible with iOS 18–26.
private struct AdaptiveTraitReader<Content: View>: View {
    var horizontalSizeClass: UserInterfaceSizeClass?
    var verticalSizeClass: UserInterfaceSizeClass?
    var windowSize: CGSize
    var safeAreaInsets: EdgeInsets
    @ViewBuilder var content: (AdaptiveMetrics) -> Content

    var body: some View {
        if #available(iOS 27.1, *) {
            AdaptiveTraitReader27(
                horizontalSizeClass: horizontalSizeClass,
                verticalSizeClass: verticalSizeClass,
                windowSize: windowSize,
                safeAreaInsets: safeAreaInsets,
                content: content
            )
        } else {
            content(AdaptiveMetrics.resolve(
                horizontalSizeClass: horizontalSizeClass,
                verticalSizeClass: verticalSizeClass,
                windowSize: windowSize,
                safeAreaInsets: safeAreaInsets,
                verticalToolbarEdge: nil,
                hingePartiallyOpen: false
            ))
        }
    }
}

@available(iOS 27.1, *)
private struct AdaptiveTraitReader27<Content: View>: View {
    var horizontalSizeClass: UserInterfaceSizeClass?
    var verticalSizeClass: UserInterfaceSizeClass?
    var windowSize: CGSize
    var safeAreaInsets: EdgeInsets
    @ViewBuilder var content: (AdaptiveMetrics) -> Content
    @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge
    @State private var hingePartiallyOpen = false

    var body: some View {
        content(AdaptiveMetrics.resolve(
            horizontalSizeClass: horizontalSizeClass,
            verticalSizeClass: verticalSizeClass,
            windowSize: windowSize,
            safeAreaInsets: safeAreaInsets,
            verticalToolbarEdge: toolbarVerticalEdge,
            hingePartiallyOpen: hingePartiallyOpen
        ))
        .onHingeChange { _, next in
            let partial = next.hinge?.status == .partiallyOpen
            if hingePartiallyOpen != partial { hingePartiallyOpen = partial }
        }
    }
}

extension View {
    /// Opts full-bleed poster screens (Welcome, Paywall, Award Certificate) out of iOS 27's vertical side bar
    /// on iPhone Duo's outer display so the poster and bottom panel span the entire width without an exposed gutter.
    @ViewBuilder
    func disableVerticalToolbarIfAvailable() -> some View {
        if #available(iOS 27.1, *) {
            toolbarVerticalBehavior(.disabled)
        } else {
            self
        }
    }

    /// Constrains a single-column content stack to a comfortable reading width on regular-width displays.
    @ViewBuilder
    func readableWidth(_ maxWidth: CGFloat = AdaptiveMetrics.readableMaxWidth, active: Bool) -> some View {
        if active {
            frame(maxWidth: maxWidth)
                .frame(maxWidth: .infinity)
        } else {
            self
        }
    }
}
