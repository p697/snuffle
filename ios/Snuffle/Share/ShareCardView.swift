import CoreImage.CIFilterBuiltins
import SnuffleKit
import SwiftUI

/// A share card (战报卡), 4:5: a white panel on the chosen paper with the cat peeking over its corner, the news on the
/// panel, and snuffle.ai with its QR code at the foot, since a picture in a feed carries no link. An answer is shared
/// whole: its card is at least 4:5 and as tall as the answer. Drawn the same in the panel and in the picture saved
/// (`ShareCardView.image`).
struct ShareCardView: View {
    var content: ShareContent
    var background: ShareBackground

    static let size = CGSize(width: 360, height: 450)
    /// 1080 × 1350 px.
    static let scale: CGFloat = 3
    /// The tallest picture saved, in pixels: a longer answer is drawn at a lower scale, whole rather than cut, and
    /// its picture stays within what the phone holds in memory and what feeds take.
    static let tallest: CGFloat = 16_000
    private static let headerHeight: CGFloat = 92, footerHeight: CGFloat = 84
    private static var panelHeight: CGFloat { size.height - headerHeight - footerHeight }

    @Environment(\.accent) private var accent
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch content.body {
            case .receipt(let recap, let title, let lines, let total):
                ReceiptPoster(recap: recap, title: title, date: Format.dayAndWeekday(recap.date), lines: lines, total: total,
                              onPaper: onPaper, headerHeight: Self.headerHeight) { catWidth, line in perch(line, catWidth: catWidth, depth: 8) }
                    .frame(height: Self.headerHeight + Self.panelHeight, alignment: .top)
            case .barcodes(let recap):
                BarcodePoster(recap: recap, dark: background == .ink, onPaper: onPaper, headerHeight: Self.headerHeight) { catWidth, line in perch(line, catWidth: catWidth, depth: 0.75) }
                    .frame(height: Self.headerHeight + Self.panelHeight, alignment: .top)
            default:
                header
                    .padding(.horizontal, 24)
                    .padding(.top, 22)
                    .frame(height: Self.headerHeight, alignment: .topLeading)
                panel
            }
            footer
                .padding(.horizontal, 22)
                .frame(height: Self.footerHeight)
        }
        .frame(width: Self.size.width, height: content.grows ? nil : Self.size.height)
        .background(paper)
        .environment(\.dynamicTypeSize, .large)
    }

    private var paper: Color {
        switch background {
        case .accent: accent
        case .ink, .paper: Palette.paper
        }
    }

    /// Type on the paper.
    private var onPaper: Color { background == .accent ? Palette.onAccent : Palette.ink }

    // MARK: Header and foot

    /// The large-number page draws the first board even if the user has selected all projects.
    private var featuredProject: Project? {
        switch content.body {
        case .numbers(let boards, .big, _): boards.first?.project
        case .numbers, .answer, .receipt, .barcodes: nil
        default: content.projects.first
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            if let project = featuredProject {
                ProjectBadge(project: project, size: 46)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: featuredProject?.name ?? title)
                    .font(Typeface.title(25))
                    .lineLimit(1)
                    .minimumScaleFactor(0.62)
                Text(verbatim: subtitle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(onPaper.opacity(0.72))
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
        }
        .foregroundStyle(onPaper)
        .padding(.trailing, 85)
    }

    private var subtitle: String {
        let date = Format.date(content.date)
        if featuredProject != nil { return title + " · " + date }
        return date + " · " + Format.clock(content.date)
    }

    private var title: String {
        switch content.body {
        case .numbers(_, _, .today): String(localized: "今日战报")
        case .numbers(_, _, .week): String(localized: "近 7 天战报")
        case .milestone, .award: String(localized: "新里程碑")
        case .sales, .order: String(localized: "开单了")
        case .review: String(localized: "收到好评")
        case .answer: String(localized: "问 Snuffle")
        // Drawn by their own posters.
        case .receipt, .barcodes: ""
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "snuffle.ai")
                    .font(.system(size: 15, weight: .heavy))
                    .foregroundStyle(onPaper)
                Text(String(localized: "一刷就知道今天怎么样"))
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(onPaper.opacity(0.62))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            Spacer(minLength: 8)
            ShareQRCode()
                .frame(width: 50, height: 50)
                .padding(5)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
    }

    // MARK: The panel

    private var panel: some View {
        panelContent
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, maxHeight: content.grows ? nil : .infinity, alignment: .topLeading)
            .frame(minHeight: content.grows ? Self.panelHeight : nil, alignment: .top)
            .frame(height: content.grows ? nil : Self.panelHeight)
            .background(Palette.card, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
            .padding(.horizontal, 14)
        // The cat behind the panel's top trailing corner, only its face above the edge, paws over it.
        .background(alignment: .topTrailing) {
            CatStill(pose: pose, wear: content.wear, look: content.look, width: 76)
                .padding(.trailing, 27)
        }
        .overlay(alignment: .topTrailing) {
            CatPaws(out: true, width: 76, coat: content.look.coat)
                .offset(y: -76 * CatPaws.flatDrop)
                .padding(.trailing, 27)
        }
    }

    /// `line` with the cat looking over it.
    private func perch(_ line: AnyView, catWidth: CGFloat, depth: CGFloat) -> AnyView {
        AnyView(line
            .background(alignment: .topTrailing) { CatStill(pose: pose, wear: content.wear, look: content.look, width: catWidth).catEndsBelowEdge(depth).padding(.trailing, 18) }
            .overlay(alignment: .topTrailing) {
                CatPaws(out: true, width: catWidth, coat: content.look.coat).offset(y: -catWidth * CatPaws.flatDrop).padding(.trailing, 18)
            })
    }

    private var pose: CatPose {
        var pose = CatPose()
        switch content.mood {
        case .up:
            pose.happy = true
            pose.leftEar = -6
            pose.rightEar = -6
        case .flat:
            // Asleep: nothing new.
            pose.lid = 1
            pose.tilt = -6
            pose.asleep = true
        case .down:
            pose.leftEar = 30
            pose.rightEar = 30
            pose.look = CGPoint(x: 0, y: 0.6)
        }
        return pose
    }

    @ViewBuilder
    private var panelContent: some View {
        switch content.body {
        case .numbers(let boards, let style, _):
            switch style {
            case .big:
                if let board = boards.first { BigBoard(board: board) }
            case .receipt:
                Receipt(boards: boards, refreshes: content.refreshes)
            case .products:
                ProductRows(boards: boards)
            }
        case .milestone(_, let mark):
            Headline(label: String(localized: "总用户刚过"), value: Format.number(mark), highlight: true)
        case .award(_, let label, let value, let words):
            Headline(label: label, value: value, highlight: true, words: words)
        case .sales(_, let count, let revenue):
            let caption = count == 1 ? String(localized: "今天第一单") : String(localized: "今天 \(count) 单", comment: "Today's number of sales, above the money they brought in.")
            if let revenue {
                Headline(label: caption, value: revenue, highlight: true)
            } else {
                Headline(label: nil, value: caption, highlight: true, words: true)
            }
        case .order(_, let title, let tag, let amount):
            VStack(alignment: .leading, spacing: 0) {
                Headline(label: [title, tag].compactMap(\.self).joined(separator: " · "),
                         value: amount ?? String(localized: "新订单"), highlight: true, words: amount == nil)
            }
        case .review(_, let rating, let title, let body, let place):
            ReviewQuote(rating: rating, title: title, text: body, place: place)
        case .answer(let turn, let selections):
            AnswerQuote(turn: turn, selections: selections)
        case .receipt, .barcodes: EmptyView()
        }
    }

    /// The card as a picture: 1080 px wide and 1350 tall, or as tall as an answer (at a lower scale past
    /// `tallest`), light or (on ink) dark whatever the phone's mode, at a fixed text size, laid out in `direction` as
    /// the panel showed it. The projects' icons must be loaded first (`ProjectIcons.load`), since rendering does not
    /// wait for them; `model` finds the projects an answer's charts are from.
    @MainActor
    static func image(_ content: ShareContent, background: ShareBackground, accent: Color, model: AppModel? = nil,
                      direction: LayoutDirection = .leftToRight) -> UIImage? {
        let card = ShareCardView(content: content, background: background)
            .environment(\.accent, accent)
            .environment(\.layoutDirection, direction)
            .environment(\.colorScheme, background == .ink ? .dark : .light)
            .environment(\.stillFigures, true)
            .environment(model)
        let renderer = ImageRenderer(content: card)
        var height = size.height
        if content.grows { renderer.render { measured, _ in height = measured.height } }
        renderer.scale = min(scale, tallest / max(height, 1))
        renderer.isOpaque = true
        return renderer.uiImage
    }
}

/// The cat's head as it peeks over an edge, still: the card's cat, which neither moves nor takes touches.
private struct CatStill: View {
    var pose: CatPose
    var wear: CatWear
    var look: CatLook
    var width: CGFloat
    @Environment(\.accent) private var accent
    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
        let unit = width / CatGeometry.size.width
        let resolvedAccent = model?.settings.accent ?? .lemon
        let colors = CatColors.resolved(cat: Palette.cat, accent: resolvedAccent, accentColor: accent, pupil: Palette.onAccent, look: look)
        CatFace(pose: pose, unit: unit, colors: colors, wear: wear, look: look)
            .frame(width: width, height: CatGeometry.size.height * unit)
            .offset(y: -unit * CatGeometry.Rim.out)
            .accessibilityHidden(true)
    }
}

/// snuffle.ai as a QR code, black on white.
struct ShareQRCode: View {
    static let link = "https://snuffle.ai"

    private static let image: UIImage? = {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(link.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage, let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cg)
    }()

    var body: some View {
        if let image = Self.image {
            Image(uiImage: image)
                .interpolation(.none)
                .resizable()
                .scaledToFit()
                .accessibilityLabel(Text(verbatim: "snuffle.ai"))
        }
    }
}

// MARK: Pieces

private struct ChangePill: View {
    var change: Metric.ReferenceText

    var body: some View {
        Text(verbatim: change.text)
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(ink)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(fill, in: Capsule())
    }

    private var ink: Color {
        switch change.tone {
        case .up: Palette.up
        case .down: Palette.bad
        case .plain: Palette.ink2
        case .muted: Palette.mute
        }
    }

    private var fill: Color {
        switch change.tone {
        case .up: Palette.upSoft
        case .down: Palette.badSoft
        case .plain, .muted: Palette.pill
        }
    }
}

/// A big number, with the accent's highlighter under it when it is good news. On ink the number is drawn in the
/// accent instead, since light type on the highlighter would not read.
private struct BigNumber: View {
    var value: String
    var highlight: Bool
    var size: CGFloat = 92
    /// Words rather than a number: set in the title face.
    var words = false
    @Environment(\.accent) private var accent
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Text(verbatim: value)
            .font(words ? Typeface.title(size * 0.46) : Typeface.number(size))
            .foregroundStyle(highlight && scheme == .dark ? accent : Palette.ink)
            .lineLimit(words ? 2 : 1)
            .minimumScaleFactor(0.4)
            .background(alignment: .bottom) {
                if highlight, scheme == .light {
                    Rectangle().fill(accent).frame(height: words ? size * 0.2 : size * 0.3).offset(y: -size * 0.08).padding(.horizontal, -4)
                }
            }
    }
}

/// One big piece of news: a project, what it is, and the number.
private struct Headline: View {
    var label: String?
    var value: String
    var highlight: Bool
    var words = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 8)
            if let label {
                Text(label)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Palette.ink2)
                    .lineLimit(2)
            }
            BigNumber(value: value, highlight: highlight, size: 104, words: words)
            Spacer(minLength: 8)
        }
    }
}

/// Style A: the headline number big, with its comparison, and up to three numbers in a row under it.
private struct BigBoard: View {
    var board: ShareBoard

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 6)
            if let hero = board.hero {
                HStack(spacing: 8) {
                    Text(verbatim: hero.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.ink2)
                        .lineLimit(1)
                    if let change = hero.change { ChangePill(change: change) }
                }
                BigNumber(value: hero.value, highlight: board.mood == .up)
            } else {
                Text(String(localized: "今天很安静"))
                    .font(Typeface.title(30))
                    .foregroundStyle(Palette.ink)
            }
            Spacer(minLength: 6)
            if !board.cells.isEmpty {
                Rectangle().fill(Palette.line).frame(height: 1).padding(.bottom, 12)
                HStack(alignment: .top, spacing: 10) {
                    ForEach(board.cells.indices, id: \.self) { index in
                        let cell = board.cells[index]
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: cell.title)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Palette.mute)
                                .lineLimit(1)
                            Text(verbatim: cell.value)
                                .font(Typeface.number(28))
                                .foregroundStyle(Palette.ink)
                                .lineLimit(1)
                                .minimumScaleFactor(0.5)
                            if let change = cell.change {
                                Text(verbatim: change.text)
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(change.tone == .up ? Palette.up : change.tone == .down ? Palette.bad : Palette.mute)
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }
}

/// Style B: every number on a till receipt.
private struct Receipt: View {
    var boards: [ShareBoard]
    var refreshes: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(boards.prefix(3), id: \.project.id) { board in
                HStack(spacing: 6) {
                    ProjectBadge(project: board.project, size: 18)
                    Text(verbatim: board.project.name)
                        .font(.system(size: 14, weight: .heavy, design: .monospaced))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                }
                ForEach(Array(([board.hero].compactMap(\.self) + board.cells).prefix(boards.count > 1 ? 2 : 4).enumerated()), id: \.offset) { _, number in
                    line(number)
                }
                dashes
            }
            Spacer(minLength: 0)
            HStack {
                if refreshes > 0 { Text(String(localized: "今天第 \(refreshes) 次刷新")) }
                Spacer()
                Text(verbatim: "THANK YOU")
            }
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundStyle(Palette.mute)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
        }
    }

    private func line(_ number: ShareNumber) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(verbatim: number.title).foregroundStyle(Palette.ink2).lineLimit(1)
            Spacer(minLength: 6)
            if let change = number.change {
                Text(verbatim: change.text)
                    .foregroundStyle(change.tone == .up ? Palette.up : change.tone == .down ? Palette.bad : Palette.mute)
                    .lineLimit(1)
            }
            Text(verbatim: number.value).fontWeight(.heavy).foregroundStyle(Palette.ink).lineLimit(1)
        }
        .font(.system(size: 13, design: .monospaced))
    }

    private var dashes: some View {
        Line()
            .stroke(Palette.faint, style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
            .frame(height: 1.5)
            .padding(.vertical, 2)
    }

    private nonisolated struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            Path { $0.move(to: CGPoint(x: 0, y: rect.midY)); $0.addLine(to: CGPoint(x: rect.maxX, y: rect.midY)) }
        }
    }
}

/// Style C: a row for each project, its headline number on the right.
private struct ProductRows: View {
    var boards: [ShareBoard]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(boards.prefix(4).enumerated()), id: \.element.project.id) { index, board in
                if index > 0 { Rectangle().fill(Palette.line).frame(height: 1) }
                HStack(spacing: 10) {
                    ProjectBadge(project: board.project, size: 35)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: board.project.name)
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                        if let hero = board.hero {
                            Text(verbatim: hero.title)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Palette.mute)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 6)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(verbatim: board.hero?.value ?? "–")
                            .font(Typeface.number(34))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                        if let change = board.hero?.change { ChangePill(change: change) }
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
    }
}

/// A review's stars and words; never the author's name.
private struct ReviewQuote: View {
    var rating: Int
    var title: String?
    var text: String
    var place: String?

    var body: some View {
        let brief = text.prefix(61).count <= 60 && (title ?? "").prefix(29).count <= 28
        VStack(alignment: .leading, spacing: 10) {
            if brief { Spacer(minLength: 0) }
            HStack(spacing: 2) {
                ForEach(0..<5, id: \.self) { index in
                    Image(systemName: index < rating ? "star.fill" : "star")
                        .font(.system(size: brief ? 24 : 18, weight: .bold))
                        .foregroundStyle(index < rating ? Palette.ink : Palette.faint)
                }
            }
            .accessibilityElement()
            .accessibilityLabel(Text(String(localized: "\(rating) 星")))
            if let title, !title.isEmpty {
                Text(verbatim: title)
                    .font(.system(size: brief ? 26 : 20, weight: .heavy))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(2)
            }
            Text(verbatim: text)
                .font(.system(size: brief ? 20 : 15))
                .foregroundStyle(Palette.ink2)
                .lineSpacing(2)
                .lineLimit(title?.isEmpty == false ? 6 : 8)
            Spacer(minLength: 0)
            if let place {
                Text(verbatim: place)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.mute)
            }
        }
    }
}

/// A question to 问问 and its whole answer as the conversation shows it: the conclusion first, items, cited numbers
/// highlighted with their tiles after the paragraph citing them, and each chart after the paragraph that speaks of it,
/// then those the text did not place. Pictures and reviews stay in the app: a review is shared on its own card, and a
/// picture came from someone else's page.
private struct AnswerQuote: View {
    var turn: AskTurn
    var selections: [String: AskChartSelection]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Empty when only photos were sent.
            if !turn.question.isEmpty {
                Text(verbatim: turn.question)
                    .font(.system(size: 17, weight: .heavy))
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Palette.pill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            if let answer = turn.answer {
                let citations = AskCitations(answer)
                AskProse(text: answer.answer, cards: answer.cards.count, tiles: citations.needsTiles,
                         figures: AskText.figures(in: answer.answer) { answer.figure($0) }, inline: citations.inline) { inserted in
                    switch inserted {
                    case .figures(let shown): charts(shown)
                    case .cards(let numbers): row(answer, numbers: numbers, comparisons: citations.comparisons)
                    }
                }
                let mentioned = Set(AskText.cited(answer.answer))
                let loose = answer.cards.indices.map { $0 + 1 }.filter { !mentioned.contains($0) }
                if !loose.isEmpty { row(answer, numbers: loose, comparisons: [], compact: !answer.charts.isEmpty) }
                charts(answer.unplaced)
                let names = remainingSources(answer)
                if !names.isEmpty {
                    Text(verbatim: ([String(localized: "数据来源")] + names).joined(separator: " · "))
                        .font(.footnote).foregroundStyle(Palette.ink2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func row(_ answer: AskAnswer, numbers: [Int], comparisons: Set<Int>, compact: Bool = false) -> some View {
        AskCardRow(numbers: numbers, comparisons: comparisons, compact: compact, card: { answer.cards[safe: $0 - 1] },
                   days: { turn.step(for: $0)?.visual?.days(behind: $0) })
    }

    private func remainingSources(_ answer: AskAnswer) -> [String] {
        var seen = Set(answer.charts.compactMap { turn.step($0)?.source?.displayName })
        return answer.cards.map(\.sourceTitle).filter { seen.insert($0).inserted }
    }

    @ViewBuilder
    private func charts(_ figures: [AskFigure]) -> some View {
        let steps = figures.compactMap { figure -> AskStep? in
            guard case .chart(let id) = figure else { return nil }
            return turn.step(id)
        }
        if !steps.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                ForEach(steps, id: \.id) { step in
                    if let visual = step.visual {
                        // White on the white panel: its edge drawn instead.
                        if let view = turn.exploration(for: step.id) {
                            AskExplorationView(exploration: view, step: step, companion: turn.step(view.companionCallId),
                                               detailSource: turn.step(view.detail?.callId), snapshot: selections[step.id])
                        } else if visual.kind == .insight {
                            AskInsightView(visual: visual, title: step.title, projectId: step.projectId)
                                .overlay { edge(InsightCard.corner) }
                        } else {
                            AskChartView(visual: visual, title: step.title, source: step.source, snapshot: selections[step.id])
                                .overlay { edge(Corner.card) }
                        }
                    }
                }
            }
        }
    }

    private func edge(_ radius: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Palette.line)
    }
}

/// A day's refreshes: the receipt coming out of the slot, with the day's moments on it.
private struct ReceiptPoster: View {
    var recap: DayRecap
    var title: String
    var date: String
    var lines: [ShareContent.ReceiptLine]
    var total: String
    var onPaper: Color
    var headerHeight: CGFloat
    /// Puts the cat on a line, given its width.
    var perch: (CGFloat, AnyView) -> AnyView
    @Environment(\.accent) private var accent
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: title).font(Typeface.title(26)).minimumScaleFactor(0.55)
                Text(verbatim: date).font(.system(size: 12, weight: .semibold)).foregroundStyle(onPaper.opacity(0.72))
            }
            .lineLimit(1)
            .foregroundStyle(onPaper)
            .padding(.trailing, 100)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.top, 24)
            .frame(height: headerHeight - 6)
            perch(88, AnyView(Capsule().fill(scheme == .dark ? accent : Palette.ink).frame(height: 11)))
                .zIndex(1)
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(lines.indices, id: \.self) { line(lines[$0]) }
                    Spacer(minLength: 0)
                    ReceiptDashes().padding(.top, 5)
                    HStack {
                        Text("合计")
                        Spacer(minLength: 10)
                        Text(verbatim: total)
                    }
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .padding(.vertical, 9)
                    RecapBarcode(looks: recap.looks, span: .fit, quiet: Palette.mute.opacity(0.9), hit: Palette.ink, sale: Palette.ink)
                        .frame(height: 38)
                }
                .foregroundStyle(Palette.ink)
                .padding(.horizontal, 17)
                .padding(.top, 14)
                .padding(.bottom, 10)
                .frame(maxHeight: .infinity)
                .background(Palette.card)
                TornEdge().fill(Palette.card).frame(height: 6)
            }
            .padding(.horizontal, 10)
            .padding(.top, -5)
        }
        .padding(.horizontal, 24)
    }

    private func line(_ line: ShareContent.ReceiptLine) -> some View {
        HStack(spacing: 10) {
            // As wide as the widest, so the words line up.
            ZStack(alignment: .trailing) {
                ForEach(lines.indices, id: \.self) { Text(verbatim: lines[$0].time).hidden().accessibilityHidden(true) }
                Text(verbatim: line.time).foregroundStyle(Palette.mute)
            }
            .fontWeight(.medium)
            Text(verbatim: line.label).fontWeight(.medium).lineLimit(1)
            Spacer(minLength: 4)
            Text(verbatim: line.value)
                .fontWeight(.bold)
                .foregroundStyle(line.best && scheme == .dark ? accent : Palette.ink)
                .padding(.horizontal, line.best ? 3 : 0)
                .background(alignment: .bottom) { if line.best, scheme == .light { Rectangle().fill(accent).frame(height: 9) } }
                .layoutPriority(1)
        }
        .font(.system(size: 12, design: .monospaced))
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .frame(minHeight: 27, maxHeight: 36)
    }
}

/// A week's refreshes: how many, and a barcode a day.
private struct BarcodePoster: View {
    var recap: WeekRecap
    var dark: Bool
    var onPaper: Color
    var headerHeight: CGFloat
    var perch: (CGFloat, AnyView) -> AnyView
    @Environment(\.accent) private var accent

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .lastTextBaseline, spacing: 8) {
                Text(verbatim: String(recap.count))
                    .font(Typeface.number(78))
                    .foregroundStyle(dark ? accent : onPaper)
                    .fixedSize()
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: RecapText.refreshes(recap.count)).font(.system(size: 16, weight: .heavy))
                    Text(verbatim: Format.days(from: recap.date, to: recap.days[6].date)).font(.system(size: 12, weight: .semibold)).opacity(0.72)
                }
                .foregroundStyle(onPaper)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                Spacer(minLength: 88)
            }
            .frame(height: headerHeight, alignment: .bottom)
            perch(76, AnyView(Rectangle().fill(onPaper.opacity(0.24)).frame(height: 1.5)))
            RecapWeekChart(week: recap, colors: RecapBarColors(accent: accent, dark: dark), rowHeight: 23, spacing: 5, scale: 0.78)
                .padding(.top, 14)
        }
        .padding(.horizontal, 24)
    }
}
