import SnuffleKit
import SwiftUI

/// A day's refreshes on a till receipt that comes out of the slot the cat sits on: each that brought something on a
/// line of its own, those that did not folded together, the total and the day's barcode at the end.
struct RecapReceipt: View {
    var recap: DayRecap
    var today: Bool
    /// Shows the last refresh's marks on the cards again; nil when there are none.
    var replay: (() -> Void)?

    @Environment(AppModel.self) private var model
    @Environment(\.accent) private var accent
    @Environment(\.adaptive) private var adaptive
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var open: Int?
    @State private var printed = false
    @State private var slotHeight: CGFloat = 600

    private static let catWidth: CGFloat = 92

    var body: some View {
        let text = RecapText(model)
        VStack(spacing: 0) {
            hero
            ScrollView {
                paper(text)
                    .padding(.horizontal, 13)
                    .padding(.bottom, 30)
                    .offset(y: printed || reduceMotion ? 0 : -slotHeight)
            }
            .scrollIndicators(.hidden)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { slotHeight = $0 }
            // The paper starts behind the slot's middle and is cut there.
            .padding(.top, 7)
            .overlay(alignment: .top) { slot }
        }
        .padding(.horizontal, 20)
        .onAppear {
            withAnimation(.timingCurve(0.2, 0.7, 0.3, 1, duration: 0.75)) { printed = true }
        }
    }

    // MARK: Over the slot

    private var hero: some View {
        HStack(alignment: .lastTextBaseline, spacing: 10) {
            Text(verbatim: String(recap.looks.count))
                .font(Typeface.number(adaptive.isShortHeight ? 72 : 92))
                .foregroundStyle(scheme == .dark ? accent : Palette.ink)
                .fixedSize()
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: RecapText.refreshes(recap.looks.count))
                Text(verbatim: RecapText.hits(recap.hits))
            }
            .font(.system(size: 14, weight: .bold))
            .foregroundStyle(Palette.ink)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            Spacer(minLength: Self.catWidth + 16)
        }
        .padding(.leading, 4)
        .padding(.top, adaptive.isShortHeight ? 4 : 10)
        .padding(.bottom, 6)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("recapCount")
    }

    private var slot: some View {
        Capsule()
            .fill(scheme == .dark ? accent : Palette.ink)
            .frame(height: 14)
            .background(alignment: .topTrailing) {
                PeekingCat(state: CatState(out: true, watching: recap.hits > 0), width: Self.catWidth, touchable: true)
                    .catEndsBelowEdge(10)
                    .padding(.trailing, 14)
            }
            .overlay(alignment: .topTrailing) {
                CatPaws(out: true, width: Self.catWidth)
                    .offset(y: -Self.catWidth * CatPaws.flatDrop)
                    .padding(.trailing, 14)
            }
    }

    // MARK: The paper

    private func paper(_ text: RecapText) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                if recap.looks.isEmpty {
                    Text(today ? String(localized: "今天还没刷新") : String(localized: "这天没刷新"))
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Palette.mute)
                        .frame(maxWidth: .infinity, minHeight: 90)
                } else {
                    lines(text)
                    total(text)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 20)
            .padding(.bottom, 14)
            .background(Palette.card)
            TornEdge().fill(Palette.card).frame(height: 8)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recapReceipt")
    }

    private func lines(_ text: RecapText) -> some View {
        let projects = Dictionary(uniqueKeysWithValues: model.projects.map { ($0.id, $0) })
        let firstSale = recap.looks.first(where: \.isSale)?.id
        return LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(recap.lines, id: \.self) { line in
                switch line {
                case .dry(let looks): DryLine(looks: looks)
                case .look(let look):
                    LookLine(look: look, text: text, projects: projects, firstSale: look.id == firstSale, open: open == look.id,
                             replay: look.id == recap.looks.last?.id ? replay : nil) {
                        model.feedback.tap()
                        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .snappy(duration: 0.24)) { open = open == look.id ? nil : look.id }
                    }
                }
            }
        }
    }

    private func total(_ text: RecapText) -> some View {
        VStack(spacing: 14) {
            ReceiptDashes()
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("合计")
                Spacer(minLength: 0)
                Text(verbatim: text.total(recap)).multilineTextAlignment(.trailing)
            }
            .font(.system(size: 13, weight: .bold, design: .monospaced))
            .foregroundStyle(Palette.ink)
            .accessibilityElement(children: .combine)
            RecapBarcode(looks: recap.looks, span: .fit, quiet: Palette.mute.opacity(0.9), hit: Palette.ink, sale: Palette.ink)
                .frame(height: 54)
        }
        .padding(.top, 10)
    }
}

/// Refreshes in a row that brought nothing: when, a tick for each, and how many.
private struct DryLine: View {
    var looks: [RefreshLook]

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: time).layoutPriority(1)
            HStack(spacing: 3) {
                ForEach(0..<min(looks.count, 12), id: \.self) { _ in
                    Rectangle().fill(Palette.faint).frame(width: 1.5, height: 10)
                }
            }
            .accessibilityHidden(true)
            Spacer(minLength: 0)
            Text(verbatim: looks.count > 1 ? RecapText.nothing + " × \(looks.count)" : RecapText.nothing)
        }
        .font(.system(size: 12, design: .monospaced))
        .foregroundStyle(Palette.mute)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .frame(minHeight: 30)
        .accessibilityElement(children: .combine)
    }

    private var time: String {
        let first = looks[0], last = looks[looks.count - 1]
        let start = Format.clock(first.at, in: first.zone), end = Format.clock(last.at, in: last.zone)
        return start == end ? start : start + "–" + end
    }
}

/// A refresh that brought something: when, whose, and what; tapped, each product on its own line.
private struct LookLine: View {
    var look: RefreshLook
    var text: RecapText
    var projects: [UUID: Project]
    var firstSale: Bool
    var open: Bool
    var replay: (() -> Void)?
    var toggle: () -> Void
    @Environment(\.accent) private var accent
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: toggle) { summary }
                .buttonStyle(TactilePressStyle(scale: 0.985, dim: 0.7))
                .accessibilityIdentifier("recapLook")
                .accessibilityAddTraits(open ? .isSelected : [])
            if open { details.transition(.opacity) }
        }
    }

    private var summary: some View {
        HStack(spacing: 6) {
            Text(verbatim: Format.clock(look.at, in: look.zone))
                .frame(minWidth: 44, alignment: .leading)
                .layoutPriority(1)
            // As many of the products as fit beside the tag and the amounts.
            ViewThatFits(in: .horizontal) {
                ForEach([3, 2, 1, 0], id: \.self) { whose($0) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let people { Text(verbatim: people).foregroundStyle(look.isHit ? Palette.ink : Palette.mute).layoutPriority(1) }
            if let sale { saleText(sale).layoutPriority(1) }
        }
        .font(.system(size: 13, weight: .bold, design: .monospaced))
        .foregroundStyle(Palette.ink)
        .lineLimit(1)
        .minimumScaleFactor(0.65)
        .frame(minHeight: 34)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func whose(_ count: Int) -> some View {
        HStack(spacing: 6) {
            ForEach(shown.prefix(count)) { ProjectBadge(project: $0, size: 18) }
            if let tag {
                Text(verbatim: tag)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Palette.card)
                    .fixedSize()
                    .padding(.horizontal, 6)
                    .frame(height: 18)
                    .background(Palette.ink, in: Capsule())
            }
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("第 \(look.id) 次刷新").font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.ink)
                if look.place == .widget {
                    Label("小组件", systemImage: "square.grid.2x2").font(.system(size: 12, weight: .medium)).foregroundStyle(Palette.mute)
                }
                Spacer(minLength: 0)
                if let replay {
                    Button(action: replay) { Label("重播", systemImage: "arrow.counterclockwise") }
                        .buttonStyle(SmallButtonStyle())
                        .accessibilityHint("重播上次刷新的变化")
                        .accessibilityIdentifier("recapReplay")
                }
            }
            ForEach(look.finds, id: \.project) { find in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: projects[find.project]?.name ?? "–").foregroundStyle(Palette.ink2).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(verbatim: text.find(find)).fontWeight(.semibold).foregroundStyle(Palette.ink).multilineTextAlignment(.trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .font(.system(size: 13))
        .padding(12)
        .background(Palette.pill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.vertical, 4)
    }

    private var shown: [Project] { look.finds.compactMap { projects[$0.project] } }

    private var tag: String? {
        if firstSale { return String(localized: "第一单") }
        return look.stars.max().map(RecapText.review)
    }

    /// "+3 人", or what rose in a product that counts no users.
    private var people: String? {
        let users = look.users
        if users != 0 { return RecapText.people(users) }
        guard !look.isSale, look.stars.isEmpty else { return nil }
        return look.finds.lazy.flatMap(RecapText.others).first?.text
    }

    private var sale: String? { text.money(look.money) ?? (look.isSale ? RecapText.sale : nil) }

    private func saleText(_ sale: String) -> some View {
        // A sale beside a larger refund is no good news.
        let good = look.isSale && look.money.values.reduce(0, +) >= 0
        return Text(verbatim: sale)
            .foregroundStyle(!good ? Palette.mute : scheme == .dark ? accent : Palette.ink)
            .padding(.horizontal, 3)
            .background(alignment: .bottom) {
                if good, scheme == .light { Rectangle().fill(accent).frame(height: 10) }
            }
    }
}

struct ReceiptDashes: View {
    var body: some View {
        Line().stroke(Palette.faint, style: StrokeStyle(lineWidth: 1.5, dash: [4, 4])).frame(height: 1.5)
    }

    private nonisolated struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            Path { $0.move(to: CGPoint(x: 0, y: rect.midY)); $0.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) }
        }
    }
}

/// Where the receipt was torn off.
nonisolated struct TornEdge: Shape {
    func path(in rect: CGRect) -> Path {
        let teeth = max(1, (rect.width / 9).rounded())
        let width = rect.width / teeth
        return Path { path in
            path.move(to: CGPoint(x: 0, y: -1))
            path.addLine(to: CGPoint(x: rect.maxX, y: -1))
            for tooth in stride(from: teeth, to: 0, by: -1) {
                path.addLine(to: CGPoint(x: (tooth - 0.5) * width, y: rect.maxY))
                path.addLine(to: CGPoint(x: (tooth - 1) * width, y: 0))
            }
            path.closeSubpath()
        }
    }
}
