import SnuffleKit
import XCTest
@testable import Snuffle

/// What a share card (战报卡) shows and the picture it saves.
@MainActor
final class ShareCardTests: XCTestCase {
    private let project = Project(name: "App", tint: .ink)

    func testPreviewSizesStayValidWhileASheetAppears() {
        for scrolling in [true, false] {
            XCTAssertEqual(ShareSheet.previewScale(.zero, scrolling: scrolling), 0)
            XCTAssertEqual(ShareSheet.previewScale(CGSize(width: 44, height: 360), scrolling: scrolling), 0)
        }
        let size = ShareCardView.size
        let short = CGSize(width: size.width + 48, height: size.height / 2)
        XCTAssertEqual(ShareSheet.previewScale(short, scrolling: true), 1)
        XCTAssertEqual(ShareSheet.previewScale(short, scrolling: false), 0.5)
    }

    private func snapshot(_ values: [Metric: Double], previous: [Metric: Double] = [:]) -> ProjectSnapshot {
        ProjectSnapshot(projectId: project.id, fetchedAt: .now, dayStart: .now, values: values, previous: previous)
    }

    func testTheDayMirrorsTheCardAndLeavesOutWhatIsNotNews() {
        let layout = CardLayout(big: [.newUsers], rows: [[.reviewsToAnswer, .revenue, .online], [.orders, .totalUsers, .activeToday]])
        let numbers = snapshot([.newUsers: 48, .revenue: 120, .orders: 3, .totalUsers: 1053, .online: 4, .reviewsToAnswer: 2],
                               previous: [.newUsers: 40, .totalUsers: 1005])
        let board = ShareFigures.board(project, layout: layout, snapshot: numbers, period: .today, masked: false)
        XCTAssertEqual(board.hero?.title, Metric.newUsers.title(in: project))
        XCTAssertEqual(board.hero?.value, Metric.newUsers.text(48, currency: project.revenueCurrency))
        XCTAssertEqual(board.hero?.change?.tone, .up)
        // Reviews waiting and people online are no news; numbers past three are left out.
        XCTAssertEqual(board.cells.map(\.title), [Metric.revenue, .orders, .totalUsers].map { $0.title(in: project) })
        XCTAssertEqual(board.mood, .up)
    }

    func testMaskedShowsOnlyHowMuchEachGrew() {
        let layout = CardLayout(big: [.newUsers], rows: [[.revenue, .activeToday]])
        let numbers = snapshot([.newUsers: 48, .revenue: 120, .activeToday: 90], previous: [.newUsers: 40, .activeToday: 100])
        let board = ShareFigures.board(project, layout: layout, snapshot: numbers, period: .today, masked: true)
        XCTAssertEqual(board.hero?.value, "+" + Format.percent(0.2))
        XCTAssertNil(board.hero?.change)
        // Revenue has nothing to compare with, so it is not on the card at all.
        XCTAssertEqual(board.cells.map(\.value), ["−" + Format.percent(0.1)])
        XCTAssertFalse(board.cells.contains { $0.value.contains("120") })
    }

    func testTheWeekHasItsOwnNumbers() {
        let numbers = snapshot([.newUsers: 5, .newWeek: 287, .revenueWeek: 900], previous: [.newWeek: 250])
        let board = ShareFigures.board(project, layout: CardLayout(big: [.newUsers]), snapshot: numbers, period: .week, masked: false)
        XCTAssertEqual(board.hero?.title, Metric.newWeek.title(in: project))
        XCTAssertEqual(board.cells.count, 1)
        XCTAssertTrue(ShareFigures.hasWeek([project], snapshots: [project.id: numbers]))
        XCTAssertFalse(ShareFigures.hasWeek([project], snapshots: [project.id: snapshot([.newUsers: 5])]))
    }

    func testMoodFollowsTheHeadline() {
        XCTAssertEqual(ShareFigures.mood(of: .newUsers, in: snapshot([.newUsers: 10], previous: [.newUsers: 10])), .flat)
        XCTAssertEqual(ShareFigures.mood(of: .newUsers, in: snapshot([.newUsers: 8], previous: [.newUsers: 10])), .down)
        XCTAssertEqual(ShareFigures.mood(of: .revenue, in: snapshot([.revenue: 3])), .up, "nothing to compare with, above zero")
        XCTAssertEqual(ShareFigures.mood(of: .revenue, in: snapshot([.revenue: 0])), .flat)
        let board = ShareFigures.board(project, layout: CardLayout(big: [.newUsers]), snapshot: nil, period: .today, masked: false)
        XCTAssertTrue(board.isEmpty)
    }

    func testStylesForOneProjectOrSeveral() {
        XCTAssertEqual(ShareFigures.styles(several: false), [.big, .receipt])
        XCTAssertEqual(ShareFigures.styles(several: true), [.products, .receipt])
        XCTAssertNil(ShareStyle(rawValue: "refreshes"))
    }

    func testGiftsBecomeTheirMoments() {
        let id = project.id
        XCTAssertEqual(ShareMoment(CatGift.today(projects: [project], snapshots: [id: snapshot([.totalUsers: 1003], previous: [.totalUsers: 990])], reviews: [:])[0]),
                       .milestone(project: id, mark: 1000))
        let sale = CatGift.today(projects: [project], snapshots: [id: snapshot([.orders: 1, .revenue: 9.99])], reviews: [:])[0]
        XCTAssertEqual(ShareMoment(sale), .sales(project: id))
        XCTAssertEqual(ShareMoment(sale).name, "sales")
        XCTAssertTrue(ShareMoment.order(Order(id: "o", projectId: id, date: .now, amount: 5, product: nil, country: nil)).hasMoney)
        XCTAssertFalse(ShareMoment.answer(AskTurn(question: "Q")).hasMoney)
    }

    func testTheCardSavesAt1080By1350() throws {
        let board = ShareFigures.board(project, layout: CardLayout(big: [.newUsers], rows: [[.revenue]]),
                                       snapshot: snapshot([.newUsers: 48, .revenue: 120], previous: [.newUsers: 40]), period: .today, masked: false)
        for background in ShareBackground.allCases {
            for style in [ShareStyle.big, .receipt, .products] {
                let content = ShareContent(body: .numbers([board], style: style, period: .today), refreshes: 3, date: .now, wear: CatWear(hat: true))
                let image = try XCTUnwrap(ShareCardView.image(content, background: background, accent: .yellow))
                XCTAssertEqual(image.size.width * image.scale, 1080)
                XCTAssertEqual(image.size.height * image.scale, 1350)
            }
        }
    }

    func testReviewPosterUsesProjectHeaderAndKeepsStarsAndText() throws {
        let content = ShareContent(body: .review(Project(name: "Lumen Notes", tint: .ink), rating: 5,
                                                 title: "Excellent", body: "My favourite notebook.", place: nil),
                                   refreshes: 3, date: .now)
        let image = try XCTUnwrap(ShareCardView.image(content, background: .accent, accent: .yellow))
        XCTAssertEqual(image.size.width * image.scale, 1080)
        XCTAssertEqual(image.size.height * image.scale, 1350)
        let poster = XCTAttachment(image: image)
        poster.name = "review-poster"
        poster.lifetime = .keepAlways
        add(poster)
    }

    /// The day's receipt and the week's barcodes, on every paper, with and without amounts.
    func testRefreshPostersSaveAt1080By1350() throws {
        let model = AppModel(credentials: MemoryCredentialStore(), pro: ProStore())
        let history = RefreshHistory(DemoRefreshes.records(now: .now, today: true, calendar: .recap), calendar: .recap)
        let week = history.week(Calendar.recap.date(byAdding: .day, value: -7, to: .now)!)
        let day = week.days[3]
        for masked in [false, true] {
            let text = RecapText(model)
            let receipt = ShareContent.Body.receipt(day, title: text.title(day, today: false), lines: text.lines(day, masked: masked), total: text.total(day, masked: masked))
            for body in [receipt, .barcodes(week)] {
                for background in ShareBackground.allCases {
                    let image = try XCTUnwrap(ShareCardView.image(ShareContent(body: body, refreshes: 0, date: day.date), background: background, accent: AppSettings.Accent.lemon.color))
                    XCTAssertEqual(image.size.width * image.scale, 1080)
                    XCTAssertEqual(image.size.height * image.scale, 1350)
                    let poster = XCTAttachment(image: image)
                    poster.name = "recap-\(body == receipt ? "day" : "week")-\(background.rawValue)\(masked ? "-masked" : "")"
                    poster.lifetime = .keepAlways
                    add(poster)
                }
            }
        }
        XCTAssertFalse(RecapText(model).total(day, masked: true).contains("$"))
    }

    private func answer(paragraphs: Int) -> ShareContent {
        var turn = AskTurn(question: "Q")
        turn.status = .done
        turn.answer = AskAnswer(answer: (1...paragraphs).map { "- \($0): " + String(repeating: "word ", count: 40) }.joined(separator: "\n"))
        return ShareContent(body: .answer(turn), refreshes: 0, date: .now)
    }

    /// An answer is shared whole: a short one on the usual card, a long one on a taller one, the longest at a lower
    /// scale rather than cut.
    func testAnAnswerIsSharedWhole() throws {
        let short = try XCTUnwrap(ShareCardView.image(answer(paragraphs: 1), background: .accent, accent: .yellow))
        XCTAssertEqual(short.size.width * short.scale, 1080)
        XCTAssertEqual(short.size.height * short.scale, 1350)

        let long = try XCTUnwrap(ShareCardView.image(answer(paragraphs: 12), background: .paper, accent: .yellow))
        XCTAssertEqual(long.size.width * long.scale, 1080)
        XCTAssertGreaterThan(long.size.height * long.scale, 2 * 1350)

        let longest = try XCTUnwrap(ShareCardView.image(answer(paragraphs: 120), background: .ink, accent: .yellow))
        XCTAssertLessThanOrEqual(longest.size.height * longest.scale, ShareCardView.tallest * 1.01, "text lays out a little taller drawn smaller")
        XCTAssertLessThan(longest.scale, ShareCardView.scale)
        XCTAssertGreaterThan(longest.size.height, long.size.height * 5, "laid out whole, only drawn smaller")
    }
}
