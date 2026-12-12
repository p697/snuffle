import SwiftUI

/// Single source of truth for Snuffle's adaptive layout across standard slab iPhones, iPhone Duo
/// (outer 466×678 display, inner 951×669 landscape, inner 669×951 portrait, partially folded postures),
/// and Split View multitasking. Driven strictly by Size Classes, container geometry, system vertical bar
/// placement (`toolbarVerticalEdge`), and `DeviceHinge` — never hardcoded device model checks.
struct AdaptiveMetrics: Equatable, Sendable {
    enum Chrome: Equatable, Sendable {
        /// Classic bottom tab bar + centered yellow refresh button (standard iPhone, Duo inner portrait, compact Split View).
        case bottomBar
        /// Floating glass vertical tab capsule + standalone yellow refresh button occupying iOS 27's asymmetric side
        /// vertical strip (iPhone Duo outer display AND unfolded inner landscape).
        case verticalRail(HorizontalEdge)
    }

    var chrome: Chrome = .bottomBar
    /// Available content width after subtracting any horizontal system safe area / vertical rail strip.
    var contentWidth: CGFloat = 393
    /// Full scene height (including top/bottom safe areas) used to detect short canvases such as 678pt outer / 669pt landscape.
    var sceneHeight: CGFloat = 852
    /// Horizontal size class of the scene.
    var isRegularWidth = false
    /// Physical hinge is partially open (book or tabletop posture on iPhone Duo, iOS 27.1+).
    var isPartiallyFolded = false
    var nearDeskAngle = false
    /// Measured width of the system's asymmetric side safe area strip when `chrome` is `.verticalRail`; 0 elsewhere.
    var verticalRailWidth: CGFloat = 0
    /// True when the system reserves a vertical side strip (camera/clock/status ring) on either horizontal edge,
    /// including iPhone Duo's outer display and unfolded inner landscape display.
    var hasHorizontalSafeAreaStrip = false
    var topInset: CGFloat = 0

    /// On a wide, open portrait canvas the clock and status ring only occupy the upper right corner
    /// of the tall top inset. Leave space for both, plus a gap before the last app control.
    var overviewStatusRow: (top: CGFloat, clearance: CGFloat)? {
        guard usesWideSingleColumn, !isPartiallyFolded, !usesSideRail, sceneHeight > contentWidth,
              topInset >= 64, topInset <= 104 else { return nil }
        return (max(12, topInset - 56), max(124, topInset * 1.6))
    }

    /// True when content has room for a hinge-aligned two-pane workspace (e.g., iPhone Duo inner landscape ~867pt).
    var usesDualPane: Bool { isRegularWidth && contentWidth >= 680 }
    /// True when content is a wide single column (e.g., iPhone Duo inner portrait 669pt).
    var usesWideSingleColumn: Bool { isRegularWidth && !usesDualPane && contentWidth >= 500 }
    var usesDesk: Bool {
        isPartiallyFolded && nearDeskAngle && usesWideSingleColumn && !usesSideRail && sceneHeight > contentWidth
    }
    /// True on shorter displays like iPhone Duo's 678pt outer screen or 669pt landscape heights.
    var isShortHeight: Bool { sceneHeight < 710 }
    /// True when navigation sits inside the system's vertical side strip rather than at the bottom.
    var usesSideRail: Bool { chrome != .bottomBar }
    /// Spacing between dual panes; widens slightly when partially folded so controls stay clear of the hinge crease.
    var paneGap: CGFloat { isPartiallyFolded ? 24 : 0 }
    /// On a flat display, split the usable space after the rail. Only a physical fold
    /// needs compensation for the rail and a gap around the center of the scene.
    var leadingPaneWidth: CGFloat {
        let available = contentWidth - paneGap - 1
        guard isPartiallyFolded else { return available / 2 }
        let shift = chrome == .verticalRail(.leading) ? -verticalRailWidth : verticalRailWidth
        return max(320, min((available + shift) / 2, available - 320))
    }

    /// History is navigation. Give suggested questions slightly more room for their labels.
    var historyWidth: CGFloat {
        guard !isPartiallyFolded else { return leadingPaneWidth }
        return min(332, max(272, (contentWidth - 1) * 0.34).rounded())
    }

    var suggestionsWidth: CGFloat {
        guard !isPartiallyFolded else { return leadingPaneWidth }
        return min(400, max(300, (contentWidth - 1) * 0.40).rounded())
    }

    var overlayWidth: CGFloat? {
        guard usesDualPane else { return nil }
        return chrome == .verticalRail(.leading) ? leadingPaneWidth : contentWidth - leadingPaneWidth - paneGap - 1
    }

    var overlayAlignment: Alignment {
        guard usesDualPane else { return .center }
        return chrome == .verticalRail(.leading) ? .leading : .trailing
    }

    /// Unified top padding for every top-level tab and dual-pane header so left and right panes align to one baseline,
    /// and outer-display headers clear the top bezel cleanly when the status bar is vertical.
    var paneTopPadding: CGFloat { (isRegularWidth || hasHorizontalSafeAreaStrip) ? 14 : 8 }

    /// Minimum width for the vertical rail strip on iPhone Duo outer display and inner landscape.
    static let defaultVerticalRailWidth: CGFloat = 82
    static let railCapsuleWidth: CGFloat = 68
    /// The clock and signal ring sit 48 pt from the outer edge. Center only the controls
    /// on that axis, preserving the actual safe-area width for page layout and the hinge.
    /// A wider system inset can move the controls further in, never nearer the edge.
    var railControlsWidth: CGFloat {
        usesSideRail ? max(verticalRailWidth, Self.railCapsuleWidth + 2 * 14) : 0
    }
    /// Top clearance inside the vertical rail strip reserved for camera hole, vertical clock,
    /// circular status ring, and pushed navigation `<` back button.
    static let verticalRailTopClearance: CGFloat = 234
    /// Comfortable reading measure for Ask transcripts, composers, and centered sheets on wide screens.
    static let readableMaxWidth: CGFloat = 580
    /// Maximum width for floating notices, landed bars, and cat nudge bubbles on wide screens.
    static let floatingBarMaxWidth: CGFloat = 390

    /// Hysteresis keeps a small adjustment to the viewing angle from bouncing out of the desk.
    static func deskAngle(degrees: Double?, wasActive: Bool) -> Bool {
        guard let degrees else { return false }
        return (wasActive ? 50...150 : 65...140).contains(degrees)
    }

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
        let regularWidth = horizontalSizeClass == .regular && verticalSizeClass != .compact && width >= 600

        // Detect iOS 27's asymmetric vertical side strip on BOTH iPhone Duo outer display (466×678)
        // and unfolded inner landscape (951×669), as well as any Split View pane carrying a vertical bar.
        let detectedEdge: HorizontalEdge? = {
            if let verticalToolbarEdge { return verticalToolbarEdge }
            // Asymmetric side safe area (>= 48pt on one side, < 24pt on the other) during regular vertical height
            // reliably identifies the vertical chrome strip even inside custom navigation containers.
            guard verticalSizeClass != .compact else { return nil }
            if safeAreaInsets.trailing >= 48, safeAreaInsets.leading < 24 { return .trailing }
            if safeAreaInsets.leading >= 48, safeAreaInsets.trailing < 24 { return .leading }
            return nil
        }()

        if let edge = detectedEdge {
            let inset = edge == .trailing ? safeAreaInsets.trailing : safeAreaInsets.leading
            let railWidth = max(defaultVerticalRailWidth, inset)
            return AdaptiveMetrics(
                chrome: .verticalRail(edge),
                contentWidth: max(0, width - railWidth),
                sceneHeight: height,
                isRegularWidth: regularWidth,
                isPartiallyFolded: hingePartiallyOpen,
                verticalRailWidth: railWidth,
                hasHorizontalSafeAreaStrip: true
            )
        }

        // Standard slab iPhone, Duo inner portrait (669×951), or compact Split View pane without a vertical strip.
        let sideInsets = safeAreaInsets.leading + safeAreaInsets.trailing
        return AdaptiveMetrics(
            chrome: .bottomBar,
            contentWidth: max(0, width - sideInsets),
            sceneHeight: height,
            isRegularWidth: regularWidth,
            isPartiallyFolded: hingePartiallyOpen,
            verticalRailWidth: 0,
            hasHorizontalSafeAreaStrip: false,
            topInset: safeAreaInsets.top
        )
    }
}

extension EnvironmentValues {
    @Entry var adaptive = AdaptiveMetrics()
}

/// Measures the scene's geometry, safe areas, size classes, and iOS 27.1+ Duo traits (`toolbarVerticalEdge`)
/// synchronously via a wrapping `GeometryReader` so frame 0 always receives the true posture with zero `@State` lag.
struct AdaptiveLayoutHost<Content: View>: View {
    @ViewBuilder var content: Content
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        GeometryReader { proxy in
            let fullSize = CGSize(
                width: proxy.size.width + proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing,
                height: proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom
            )
            AdaptiveTraitReader(
                horizontalSizeClass: horizontalSizeClass,
                verticalSizeClass: verticalSizeClass,
                windowSize: fullSize,
                safeAreaInsets: proxy.safeAreaInsets
            ) { metrics in
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .environment(\.adaptive, metrics)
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
    @State private var nearDeskAngle = false

    var body: some View {
        var metrics = AdaptiveMetrics.resolve(
            horizontalSizeClass: horizontalSizeClass,
            verticalSizeClass: verticalSizeClass,
            windowSize: windowSize,
            safeAreaInsets: safeAreaInsets,
            verticalToolbarEdge: toolbarVerticalEdge,
            hingePartiallyOpen: hingePartiallyOpen
        )
        metrics.nearDeskAngle = nearDeskAngle
        return content(metrics)
            .onHingeChange { _, next in
                let partial = next.hinge?.status == .partiallyOpen
                let nearRightAngle = AdaptiveMetrics.deskAngle(
                    degrees: partial ? next.hinge?.angle.degrees : nil, wasActive: nearDeskAngle
                )
                if nearRightAngle != nearDeskAngle { nearDeskAngle = nearRightAngle }
                if hingePartiallyOpen != partial { hingePartiallyOpen = partial }
            }
    }
}

extension View {
    /// Explicitly restores automatic vertical bar placement on main tabbed content (iOS 27.1+) so dismissing
    /// full-bleed posters or sheets that disabled it immediately reclaims `toolbarVerticalEdge`.
    @ViewBuilder
    func enableVerticalToolbarIfAvailable() -> some View {
        if #available(iOS 27.1, *) {
            toolbarVerticalBehavior(.automatic)
        } else {
            self
        }
    }

    /// Opts full-bleed poster screens (Welcome, Paywall, Award Certificate) and modal sheets out of iOS 27's
    /// vertical side bar so they span the full width without an exposed gutter.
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

/// Keep the rule centered in the extra clearance reserved for a partially folded display.
struct PaneDivider: View {
    @Environment(\.adaptive) private var adaptive

    var body: some View {
        Palette.line.frame(width: 1)
            .frame(width: adaptive.paneGap + 1)
            .background(Palette.paper)
            .ignoresSafeArea(edges: .vertical)
    }
}
