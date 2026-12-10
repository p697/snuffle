import Charts
import SwiftUI

/// A shared plot for ordered categories. Keep raw keys for selection even when two formatted dates look alike.
struct CategoryChart<Marks: ChartContent>: View {
    let labels: [String]
    @Binding var selected: String?
    var caption: (String) -> String = { $0 }
    @ChartContentBuilder var marks: () -> Marks

    @Environment(AppModel.self) private var model: AppModel?
    @ScaledMetric(relativeTo: .caption2) private var fontSize: CGFloat = 11
    @State private var plotWidth: CGFloat = 0
    @State private var ticks: [String: CategoryAxis.Tick] = [:]

    private struct TickKey: Equatable {
        var labels: [String]
        var plotWidth: CGFloat
        var fontSize: CGFloat
    }

    var body: some View {
        let tickKey = TickKey(labels: labels, plotWidth: plotWidth.rounded(), fontSize: fontSize)
        Chart {
            marks()
            if let selected, labels.contains(selected) {
                RuleMark(x: .value("横轴", selected))
                    .foregroundStyle(Palette.faint)
                    .lineStyle(StrokeStyle(lineWidth: 1))
                    .accessibilityHidden(true)
            }
        }
        .chartLegend(.hidden)
        .chartXAxis {
            // iOS 27 can emit every category even when values lists only a subset. Filter the marks themselves.
            AxisMarks(values: labels) { value in
                if let key = value.as(String.self), let tick = ticks[key] {
                    AxisValueLabel(anchor: tick.anchor) {
                        Text(verbatim: tick.text)
                            .font(.system(size: fontSize))
                            .foregroundStyle(Palette.ink2)
                            .lineLimit(1)
                            // `ticks` measured it and kept it clear of its neighbours; Charts would otherwise squeeze the first one.
                            .fixedSize()
                    }
                }
            }
        }
        .chartPlotStyle { plot in
            plot.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { plotWidth = $0 }
        }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                if let frame = proxy.plotFrame {
                    let rect = geometry[frame]
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .frame(width: rect.width, height: rect.height)
                        .onTapGesture { point in
                            let label: String? = proxy.value(atX: point.x)
                            let next = label == selected ? nil : label
                            if next != selected {
                                selected = next
                                model?.feedback.select()
                            }
                        }
                        .gesture(ChartPan { location in
                            let x = max(0, min(rect.width - 0.5, location.x))
                            if let key: String = proxy.value(atX: x), selected != key {
                                selected = key
                                model?.feedback.select()
                            }
                        })
                        .position(x: rect.midX, y: rect.midY)
                        .accessibilityHidden(true)
                }
            }
        }
        .onChange(of: tickKey, initial: true) { _, key in
            ticks = CategoryAxis.ticks(key.labels, plotWidth: key.plotWidth, fontSize: key.fontSize, caption: caption)
        }
        .onChange(of: labels) { selected = nil }
    }
}

/// Reject vertical gestures before recognition so the surrounding transcript or dashboard can scroll.
struct ChartPan: UIGestureRecognizerRepresentable {
    var isEnabled = true
    var end: () -> Void = {}
    /// Called on gesture cancellation; defaults to `end` when unset.
    var cancel: (() -> Void)? = nil
    var inspect: (CGPoint) -> Void

    final class Direction: NSObject, UIGestureRecognizerDelegate {
        var isEnabled = true

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard isEnabled, let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            if velocity.x != 0 || velocity.y != 0 {
                return abs(velocity.x) > abs(velocity.y)
            }
            let translation = pan.translation(in: pan.view)
            return abs(translation.x) > abs(translation.y)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Direction { Direction() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began where isEnabled, .changed where isEnabled:
            inspect(context.converter.location(in: .local))
        case .ended:
            end()
        case .cancelled, .failed:
            (cancel ?? end)()
        default:
            break
        }
    }
}

enum CategoryAxis {
    struct Tick {
        var text: String
        var anchor: UnitPoint
    }

    /// Try evenly spaced ticks including both ends. Measure only candidates in the actual axis font.
    /// At most 12 + 11 + ... + 1 candidates, even for a dashboard with thousands of points.
    static func ticks(_ labels: [String], plotWidth: CGFloat, fontSize: CGFloat,
                      caption: (String) -> String) -> [String: Tick] {
        guard !labels.isEmpty, plotWidth > 0 else { return [:] }
        let font = UIFont.systemFont(ofSize: fontSize)
        let slot = plotWidth / CGFloat(labels.count)
        let limit = min(labels.count, 12, max(2, Int(plotWidth / 32)))
        var measured: [Int: (String, CGFloat)] = [:]
        for count in stride(from: limit, through: 1, by: -1) {
            var ticks: [String: Tick] = [:]
            var right: CGFloat = -8
            for i in 0..<count {
                let last = labels.count - 1
                let index = count == 1 ? last : Int((Double(last * i) / Double(count - 1)).rounded())
                if measured[index] == nil {
                    let text = caption(labels[index])
                    measured[index] = (text, max(1, ceil((text as NSString).size(withAttributes: [.font: font]).width)))
                }
                let (text, width) = measured[index]!
                let center = (CGFloat(index) + 0.5) * slot
                let left = max(0, min(center - width / 2, plotWidth - width))
                guard left >= right + 8 else { break }
                ticks[labels[index]] = Tick(text: text, anchor: UnitPoint(x: (center - left) / width, y: 0))
                right = left + width
            }
            if ticks.count == count { return ticks }
        }
        return [:]
    }
}
