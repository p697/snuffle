import CryptoKit
import Network
import StoreKitTest
import Vision
import XCTest

/// End-to-end checks in demo mode, where every number is made up and every scenario is reproducible.
@MainActor
final class SnuffleUITests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
    }

    private func launch(_ arguments: [String] = []) -> XCUIApplication {
        let app = makeApp(["-resetState", "-demo"] + arguments)
        app.launch()
        return app
    }

    private func launchLive(_ arguments: [String]) -> XCUIApplication {
        let app = makeApp(["-resetState", "-sampleWorkspace"] + arguments)
        app.launch()
        return app
    }

    /// The flows below look for Chinese labels, the source language, whatever the simulator's language is.
    private func makeApp(_ arguments: [String], language: String = "zh-Hans") -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments + ["-noAnalytics", "-AppleLanguages", "(\(language))", "-AppleLocale", language.replacingOccurrences(of: "-", with: "_")]
        return app
    }

    /// Taps an item of a menu that is still opening.
    private func tapMenuItem(_ app: XCUIApplication, _ label: String) {
        let item = app.buttons[label]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "\(label) in the menu")
        item.tap()
    }

    private func homeMenu(_ app: XCUIApplication, _ item: String) {
        app.buttons["homeMore"].tap()
        tapMenuItem(app, item)
    }

    /// An attachment focuses the home composer. Tap its background to reveal the tab bar again.
    private func leaveAsk(_ app: XCUIApplication, to tab: String) {
        if app.keyboards.firstMatch.exists {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "a tap outside the home composer puts the keys away")
        }
        let button = app.buttons[tab]
        XCTAssertTrue(button.waitForExistence(timeout: 5), "the tab bar is back")
        button.tap()
    }

    private func refreshStatus(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["refreshStatus"].firstMatch
    }

    private func refresh(_ app: XCUIApplication, during: () -> Void = {}) {
        let button = app.otherElements["refreshButton"].firstMatch.exists ? app.otherElements["refreshButton"] : app.buttons["refreshButton"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
        during()
        // Cards land independently. The status line reports the completed round.
        let status = refreshStatus(app)
        let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH '刚刚'"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 25), .completed, "refresh did not finish: \(status.label)")
    }

    func testDeskRefreshReplayAndExit() {
        let app = launch(["-previewDesk", "-forcePro"])
        let close = app.buttons["deskClose"]
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        let ferry = app.buttons["deskProject-Pocket Ferry"]
        XCTAssertTrue(ferry.waitForExistence(timeout: 5))
        ferry.tap()
        XCTAssertTrue(ferry.isSelected)
        app.buttons["deskProject-Lumen Notes"].tap()
        let number = app.descendants(matching: .any)["deskNumber"].firstMatch
        XCTAssertTrue(number.waitForExistence(timeout: 5))
        let baseline = number.label
        XCTAssertFalse(baseline.isEmpty)
        attach(app, name: "desk-before")
        let refresh = app.descendants(matching: .any)["refreshButton"].firstMatch
        refresh.tap()
        let slider = app.sliders["deskTimeline"]
        XCTAssertTrue(slider.waitForExistence(timeout: 15))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: slider)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 20), .completed)
        let latest = number.label
        XCTAssertNotEqual(latest, baseline)
        attach(app, name: "desk-after")
        slider.adjust(toNormalizedSliderPosition: 0)
        let back = app.buttons["deskLatest"]
        XCTAssertTrue(back.waitForExistence(timeout: 4))
        XCTAssertEqual(number.label, baseline)
        back.tap()
        XCTAssertTrue(back.waitForNonExistence(timeout: 3))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertTrue(refresh.waitForExistence(timeout: 4))
        homeMenu(app, "homeSearch")
        XCTAssertTrue(app.textFields["globalSearchField"].waitForExistence(timeout: 5))
    }

    func testAddSheetReopensAfterInteractiveDismissal() {
        let app = makeApp(["-resetState", "-sampleWorkspace"])
        app.launch()
        let first = app.buttons["target-Lumen Notes"]
        homeMenu(app, "homeAddProject")
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(first.isSelected)
        app.buttons["target-Pocket Ferry"].tap()
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        top.press(forDuration: 0.05, thenDragTo: bottom, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(first.waitForNonExistence(timeout: 5))
        homeMenu(app, "homeAddProject")
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(first.isSelected)
    }

    func testProjectOpensLinearConfirmationDirectly() {
        let app = makeApp(["-resetState", "-sampleWorkspace", "-sampleConnections"])
        app.launch()
        projectHeader(app, named: "Pocket Ferry").tap()
        XCTAssertTrue(app.staticTexts["Pocket Ferry"].waitForExistence(timeout: 5))
        let tile = app.buttons["addSource-linear"]
        for _ in 0..<4 where !tile.isHittable { app.swipeUp() }
        tile.tap()
        XCTAssertTrue(app.buttons["reuseAccount"].waitForExistence(timeout: 5))
        app.buttons["connectionBack"].tap()
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["关闭"].isHittable)
    }

    func testSavedLinearAccountWaitsForConfirmation() { checkLinearSetup(language: "zh-Hans") }
    func testSavedLinearAccountGermanLayout() { checkLinearSetup(language: "de") }
    func testSavedLinearAccountArabicLayout() { checkLinearSetup(language: "ar") }

    private func checkLinearSetup(language: String) {
        let app = makeApp(["-resetState", "-sampleWorkspace", "-sampleConnections"], language: language)
        app.launch()
        homeMenu(app, "homeAddProject")
        app.buttons["target-Pocket Ferry"].tap()
        let tile = app.buttons["addSource-linear"]
        let origin = tile.frame
        let reuse = app.buttons["reuseAccount"]
        let back = app.buttons["connectionBack"]
        tile.tap()
        XCTAssertTrue(reuse.waitForExistence(timeout: 5))
        XCTAssertTrue(reuse.isHittable)
        app.buttons["useAnotherAccount"].tap()
        XCTAssertTrue(app.buttons["linearSignIn"].isHittable)
        back.tap()
        reuse.tap()
        let team = app.buttons["linearTeam-FERRY"]
        XCTAssertTrue(team.waitForExistence(timeout: 5))
        XCTAssertTrue(team.isSelected)
        app.buttons["changeAccount"].tap()
        back.tap()
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        XCTAssertEqual(tile.frame.minY, origin.minY, accuracy: 2)
        tile.tap()
        XCTAssertTrue(reuse.waitForExistence(timeout: 5))
        reuse.tap()
        app.buttons["linearUseTeams"].tap()
        XCTAssertTrue(app.buttons["source-linear"].waitForExistence(timeout: 5))
    }

    func testWelcomeOffersDemoAndConnect() {
        let app = makeApp(["-resetState"])
        app.launch()
        XCTAssertTrue(app.buttons["startConnecting"].waitForExistence(timeout: 5))
        app.buttons["tryDemo"].tap()
        XCTAssertTrue(app.staticTexts["总览"].waitForExistence(timeout: 5))
        attach(app, name: "demo-home")
        // The way out sits beside the title, not at the end of the list.
        app.buttons["leaveDemo"].tap()
        XCTAssertTrue(app.buttons["startConnecting"].waitForExistence(timeout: 5))
    }

    /// 问问 rearranged a card: it is made with no card under the answer, its button opens 设置, and 改动记录 keeps its
    /// change and the person's own, each taken back from there.
    func testAskArrangesTheAppAndTheLogTakesItBack() {
        let app = launch(["-askConsented", "-askServer", "http://127.0.0.1:1", "-askAppFixture", "-tab", "ask"])
        XCTAssertTrue(app.otherElements["askOffer"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.otherElements["askChange"].exists, "the app's own change has no card")
        XCTAssertFalse(app.buttons["askChangeUndo"].exists)
        attach(app, name: "ask-app-change")

        // The button under the answer opens 设置, where 改动记录 has 问问's change, to take back there.
        app.buttons["askOfferAction"].tap()
        let changes = app.buttons["settingsChanges"]
        XCTAssertTrue(changes.waitForExistence(timeout: 5))
        changes.tap()
        XCTAssertTrue(app.descendants(matching: .any)["changeLog"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Card without the bars"].exists, "问问's line for it")
        let undoAsk = app.buttons["changeLogUndo"].firstMatch
        XCTAssertTrue(undoAsk.exists)
        undoAsk.tap()
        XCTAssertTrue(app.staticTexts["已撤销"].waitForExistence(timeout: 5))

        // The person's own change is kept too, and goes back from here.
        let log = app.descendants(matching: .any)["changeLog"]
        log.buttons["返回"].tap()
        let haptics = app.switches["触感反馈"]
        XCTAssertTrue(haptics.waitForExistence(timeout: 5))
        let was = haptics.value as? String
        haptics.tap()
        XCTAssertNotEqual(haptics.value as? String, was)
        changes.tap()
        let undo = app.buttons["changeLogUndo"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 5))
        attach(app, name: "change-log")
        undo.tap()
        XCTAssertFalse(app.buttons["changeLogUndo"].exists, "both changes taken back")
        log.buttons["返回"].tap()
        XCTAssertTrue(haptics.waitForExistence(timeout: 5))
        XCTAssertEqual(haptics.value as? String, was, "taken back")
    }

    func testSettingsLeadsWithLeavingDemo() {
        let app = launch()
        homeMenu(app, "settings")
        let leave = app.buttons["settingsLeaveDemo"]
        XCTAssertTrue(leave.waitForExistence(timeout: 5))
        attach(app, name: "demo-settings")
        let language = app.buttons["settingsLanguage"]
        XCTAssertTrue(language.exists, "language row is shown in settings")
        XCTAssertTrue(app.buttons["settingsRate"].exists, "rating Snuffle is a row away")
        leave.tap()
        let welcome = app.buttons["startConnecting"].waitForExistence(timeout: 5)
        attach(app, name: "after-leaving-demo")
        XCTAssertTrue(welcome)
    }

    /// Settings › 猫猫的样子: pick flagship breeds (BSH blue-white, orange tabby), apply lemon × lilac odd-eyes,
    /// preview a Pro coat with the try-on banner leading to Paywall, and reset back to default.
    func testCatWardrobeBreedsOddEyesAndProTryOn() throws {
        if let session = try? SKTestSession(configurationFileNamed: "Products") {
            session.resetToDefaultState()
            session.disableDialogs = true
            session.clearTransactions()
        }
        let app = launch()
        homeMenu(app, "settings")
        let catRow = app.buttons["settingsCat"]
        XCTAssertTrue(catRow.waitForExistence(timeout: 5))
        catRow.tap()

        XCTAssertTrue(app.buttons["catBreed_bsh"].waitForExistence(timeout: 5))
        app.buttons["catBreed_bsh"].tap()
        let bshBlueWhite = app.buttons["catCoat_bsh_blue_white"]
        XCTAssertTrue(bshBlueWhite.waitForExistence(timeout: 3))
        bshBlueWhite.tap()
        attach(app, name: "cat-wardrobe-bsh-blue-white")

        // Switch to orange tabby (free flagship).
        app.buttons["catBreed_orange"].tap()
        let orangeTabby = app.buttons["catCoat_orange_tabby"]
        XCTAssertTrue(orangeTabby.waitForExistence(timeout: 3))
        orangeTabby.tap()
        attach(app, name: "cat-wardrobe-orange-tabby")

        // Switch to Eyes tab and pick lemon × lilac odd-eyes.
        let eyesTab = app.buttons["眼睛"]
        XCTAssertTrue(eyesTab.waitForExistence(timeout: 3))
        eyesTab.tap()
        let oddPreset = app.buttons["catEyePreset_lemon-lilac"]
        XCTAssertTrue(oddPreset.waitForExistence(timeout: 3))
        oddPreset.tap()
        attach(app, name: "cat-wardrobe-odd-eyes")

        // Switch back to Breed tab and preview a Pro coat -> try-on banner opens Paywall.
        app.buttons["品种"].tap()
        app.buttons["catBreed_bsh"].tap()
        let golden = app.buttons["catCoat_bsh_golden"]
        XCTAssertTrue(golden.waitForExistence(timeout: 3))
        golden.tap()
        let upgrade = app.buttons["catWardrobeUpgradePro"]
        XCTAssertTrue(upgrade.waitForExistence(timeout: 5), "locked Pro coat shows try-on banner with upgrade CTA")
        attach(app, name: "cat-wardrobe-pro-tryon")
        upgrade.tap()
        XCTAssertTrue(app.buttons["closePaywall"].waitForExistence(timeout: 5))
        attach(app, name: "cat-wardrobe-paywall")
        app.buttons["closePaywall"].tap()

        // Reset back to default.
        let reset = app.buttons["catWardrobeReset"]
        XCTAssertTrue(reset.waitForExistence(timeout: 3))
        reset.tap()
    }

    func testCatWardrobeLayout_de() { openCatWardrobeLayout("de") }
    func testCatWardrobeLayout_ar() { openCatWardrobeLayout("ar") }

    private func openCatWardrobeLayout(_ language: String) {
        let app = makeApp(["-resetState", "-demo"], language: language)
        app.launch()
        homeMenu(app, "settings")
        let catRow = app.buttons["settingsCat"]
        XCTAssertTrue(catRow.waitForExistence(timeout: 5))
        catRow.tap()
        XCTAssertTrue(app.buttons["catBreed_bsh"].waitForExistence(timeout: 5))
        app.buttons["catBreed_bsh"].tap()
        app.buttons["catCoat_bsh_blue_white"].tap()
        attach(app, name: "cat-wardrobe-\(language)")
    }

    private func revealReviewActions(_ app: XCUIApplication) {
        // Bring the translation button above the floating tabs, away from the cat.
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -156)), withVelocity: .slow, thenHoldForDuration: 0.15)
        XCTAssertTrue(app.buttons["catNudgeDismiss"].waitForNonExistence(timeout: 3))
    }

    /// Reviews in another language read translated, with the original a tap away; where translating fails the card
    /// offers the system's sheet; a reply goes out in the reviewer's language. `-fakeTranslation` stands in for Google.
    func testReviewTranslation() {
        let app = launch(["-fakeTranslation"])
        app.buttons["tab-store"].tap()
        let original = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'original-'")).firstMatch
        XCTAssertTrue(original.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '[译]'")).firstMatch.exists)
        revealReviewActions(app)
        attach(app, name: "reviews-translated")
        original.tap()
        XCTAssertEqual(original.label, "看译文")
        original.tap()

        // The reply button on the same card.
        app.buttons["reply-" + original.identifier.dropFirst("original-".count)].tap()
        let toggle = app.switches["translateReply"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "1", "a review read translated is answered in its language")
        let field = app.textViews["replyText"]
        field.tap()
        field.typeText("谢谢反馈")
        XCTAssertTrue(app.staticTexts["[译] 谢谢反馈"].waitForExistence(timeout: 5))
        attach(app, name: "reply-translated")
        app.buttons["取消"].tap()

        // The Spanish demo review stands for Google out of reach.
        let unavailable = app.buttons["translate-d3"]
        for _ in 0..<4 where !unavailable.exists { app.swipeUp() }
        XCTAssertTrue(unavailable.waitForExistence(timeout: 5))
        attach(app, name: "review-untranslated")
    }

    func testLocalizedDemoReviewAndOverview() {
        let app = makeApp(["-resetState", "-demo"], language: "es")
        app.launch()
        app.buttons["homeInbox"].tap()
        let inbox = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'todo-linear.unread_inbox|'")).firstMatch
        XCTAssertTrue(inbox.waitForExistence(timeout: 10))
        XCTAssertTrue(inbox.label.contains("Notificaciones sin leer"), inbox.label)
        attach(app, name: "es-overview-inbox")
        app.buttons["closeInbox"].tap()

        app.buttons["tab-store"].tap()
        let original = app.buttons["original-d1"]
        XCTAssertTrue(original.waitForExistence(timeout: 8))
        let body = app.staticTexts["reviewBody-d1"]
        XCTAssertTrue(body.label.contains("dos cuadernos"), body.label)
        XCTAssertTrue(body.label.contains("Pago por la app"), body.label)
        revealReviewActions(app)
        attach(app, name: "es-demo-review")
        original.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(body.label.contains("two notebooks"), body.label)
    }

    func testRefreshCountsAndShowsCards() {
        let app = launch()
        XCTAssertTrue(app.staticTexts["Lumen Notes"].waitForExistence(timeout: 5))
        let today = app.buttons["tab-today"].frame
        if abs(today.midY - app.buttons["tab-ask"].frame.midY) > 1 {
            let button = app.descendants(matching: .any)["refreshButton"].firstMatch.frame
            let inset = min(today.midX - app.frame.minX, app.frame.maxX - today.midX)
            XCTAssertEqual(inset, 48, accuracy: 1)
            XCTAssertEqual(button.midX, today.midX, accuracy: 1)
        }
        refresh(app)
        XCTAssertTrue(refreshStatus(app).label.contains("第 1 次"))
        refresh(app)
        XCTAssertTrue(refreshStatus(app).label.contains("第 2 次"))
        attach(app, name: "home-after-refresh")
    }

    /// Holding the refresh button plays with the cat and brings a gift instead of refreshing; dragged off the button,
    /// the finger is a dot it chases, and a tap afterwards refreshes as before.
    func testHoldingRefreshPlaysWithTheCat() {
        let app = launch()
        XCTAssertTrue(app.staticTexts["Lumen Notes"].waitForExistence(timeout: 5))
        refresh(app)
        let status = refreshStatus(app)
        XCTAssertTrue(status.label.contains("第 1 次"))
        let button = app.buttons["refreshButton"]
        // Lift while the cat is still fetching. It finishes the delivery on its own.
        button.press(forDuration: 1.6)
        let gift = app.buttons["catGift"]
        XCTAssertTrue(gift.waitForExistence(timeout: 3))
        attach(app, name: "cat-gift")
        XCTAssertTrue(status.label.contains("第 1 次"), "a hold does not refresh")
        gift.tap()
        XCTAssertTrue(gift.waitForNonExistence(timeout: 3))
        app.buttons["tab-today"].tap()
        let far = app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.45))
        button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.9, thenDragTo: far, withVelocity: .slow, thenHoldForDuration: 2.5)
        // Home again after a look round.
        sleep(3)
        XCTAssertTrue(status.label.contains("第 1 次"), "a chase does not refresh")
        refresh(app)
        XCTAssertTrue(status.label.contains("第 2 次"))
    }

    /// A refresh that reaches a milestone ends with the cat diving into the button for the award's card; the card opens
    /// the certificate, whose 晒一晒 opens the share panel over it, and 收下 puts it away.
    func testMilestoneRefreshBringsAnAward() {
        let app = openAward("zh-Hans")
        app.buttons["awardShare"].tap()
        let save = app.buttons["shareSave"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        attach(app, name: "award-share")
        // 更多 finds the top of the stack over the full-screen certificate. The system's sheet is another process's: it
        // shows as the panel no longer taking taps. A tap above it puts it away.
        app.buttons["shareMore"].tap()
        XCTAssertTrue(waitUntil(15) { !save.isHittable }, "the system's share sheet over the panel")
        sleep(3)
        attach(app, name: "award-share-more")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        XCTAssertTrue(waitUntil(5) { save.isHittable }, "the panel is still there after it")
        app.buttons["shareClose"].tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 5))
        let take = app.buttons["awardTake"]
        take.tap()
        XCTAssertTrue(take.waitForNonExistence(timeout: 3))
        XCTAssertFalse(app.buttons["catAward"].exists, "the card was opened, not left behind")
    }

    /// The award's card and certificate in a long language and right to left.
    func testAwardLayout_de() { openAward("de").buttons["awardTake"].tap() }
    func testAwardLayout_ar() { openAward("ar").buttons["awardTake"].tap() }

    /// Refreshes with an award to bring and opens its certificate from the cat's card.
    private func openAward(_ language: String) -> XCUIApplication {
        let app = makeApp(["-resetState", "-demo", "-catAward"], language: language)
        app.launch()
        let button = app.buttons["refreshButton"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        button.tap()
        let card = app.buttons["catAward"]
        XCTAssertTrue(card.waitForExistence(timeout: 25), "the award's card in \(language)")
        XCTAssertTrue(card.label.contains("1"))
        attach(app, name: "award-card-\(language)")
        card.tap()
        XCTAssertTrue(app.buttons["awardTake"].waitForExistence(timeout: 3))
        // Past the certificate's entrance.
        sleep(1)
        attach(app, name: "award-certificate-\(language)")
        return app
    }

    /// Outside demo mode an award stays on the wall in 设置 › 它叼来的, where it opens again.
    func testAwardsWallKeepsWhatTheCatBrought() {
        let app = makeApp(["-resetState", "-sampleWorkspace", "-catAward"])
        app.launch()
        let button = app.buttons["refreshButton"]
        XCTAssertTrue(button.waitForExistence(timeout: 5))
        homeMenu(app, "settings")
        XCTAssertTrue(app.buttons["upgradePro"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["settingsAwards"].exists, "no wall before the first award")
        app.buttons["完成"].tap()
        button.tap()
        let card = app.buttons["catAward"]
        XCTAssertTrue(card.waitForExistence(timeout: 25))
        card.tap()
        XCTAssertTrue(app.buttons["awardTake"].waitForExistence(timeout: 3))
        app.buttons["awardTake"].tap()
        homeMenu(app, "settings")
        let row = app.buttons["settingsAwards"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("1 张奖状"), row.label)
        row.tap()
        let tile = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '奖状' AND label CONTAINS '累计用户'")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        attach(app, name: "awards-wall")
        tile.tap()
        let done = app.buttons["awardTake"]
        XCTAssertTrue(done.waitForExistence(timeout: 3))
        XCTAssertEqual(done.label, "完成")
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 3))
    }

    /// A refresh puts nothing over the numbers. Held, the cat brings the day's news with 晒一晒, which opens the panel;
    /// it swipes between styles, hides the numbers and copies the card.
    func testShareCardFromTheCatsGift() {
        let app = launch()
        XCTAssertTrue(app.staticTexts["Lumen Notes"].waitForExistence(timeout: 5))
        let gift = app.buttons["catGift"], giftShare = app.buttons["catGiftShare"]
        refresh(app)
        XCTAssertFalse(app.buttons["shareBadge"].exists, "no share button after a refresh")
        XCTAssertFalse(gift.exists, "no card over the numbers after a refresh")
        app.buttons["refreshButton"].press(forDuration: 1.6)
        XCTAssertTrue(giftShare.waitForExistence(timeout: 6))
        attach(app, name: "share-gift")
        giftShare.tap()
        let save = app.buttons["shareSave"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        attach(app, name: "share-panel")
        app.descendants(matching: .any)["sharePreview"].firstMatch.swipeLeft()
        app.descendants(matching: .any)["shareMasked"].firstMatch.tap()
        app.buttons["shareCopy"].tap()
        XCTAssertTrue(app.staticTexts["已复制"].waitForExistence(timeout: 5))
        app.buttons["shareClose"].tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 5))
    }

    // The center can hit a nested traffic button. Target the same header in either layout direction.
    private func projectHeader(_ app: XCUIApplication, named name: String = "Lumen Notes") -> XCUICoordinate {
        let card = app.buttons["card-\(name)"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        return card.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08))
    }

    /// A project card's menu opens the share panel for that project and lets the person switch to every project.
    func testShareCardFromProjectMenu() {
        let app = launch()
        projectHeader(app).press(forDuration: 1.2)
        let share = app.buttons["shareCard"]
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        share.tap()
        let save = app.buttons["shareSave"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        let panel = app.otherElements["sharePanel"].firstMatch
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        let close = app.buttons["shareClose"]
        XCTAssertGreaterThanOrEqual(close.frame.minY, panel.frame.minY)
        XCTAssertGreaterThanOrEqual(close.frame.height, 44)
        XCTAssertLessThanOrEqual(save.frame.maxY, panel.frame.maxY + 1)
        app.buttons["shareProject-all"].tap()
        XCTAssertTrue(app.buttons["shareProject-all"].isSelected)
        attach(app, name: "share-panel-all")
        app.buttons["shareClose"].tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 5))
    }

    /// Tapping 存到相册 saves the share card to Photos and shows the saved toast without crashing.
    func testShareCardSavesToPhotos() {
        let app = launch()
        projectHeader(app).press(forDuration: 1.2)
        let share = app.buttons["shareCard"]
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        share.tap()
        let save = app.buttons["shareSave"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        save.tap()
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        let saved = app.staticTexts["已存到相册"]
        XCTAssertTrue(waitUntil(15) {
            if saved.exists { return true }
            if alert.exists { alert.buttons.element(boundBy: 1).tap() }
            return false
        })
        app.buttons["shareClose"].tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 5))
    }

    /// An answer is shared whole, the panel scrolling through the card (charts on it: `ShareCardTests`).
    func testShareWholeAnswer() {
        let app = launch(["-askConsented", "-askFollowUpFixture", "-askServer", "http://127.0.0.1:1"])
        app.buttons["tab-ask"].tap()
        let share = app.buttons["askShare"]
        XCTAssertTrue(share.waitForExistence(timeout: 8))
        // A long answer starts at its question. On a short screen the composer covers the final actions.
        let jump = app.buttons["askJump"]
        if jump.exists { jump.tap() }
        share.tap()
        let save = app.buttons["shareSave"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        attach(app, name: "share-answer")
        app.descendants(matching: .any)["sharePreview"].firstMatch.swipeUp()
        attach(app, name: "share-answer-end")
        app.buttons["shareCopy"].tap()
        XCTAssertTrue(app.staticTexts["已复制"].waitForExistence(timeout: 5))
        app.buttons["shareClose"].tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 5))
    }

    /// The panel from a project card's menu, in a long language and right to left.
    func testShareCardLayout_de() { checkSharePanel("de") }
    func testShareCardLayout_ar() { checkSharePanel("ar") }

    private func checkSharePanel(_ language: String) {
        let app = makeApp(["-resetState", "-demo"], language: language)
        app.launch()
        projectHeader(app).press(forDuration: 1.2)
        let share = app.buttons["shareCard"]
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        share.tap()
        XCTAssertTrue(app.buttons["shareSave"].waitForExistence(timeout: 5))
        attach(app, name: "\(language)-share-panel")
        app.descendants(matching: .any)["sharePreview"].firstMatch.swipeLeft()
        attach(app, name: "\(language)-share-receipt")
        app.buttons["shareClose"].tap()
    }

    func testReplayRestoresFadedMarksAfterRelaunch() {
        let app = launch()
        refresh(app)
        refresh(app)
        app.terminate()
        let reopened = makeApp(["-demo"])
        reopened.launch()
        let status = reopened.buttons["refreshStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 8))
        // The chips say what moved for a while, then fade out of the card's label.
        let card = reopened.buttons["card-Lumen Notes"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        let faded = card.label
        for _ in 0..<2 {
            status.tap()
            let look = reopened.buttons["recapLook"].firstMatch
            XCTAssertTrue(look.waitForExistence(timeout: 5))
            look.tap()
            let replay = reopened.buttons["recapReplay"]
            XCTAssertTrue(replay.waitForExistence(timeout: 4))
            replay.tap()
            let shown = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", faded), object: card)
            XCTAssertEqual(XCTWaiter.wait(for: [shown], timeout: 6), .completed)
            let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", faded), object: card)
            XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 14), .completed)
            XCTAssertTrue(status.label.contains("第 2 次"))
        }
    }

    /// The status line opens the day's receipt with what was just refreshed; the week beside it leads back to a day,
    /// and both go out as a picture.
    func testRefreshReceiptAndWeek() {
        let app = launch()
        refresh(app)
        refresh(app)
        refreshStatus(app).tap()
        let count = app.descendants(matching: .any)["recapCount"].firstMatch
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        XCTAssertTrue(count.label.hasPrefix("2"), count.label)
        let look = app.buttons["recapLook"].firstMatch
        XCTAssertTrue(look.waitForExistence(timeout: 5))
        look.tap()
        XCTAssertTrue(app.staticTexts["第 2 次刷新"].waitForExistence(timeout: 3))
        attach(app, name: "recap-day")
        app.buttons["recapBack"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '昨天'")).firstMatch.waitForExistence(timeout: 3)
            || app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH '昨天'")).firstMatch.exists)
        XCTAssertFalse(count.label.hasPrefix("2 "), count.label)
        attach(app, name: "recap-yesterday")
        app.buttons["recapShare"].tap()
        XCTAssertTrue(app.buttons["shareSave"].waitForExistence(timeout: 5))
        attach(app, name: "recap-day-share")
        app.buttons["shareClose"].tap()
        XCTAssertTrue(app.buttons["shareSave"].waitForNonExistence(timeout: 5))

        app.buttons["按周"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["recapWeekCount"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["recapBack"].tap()
        let day = app.buttons["recapWeekDay"].firstMatch
        XCTAssertTrue(day.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "recapWeekDay").count, 7)
        attach(app, name: "recap-week")
        app.buttons["recapShare"].tap()
        XCTAssertTrue(app.buttons["shareSave"].waitForExistence(timeout: 5))
        attach(app, name: "recap-week-share")
        app.buttons["shareClose"].tap()
        XCTAssertTrue(app.buttons["shareSave"].waitForNonExistence(timeout: 5))
        day.tap()
        XCTAssertTrue(look.waitForExistence(timeout: 5))
        app.buttons["recapClose"].tap()
        XCTAssertTrue(look.waitForNonExistence(timeout: 5))
    }

    /// A full day and a full week in a long language and in a right-to-left one.
    func testRecapFullDayInOtherLanguages() {
        for (language, week) in [("de", "Woche"), ("ar", "أسبوع")] {
            let app = makeApp(["-resetState", "-demo", "-sampleRefreshes"], language: language)
            app.launch()
            let button = app.buttons["refreshButton"]
            XCTAssertTrue(button.waitForExistence(timeout: 8))
            button.tap()
            let status = app.buttons["refreshStatus"]
            XCTAssertTrue(status.waitForExistence(timeout: 25))
            status.tap()
            XCTAssertTrue(app.buttons["recapLook"].firstMatch.waitForExistence(timeout: 5))
            attach(app, name: "\(language)-recap-day")
            app.buttons["recapShare"].tap()
            XCTAssertTrue(app.buttons["shareSave"].waitForExistence(timeout: 5))
            attach(app, name: "\(language)-recap-day-share")
            app.buttons["shareClose"].tap()
            XCTAssertTrue(app.buttons["shareSave"].waitForNonExistence(timeout: 5))
            app.buttons[week].tap()
            XCTAssertTrue(app.descendants(matching: .any)["recapWeekCount"].firstMatch.waitForExistence(timeout: 5))
            app.buttons["recapBack"].tap()
            attach(app, name: "\(language)-recap-week")
            app.buttons["recapShare"].tap()
            XCTAssertTrue(app.buttons["shareSave"].waitForExistence(timeout: 5))
            attach(app, name: "\(language)-recap-week-share")
            app.terminate()
        }
    }

    func testFailedSourceLeavesANoteThatCloses() {
        let app = launch(["-scenario", "failure"])
        app.buttons["refreshButton"].tap()
        // Observe the six-second notice directly, then verify the persistent status and card.
        let message = app.staticTexts["RevenueCat 没连上"]
        XCTAssertTrue(message.waitForExistence(timeout: 15))
        app.buttons["noticeClose"].tap()
        XCTAssertTrue(message.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["card-Pocket Ferry"].label.contains("停在"))
        XCTAssertTrue(refreshStatus(app).label.hasSuffix("RevenueCat 没连上"))
    }

    func testQuietRefreshSaysNothingChanged() {
        let app = launch(["-scenario", "quiet"])
        refresh(app)
        refresh(app) {
            // Watch the first card as it lands. Its mark can fade before a slow status query finishes.
            let marked = app.buttons.matching(NSPredicate(format: "identifier == 'card-Lumen Notes' AND label CONTAINS '没变化'"))
            XCTAssertTrue(marked.firstMatch.waitForExistence(timeout: 10))
        }
        XCTAssertTrue(refreshStatus(app).label.contains("第 2 次"))
    }

    func testOverviewRepeatedPullsSettleWithoutAnotherSwipe() {
        let app = launch(["-scenario", "quiet"])
        let card = app.buttons["card-Lumen Notes"]
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        // Refreshing can add the midnight hint to the chart, changing the card's height.
        let top = card.frame.minY
        let start = card.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.08))
        start.press(forDuration: 0.08, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 45)))
        XCTAssertEqual(app.buttons["refreshButton"].label, "刷新全部项目")
        for round in 1...2 {
            let end = start.withOffset(CGVector(dx: 0, dy: app.frame.height * 0.52))
            start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.5)
            let done = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "label CONTAINS %@", "第 \(round) 次"), object: refreshStatus(app))
            XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 25), .completed)
            // Do not touch the screen between release and checking the idle list.
            XCTAssertEqual(app.buttons["refreshButton"].label, "刷新全部项目")
            XCTAssertEqual(card.frame.minY, top, accuracy: 5)
            XCTAssertFalse(app.activityIndicators.firstMatch.exists)
        }
        attach(app, name: "overview-pull-idle")
    }

    func testOverviewPullReleasesTheListWhileReadsContinue() {
        let app = launch(["-scenario", "quiet", "-slowDemoRefresh"])
        let card = app.buttons["card-Lumen Notes"]
        let refreshButton = app.buttons["refreshButton"]
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        // The lift scales a loading card around its center. Compare that stable point, not its moving top edge.
        let center = card.frame.midY
        let start = card.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.08))
        let end = start.withOffset(CGVector(dx: 0, dy: app.frame.height * 0.52))
        start.press(forDuration: 0.08, thenDragTo: end)
        let returned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            MainActor.assumeIsolated {
                refreshButton.label == "停止刷新" && abs(card.frame.midY - center) < 5
            }
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [returned], timeout: 5), .completed)
        attach(app, name: "overview-pull-in-progress")
        refreshButton.tap()
        XCTAssertEqual(refreshButton.label, "刷新全部项目")
        XCTAssertEqual(card.frame.midY, center, accuracy: 5)
        app.buttons["homeMore"].tap()
        XCTAssertTrue(app.buttons["settings"].waitForExistence(timeout: 5))
    }

    /// No system refresh control on a page: it could stay pinned with a frozen spinner after the app left the front.
    func testProjectPullReleasesTheListAcrossBackground() {
        let app = launch(["-scenario", "quiet", "-slowDemoRefresh"])
        let card = app.buttons["card-Lumen Notes"]
        XCTAssertTrue(card.waitForExistence(timeout: 8))
        card.tap()
        let chip = app.buttons["boardChip-overview"]
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        let top = chip.frame.minY
        let refreshButton = app.buttons["refreshButton"]
        let start = chip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 3))
        start.press(forDuration: 0.08, thenDragTo: start.withOffset(CGVector(dx: 0, dy: app.frame.height * 0.5)))
        let released = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            MainActor.assumeIsolated { refreshButton.label == "停止刷新" && abs(chip.frame.minY - top) < 5 }
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [released], timeout: 5), .completed)
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5))
        app.activate()
        let idle = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "刷新全部项目"), object: refreshButton)
        XCTAssertEqual(XCTWaiter.wait(for: [idle], timeout: 25), .completed)
        // Do not touch the screen between coming back and checking the page.
        XCTAssertEqual(chip.frame.minY, top, accuracy: 5)
        XCTAssertFalse(app.activityIndicators.firstMatch.exists)
        attach(app, name: "project-pull-after-background")
    }

    func testStopRefreshShowsNoticeAndRestarts() {
        let app = launch(["-scenario", "quiet", "-slowDemoRefresh"])
        let button = app.buttons["refreshButton"]
        button.tap()
        XCTAssertEqual(button.label, "停止刷新")
        button.tap()
        let notice = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH '刷新已停止，已完成'")).firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 3))
        XCTAssertEqual(button.label, "刷新全部项目")
        attach(app, name: "refresh-stopped")
        refresh(app)
        XCTAssertFalse(notice.exists)
        XCTAssertTrue(refreshStatus(app).label.contains("第 1 次"))
    }

    func testPossiblePayerGermanAndArabic() {
        for (language, title) in [("de", "Mögliche zahlende Person"), ("ar", "الدافع المحتمل")] {
            let app = makeApp(["-resetState", "-demo"], language: language)
            app.launch()
            app.buttons["tab-money"].tap()
            app.buttons["moneyScope-Pocket Ferry"].tap()
            let order = app.buttons.matching(identifier: "order").firstMatch
            XCTAssertTrue(order.waitForExistence(timeout: 8))
            order.tap()
            let heading = app.staticTexts[title]
            XCTAssertTrue(heading.waitForExistence(timeout: 10))
            XCTAssertTrue(app.frame.contains(heading.frame))
            app.terminate()
        }
    }

    /// A PostHog order shows its person, their surfaces and their year as a calendar, then as a timeline, and their most
    /// used events; in long German words and right-to-left Arabic nothing runs off the screen.
    func testPostHogPayer() {
        for (language, timeline) in [("zh-Hans", "时间线"), ("de", "Zeitleiste"), ("ar", "الخط الزمني")] {
            let app = makeApp(["-resetState", "-demo"], language: language)
            app.launch()
            app.buttons["tab-money"].tap()
            app.buttons["moneyScope-Lumen Notes"].tap()
            let order = app.buttons.matching(identifier: "order").firstMatch
            XCTAssertTrue(order.waitForExistence(timeout: 8))
            order.tap()
            let surfaces = app.descendants(matching: .any)["payerSurfaces"]
            XCTAssertTrue(surfaces.waitForExistence(timeout: 10), language)
            attach(app, name: "posthog-payer-\(language)")
            app.swipeUp()
            XCTAssertTrue(app.frame.contains(surfaces.frame), language)
            let calendar = app.descendants(matching: .any)["payerCalendar"]
            XCTAssertTrue(calendar.waitForExistence(timeout: 5), language)
            XCTAssertTrue(app.frame.contains(calendar.frame), language)
            attach(app, name: "posthog-payer-calendar-\(language)")
            app.buttons[timeline].tap()
            let story = app.descendants(matching: .any)["payerTimeline"]
            XCTAssertTrue(story.waitForExistence(timeout: 5), language)
            XCTAssertTrue(story.frame.minX >= app.frame.minX && story.frame.maxX <= app.frame.maxX, language)
            attach(app, name: "posthog-payer-timeline-\(language)")
            app.swipeUp()
            let features = app.descendants(matching: .any)["payerFeatures"]
            XCTAssertTrue(features.waitForExistence(timeout: 10), language)
            XCTAssertTrue(app.frame.contains(features.frame), language)
            attach(app, name: "posthog-payer-end-\(language)")
            app.terminate()
        }
    }

    /// The 收入 tab's pill and 收入从哪来 in long German words and right-to-left Arabic: nothing runs off the screen.
    func testRevenueSourceGermanAndArabic() {
        for language in ["de", "ar"] {
            let app = makeApp(["-resetState", "-demo"], language: language)
            app.launch()
            app.buttons["tab-money"].tap()
            let pill = app.buttons["revenueSourceButton"]
            XCTAssertTrue(pill.waitForExistence(timeout: 8))
            XCTAssertTrue(app.frame.contains(pill.frame), language)
            pill.tap()
            let lumen = app.buttons["revenueSourceProject-Lumen Notes"]
            XCTAssertTrue(lumen.waitForExistence(timeout: 5))
            lumen.tap()
            let event = app.buttons["revenueSource-event"]
            XCTAssertTrue(event.waitForExistence(timeout: 5))
            XCTAssertTrue(app.frame.contains(event.frame), language)
            attach(app, name: "revenue-source-\(language)")
            app.buttons["otherRevenueEvent"].tap()
            XCTAssertTrue(app.staticTexts["purchase"].waitForExistence(timeout: 5))
            attach(app, name: "revenue-events-\(language)")
            app.terminate()
        }
    }

    /// XCTest can report a visible metric tile as unhittable. Swiping again at the top starts a refresh.
    private func tapMetricTile(_ tile: XCUIElement, in app: XCUIApplication) {
        let window = app.frame
        let viewport = window.insetBy(dx: 0, dy: window.height * 0.15)
        for attempt in 0...6 {
            if tile.exists {
                let frame = tile.frame
                let center = CGPoint(x: frame.midX, y: frame.midY)
                if !frame.isEmpty, viewport.contains(center) {
                    app.coordinate(withNormalizedOffset: .zero)
                        .withOffset(CGVector(dx: center.x - window.minX, dy: center.y - window.minY)).tap()
                    return
                }
            }
            if attempt < 6 { app.swipeDown() }
        }
        XCTFail("Expected the metric tile to be visible above the tab bar")
    }

    func testTabsAndReply() {
        let app = launch()
        refresh(app)
        app.buttons["tab-money"].tap()
        // The last 30 days by default: a day often has no sale.
        XCTAssertTrue(app.buttons["30 天"].waitForExistence(timeout: 5) && app.buttons["30 天"].isSelected)
        XCTAssertTrue(app.staticTexts["订单"].exists)
        attach(app, name: "money")
        // Chart-based orders identify a possible payer.
        app.buttons["moneyScope-Pocket Ferry"].tap()
        let order = app.buttons.matching(NSPredicate(format: "identifier == 'order' AND NOT label CONTAINS '笔'")).firstMatch
        XCTAssertTrue(order.waitForExistence(timeout: 5))
        order.tap()
        XCTAssertTrue(app.staticTexts["累计付款"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["可能的付款人"].exists)
        attach(app, name: "order")
        app.buttons["关闭"].tap()
        app.buttons["今天"].tap()
        XCTAssertTrue(app.buttons["今天"].isSelected)
        app.buttons["tab-store"].tap()
        let reply = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'reply-'")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 5))
        attach(app, name: "reviews")
        reply.tap()
        let field = app.textViews["replyText"]
        field.tap()
        field.typeText("Thanks for the review!")
        attach(app, name: "reply")
        app.buttons["publishReply"].tap()
        XCTAssertTrue(app.buttons["publishReply"].waitForNonExistence(timeout: 5))
        // An answered review leaves the to-answer list; it shows its reply under 全部.
        let reviews = app.buttons.matching(NSPredicate(format: "label == '全部' AND identifier != 'revenuePeriod'")).firstMatch
        XCTAssertTrue(reviews.waitForExistence(timeout: 5))
        reviews.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '你的回复'")).firstMatch.waitForExistence(timeout: 5))
        attach(app, name: "reviews-replied")
        app.buttons["tab-money"].tap()
        XCTAssertTrue(app.buttons["moneyScope-Pocket Ferry"].isSelected, "returning keeps the project picked on this tab")
        app.buttons["tab-today"].tap()
        let card = app.buttons["card-Pocket Ferry"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        // A partly visible card's center can sit under the floating tab bar.
        if card.frame.midY >= app.buttons["refreshButton"].frame.minY { app.swipeUp() }
        card.tap()
        XCTAssertTrue(app.staticTexts["数据来源"].waitForExistence(timeout: 5))
        // The 收入 tab has a 7 天 button too.
        let week = app.segmentedControls.buttons["7 天"]
        for _ in 0..<4 where week.frame.maxY >= app.buttons["refreshButton"].frame.minY { app.swipeUp() }
        week.tap()
        XCTAssertTrue(week.isSelected)
        XCTAssertTrue(app.staticTexts["每日新增 · 按平台"].waitForExistence(timeout: 5))
        attach(app, name: "project-detail-week")
        // Each number says how it is counted.
        tapMetricTile(app.buttons["tile-active_week"], in: app)
        XCTAssertTrue(app.staticTexts["一句话"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["7 日活跃"].exists)
        XCTAssertTrue(app.buttons["metricSheetExplain"].exists, "问问 explains it")
        attach(app, name: "metric-sheet")
        // The parts, the HogQL and the editor wait folded.
        XCTAssertFalse(app.staticTexts["怎么算"].exists)
        app.buttons["metricSheetDetail"].tap()
        XCTAssertTrue(app.staticTexts["怎么算"].waitForExistence(timeout: 5))
        attach(app, name: "metric-sheet-detail")
    }

    /// 收入从哪来 opens from the 收入 tab's top right: every project's source in a list, one project's choices with
    /// today's amounts, and a choice the tab follows at once.
    func testRevenueSourceFromMoneyTab() {
        let app = launch()
        app.buttons["tab-money"].tap()
        let pill = app.buttons["revenueSourceButton"]
        XCTAssertTrue(pill.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["moneyScope-Lumen Notes"].exists)
        pill.tap()
        let lumen = app.buttons["revenueSourceProject-Lumen Notes"]
        XCTAssertTrue(lumen.waitForExistence(timeout: 5))
        attach(app, name: "revenue-sources")
        lumen.tap()
        let event = app.buttons["revenueSource-event"]
        XCTAssertTrue(event.waitForExistence(timeout: 5))
        XCTAssertTrue(event.isSelected)
        XCTAssertTrue(app.staticTexts["purchase"].exists, "the event counted is named, never typed")
        attach(app, name: "revenue-source")
        app.buttons["otherRevenueEvent"].tap()
        XCTAssertTrue(app.staticTexts["带币种"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["其他带数字的"].exists)
        attach(app, name: "revenue-events")
        app.buttons["返回"].tap()
        app.buttons["revenueSource-none"].tap()
        XCTAssertTrue(app.buttons["revenueSource-none"].isSelected)
        app.buttons["返回"].tap()
        XCTAssertTrue(lumen.waitForExistence(timeout: 5))
        XCTAssertTrue(lumen.label.contains("不统计"), lumen.label)
        app.buttons["返回"].tap()
        // Lumen Notes no longer counts revenue: the tab shows Pocket Ferry's alone.
        XCTAssertTrue(app.buttons["moneyScope-Lumen Notes"].waitForNonExistence(timeout: 5))
    }

    /// Opens the paywall from settings and for a locked feature, with the local StoreKit configuration so
    /// prices and the trial are real.
    func testPaywallPosterAndPlans() throws {
        #if targetEnvironment(simulator)
        let os = ProcessInfo.processInfo.operatingSystemVersion
        try XCTSkipIf(os.majorVersion == 26 && os.minorVersion == 5,
                      "StoreKitTest fails on the iOS 26.5 simulator (SKInternalErrorDomain 3); run on iOS 18 or 26.6+.")
        #endif
        let session = try SKTestSession(configurationFileNamed: "Products")
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()

        var app = launch()
        XCTAssertTrue(app.staticTexts["Lumen Notes"].waitForExistence(timeout: 5))
        homeMenu(app, "settings")
        app.buttons["upgradePro"].tap()

        // Opened from settings: no row stands out, yearly is selected with its free week.
        var purchase = app.buttons["purchase"]
        XCTAssertTrue(purchase.waitForExistence(timeout: 5))
        let trial = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == '免费试用 7 天'"), object: purchase)
        XCTAssertEqual(XCTWaiter.wait(for: [trial], timeout: 10), .completed, "button says \(purchase.label)")
        XCTAssertFalse(app.buttons["plan-ai.snuffle.pro.lifetime"].exists)
        attach(app, name: "paywall-settings")
        app.buttons["comparePlans"].tap()
        for perk in ["ask", "tasks", "projects", "history", "widgets", "cat"] {
            XCTAssertTrue(app.descendants(matching: .any)["compare-\(perk)"].waitForExistence(timeout: 3), perk)
        }
        attach(app, name: "paywall-compare")
        app.buttons["closeComparison"].tap()

        app.buttons["plan-ai.snuffle.pro.monthly"].tap()
        XCTAssertEqual(purchase.label, "订阅 · $2.99/月")
        attach(app, name: "paywall-monthly")
        XCTAssertFalse(app.buttons["plan-ai.snuffle.pro.lifetime"].exists)
        app.buttons["closePaywall"].tap()
        XCTAssertFalse(purchase.waitForExistence(timeout: 2))

        // Opened for the 30-day range: that row is the one picked out.
        app = launch(["-paywall", "history"])
        purchase = app.buttons["purchase"]
        XCTAssertTrue(purchase.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["perk-history"].isSelected)
        XCTAssertFalse(app.descendants(matching: .any)["perk-projects"].exists)
        attach(app, name: "paywall-history")
    }

    func testPaywallEntrancesAndLanguages() throws {
        let session = try startFreeStoreKitSession()
        defer { session.clearTransactions() }
        for (language, reason) in [("de", "projects"), ("ar", "ask"), ("zh-Hans", "tasks"), ("zh-Hans", "widgets"), ("zh-Hans", "cat")] {
            let app = makeApp(["-resetState", "-demo", "-paywall", reason], language: language)
            app.launch()
            let button = app.buttons["purchase"]
            XCTAssertTrue(button.waitForExistence(timeout: 8))
            XCTAssertTrue(waitUntil(10) { button.isEnabled })
            XCTAssertTrue(app.descendants(matching: .any)["perk-\(reason)"].isSelected)
            XCTAssertTrue(app.buttons["plan-ai.snuffle.pro.yearly"].isSelected)
            attach(app, name: "paywall-\(reason)-\(language)")
            if !button.isHittable { app.swipeUp() }
            XCTAssertTrue(button.isHittable)
            app.terminate()
        }
    }

    func testSubscriberManagesExistingPlan() async throws {
        #if targetEnvironment(simulator)
        let os = ProcessInfo.processInfo.operatingSystemVersion
        try XCTSkipIf(os.majorVersion == 26 && os.minorVersion == 5,
                      "StoreKitTest fails on the iOS 26.5 simulator (SKInternalErrorDomain 3); run on iOS 18 or 26.6+.")
        #endif
        let session = try SKTestSession(configurationFileNamed: "Products")
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
        _ = try await session.buyProduct(identifier: "ai.snuffle.pro.monthly", options: [])

        let app = launch()
        homeMenu(app, "settings")
        XCTAssertTrue(app.staticTexts["按月订阅中"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["settingsManageSubscription"].exists, "manage subscription lives inside the paywall")
        app.buttons["upgradePro"].tap()

        XCTAssertTrue(app.buttons["manageSubscription"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["purchase"].exists)
        XCTAssertFalse(app.buttons["plan-ai.snuffle.pro.lifetime"].exists)
        XCTAssertFalse(app.buttons["plan-ai.snuffle.pro.monthly"].isEnabled)
        XCTAssertFalse(app.buttons["restorePurchases"].exists)
        attach(app, name: "paywall-subscriber")
    }

    /// The App Store key page leads with the prompt for an agent on the computer; the QR code link it ends with
    /// hands the key straight to the page. The key is made up, so Apple refuses it: the page shows it took the key.
    func testAgentKeyLinkReachesTheKeyPage() throws {
        let app = makeApp(["-resetState"])
        app.launch()
        app.buttons["startConnecting"].tap()
        app.buttons["connect-appStore"].tap()
        app.buttons["ascUseKey"].tap()
        attach(app, name: "asc-import")
        app.buttons["sourceKeyHelp"].tap()
        app.buttons["ascAgent"].tap()
        let copy = app.buttons["ascCopyPrompt"]
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["ascSharePrompt"].exists)
        copy.tap()
        let copied = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == '已复制'"), object: copy)
        XCTAssertEqual(XCTWaiter.wait(for: [copied], timeout: 8), .completed, copy.label)
        attach(app, name: "asc-agent-prompt")

        let body = P256.Signing.PrivateKey().pemRepresentation.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
        app.open(URL(string: "snuffle://asc-key?id=ABC123DEFG&p8=\(body.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)")!)
        let file = app.buttons["ascChooseFile"]
        let took = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'ABC123DEFG'"), object: file)
        XCTAssertEqual(XCTWaiter.wait(for: [took], timeout: 20), .completed, file.label)
        XCTAssertFalse(copy.exists, "the prompt steps aside once a key is in")
        attach(app, name: "asc-agent-key-taken")
    }

    /// Imports a real App Store Connect key through the UI, picks an app and refreshes. Runs only when
    /// `TEST_RUNNER_SNUFFLE_LIVE_ASC_*` variables are passed to xcodebuild; values are typed, never logged.
    func testLiveAppStoreKeyImport() throws {
        let env = ProcessInfo.processInfo.environment
        guard let pem = env["SNUFFLE_LIVE_ASC_PEM"], let issuer = env["SNUFFLE_LIVE_ASC_ISSUER"], let keyId = env["SNUFFLE_LIVE_ASC_KEY_ID"],
              let appName = env["SNUFFLE_LIVE_ASC_APP"] else {
            throw XCTSkip("No live App Store Connect key in the environment")
        }
        let app = makeApp(["-resetState"])
        app.launch()
        app.buttons["startConnecting"].tap()
        app.buttons["connect-appStore"].tap()
        // The page starts by searching the public App Store; this key is a team key: switch to the team-key form.
        app.buttons["ascUseKey"].tap()
        app.segmentedControls.buttons["团队密钥"].tap()
        app.buttons["ascPasteFile"].tap()

        let keyField = app.textFields["ascKeyId"]
        XCTAssertTrue(keyField.waitForExistence(timeout: 5))
        keyField.tap()
        keyField.typeText(keyId)
        let issuerField = app.textFields["ascIssuerId"]
        issuerField.tap()
        issuerField.typeText(issuer)
        let pemField = app.secureTextFields["ascPem"]
        pemField.tap()
        UIPasteboard.general.string = pem
        pemField.press(forDuration: 1.2)
        let paste = app.menuItems["粘贴"].exists ? app.menuItems["粘贴"] : app.menuItems["Paste"]
        if paste.waitForExistence(timeout: 3) { paste.tap() } else { pemField.typeText(pem) }
        if app.buttons["允许粘贴"].waitForExistence(timeout: 2) { app.buttons["允许粘贴"].tap() }

        attach(app, name: "live-asc-filled")
        app.buttons["导入并读取 App 列表"].tap()
        let appRow = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", appName)).firstMatch
        let listed = appRow.waitForExistence(timeout: 20)
        attach(app, name: "live-asc-apps")
        XCTAssertTrue(listed, "app list did not load")
        appRow.tap()

        // Right after linking: the reviews waiting for a reply, then the summary with today's card.
        XCTAssertTrue(app.staticTexts["App Store 连上了"].waitForExistence(timeout: 10))
        attach(app, name: "live-asc-done")
        app.buttons["continue"].tap()
        XCTAssertTrue(app.buttons["finishProject"].waitForExistence(timeout: 5))
        attach(app, name: "live-asc-connected")
        app.buttons["finishProject"].tap()

        // A store-only project shows reviews to answer as its big number, described underneath.
        let caption = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '条评论待回复'")).firstMatch
        XCTAssertTrue(caption.waitForExistence(timeout: 30), "refresh did not show reviews")
        let finished = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label BEGINSWITH '刚刚'"), object: refreshStatus(app))
        XCTAssertEqual(XCTWaiter.wait(for: [finished], timeout: 30), .completed)
        attach(app, name: "live-asc-home")
        app.buttons["tab-store"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'reply-'")).firstMatch.waitForExistence(timeout: 5))
        attach(app, name: "live-asc-reviews")
    }

    /// The connect flow and the project and settings pages, without signing in anywhere.
    /// Optional real Stripe sandbox fixture, placed locally in the UI runner's tmp directory.
    func testStripeSandboxOnboarding() throws {
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent("snuffle-stripe-sandbox")
        guard let key = try? String(contentsOf: fixture, encoding: .utf8), key.hasPrefix("rkcs_test_") || key.hasPrefix("rk_test_") else {
            throw XCTSkip("Requires the Stripe smoke-test sandbox.")
        }
        try FileManager.default.removeItem(at: fixture)
        let app = makeApp(["-resetState"])
        app.launch()
        app.buttons["startConnecting"].tap()
        app.buttons["connect-stripe"].tap()
        let field = app.secureTextFields["stripeKey"]
        if !field.waitForExistence(timeout: 12) { app.buttons["stripeUseKey"].tap() }
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText(key + "\n")
        let finish = app.buttons["finishProject"]
        XCTAssertTrue(finish.waitForExistence(timeout: 30))
        finish.tap()
        XCTAssertTrue(finish.waitForNonExistence(timeout: 10))
        let money = app.buttons["tab-money"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: money)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed)
        money.tap()
        let order = app.buttons.matching(identifier: "order").firstMatch
        XCTAssertTrue(order.waitForExistence(timeout: 30))
        XCTAssertEqual(app.buttons.matching(identifier: "order").count, 2)
        attach(app, name: "stripe-sandbox-revenue")
        order.tap()
        XCTAssertTrue(app.buttons["关闭"].waitForExistence(timeout: 5))
    }

    func testStripeOffersAuthorizationAndKey() {
        let app = makeApp(["-resetState"])
        app.launchEnvironment["SNUFFLE_STRIPE_SANDBOX_LINK"] = "https://marketplace.stripe.com/oauth/v2/authorize?client_id=fixture"
        app.launch()
        app.buttons["startConnecting"].tap()
        app.buttons["connect-stripe"].tap()
        XCTAssertTrue(app.buttons["stripeSignIn"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.secureTextFields["stripeKey"].exists)
        attach(app, name: "stripe-connection")
        app.buttons["sourcePermissions"].tap()
        XCTAssertTrue(app.staticTexts["权限与隐私"].waitForExistence(timeout: 5))
        app.buttons["返回"].firstMatch.tap()
        app.buttons["stripeUseKey"].tap()
        XCTAssertTrue(app.secureTextFields["stripeKey"].waitForExistence(timeout: 5))
        attach(app, name: "stripe-key")
        app.buttons["返回"].tap()
        XCTAssertTrue(app.buttons["stripeSignIn"].waitForExistence(timeout: 5))
    }

    func testNewProjectConnectorEntries() {
        let app = makeApp(["-resetState"])
        app.launch()
        app.buttons["startConnecting"].tap()
        XCTAssertTrue(app.buttons["posthogSignIn"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["startDemo"].exists)
        // With no projects yet, 添加 starts a new one.
        XCTAssertTrue(app.staticTexts["添加"].exists)
        XCTAssertFalse(app.staticTexts["reconnectProject"].exists)
        attach(app, name: "connect-start")
        app.buttons["connect-stripe"].tap()
        XCTAssertTrue(app.staticTexts["连接 Stripe"].waitForExistence(timeout: 5))
        if !app.secureTextFields["stripeKey"].waitForExistence(timeout: 12) {
            app.buttons["stripeUseKey"].tap()
            XCTAssertTrue(app.secureTextFields["stripeKey"].waitForExistence(timeout: 5))
            app.buttons["返回"].tap()
        }
        XCTAssertFalse(app.buttons["连接"].exists)
        app.buttons["返回"].tap()
        app.buttons["connect-github"].tap()
        XCTAssertTrue(app.staticTexts["读产品代码，跟进 PR、issue"].waitForExistence(timeout: 5))
        attach(app, name: "connect-github")
        app.buttons["返回"].tap()
        app.buttons["connect-googlePlay"].tap()
        XCTAssertTrue(app.staticTexts["连接 Google Play"].waitForExistence(timeout: 5))
        attach(app, name: "connect-google")
        app.buttons["返回"].tap()
        app.buttons["connect-revenueCat"].tap()
        XCTAssertTrue(app.staticTexts["连接 RevenueCat"].waitForExistence(timeout: 5))
        attach(app, name: "connect-revenuecat")
        app.buttons["返回"].tap()
        app.buttons["connect-appStore"].tap()
        XCTAssertTrue(app.staticTexts["连接 App Store"].waitForExistence(timeout: 5))
        attach(app, name: "connect-appstore")
        app.buttons["ascFindApp"].tap()
        XCTAssertTrue(app.textFields["ascSearch"].waitForExistence(timeout: 5))
        app.buttons["返回"].tap()
        app.buttons["ascUseKey"].tap()
        app.segmentedControls.buttons["团队密钥"].tap()
        app.buttons["ascPasteFile"].tap()
        XCTAssertTrue(app.textFields["ascIssuerId"].waitForExistence(timeout: 5))
        app.buttons["返回"].tap()
        app.buttons["返回"].tap()
        app.buttons["返回"].tap()
        app.buttons["startDemo"].tap()
        XCTAssertTrue(app.staticTexts["总览"].waitForExistence(timeout: 5))
    }

    func testPostHogReconnectProjectAndAccount() {
        for language in ["zh-Hans", "de", "ar"] {
            let app = makeApp(["-resetState", "-sampleWorkspace", "-samplePostHogReconnect"], language: language)
            app.launch()
            app.buttons["noticeAction"].tap()
            let name = app.staticTexts["reconnectProject"]
            XCTAssertTrue(name.waitForExistence(timeout: 5))
            XCTAssertEqual(name.label, "Lumen Notes")
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "studio@example.com")).firstMatch.exists)
            for control in ["posthogSignIn", "posthogRegion", "sourcePermissions", "connectionBack"] {
                let button = app.buttons[control]
                XCTAssertTrue(button.isHittable && app.frame.contains(button.frame), "\(language) \(control)")
            }
            attach(app, name: "posthog-reconnect-\(language)")
            if language == "zh-Hans" {
                app.buttons["使用密钥连接"].tap()
                XCTAssertTrue(app.secureTextFields["posthogKey"].waitForExistence(timeout: 5))
                app.buttons["connectionBack"].tap()
                XCTAssertTrue(app.buttons["posthogSignIn"].waitForExistence(timeout: 5))
            }
            app.terminate()
        }
    }

    func testConnectFlowAndManagementPages() {
        let app = makeApp(["-resetState", "-sampleWorkspace"])
        app.launch()
        // The + connects services to a project: pick one, open a connected service, connect a missing one.
        homeMenu(app, "homeAddProject")
        let target = app.buttons["target-Pocket Ferry"]
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["targetNew"].exists)
        target.tap()
        app.buttons["source-github"].tap()
        XCTAssertTrue(app.buttons["disconnectSource"].waitForExistence(timeout: 5))
        attach(app, name: "add-source-page")
        app.buttons["返回"].tap()
        app.buttons["addSource-linear"].tap()
        XCTAssertTrue(app.staticTexts["连接 Linear"].waitForExistence(timeout: 5))
        attach(app, name: "connect-linear")
        app.buttons["返回"].tap()
        app.buttons["source-posthog"].tap()
        let change = app.buttons.matching(identifier: "sourceChange").matching(NSPredicate(format: "label == %@", "换一个")).firstMatch
        XCTAssertTrue(change.waitForExistence(timeout: 5))
        change.tap()
        XCTAssertTrue(app.buttons["posthogSignIn"].waitForExistence(timeout: 5))
        attach(app, name: "connect-posthog")
        app.buttons["使用密钥连接"].tap()
        XCTAssertTrue(app.secureTextFields["posthogKey"].waitForExistence(timeout: 5))
        app.buttons["返回"].tap()
        app.buttons["返回"].tap()
        app.buttons["返回"].tap()
        attach(app, name: "add-hub")
        app.buttons["关闭"].tap()

        homeMenu(app, "settings")
        XCTAssertTrue(app.buttons["upgradePro"].waitForExistence(timeout: 5))
        attach(app, name: "settings")
        // The sample projects have no accounts on this phone: no empty accounts page to open.
        XCTAssertFalse(app.buttons["connections"].exists)
        app.buttons["settingsProjects"].tap()
        let row = app.buttons["projectRow-Lumen Notes"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        attach(app, name: "projects")
        row.tap()
        // Everything to change sits in one menu; sources missing from the project are connected on the page itself.
        XCTAssertTrue(app.buttons["addSource-revenueCat"].waitForExistence(timeout: 5))
        app.buttons["projectMenu"].tap()
        XCTAssertTrue(app.buttons["编辑卡片"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["口径"].exists)
        attach(app, name: "project-menu")
        app.buttons["项目设置"].tap()
        let iconButton = app.buttons["projectIcon"]
        XCTAssertTrue(iconButton.waitForExistence(timeout: 5))
        attach(app, name: "editor")
        iconButton.tap()
        XCTAssertTrue(app.buttons["从相册选"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["同步 App Store 图标"].exists)
        XCTAssertTrue(app.buttons["同步 Google Play 图标"].exists)
        attach(app, name: "editor-icon-menu")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.9)).tap()
        app.swipeUp()
        attach(app, name: "editor-metrics")
    }

    /// The project page lists the PostHog dashboards as chips: the main one, then those pinned there. A large one opens
    /// in 速览 with its text cards as headings; 全部 lists every dashboard, and a star adds one to the chips.
    func testDashboardChipsAndAllBoards() {
        let app = makeApp(["-resetState", "-sampleWorkspace"])
        app.launch()
        projectHeader(app).tap()
        let web = app.buttons["boardChip-103"]
        XCTAssertTrue(web.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["boardChip-101"].exists, "the main dashboard comes first")
        XCTAssertEqual(web.label, "Web", "the project's name is left off")
        XCTAssertFalse(app.buttons["boardChip-104"].exists, "a dashboard neither main nor pinned waits in 全部")

        web.tap()
        let views = app.segmentedControls["boardView"]
        XCTAssertTrue(views.waitForExistence(timeout: 10))
        XCTAssertTrue(views.buttons["速览"].isSelected, "a dashboard of 22 charts opens in 速览")
        XCTAssertTrue(app.staticTexts["Pages"].waitForExistence(timeout: 5), "a text card is a heading")
        XCTAssertTrue(app.staticTexts["Signups today"].exists, "the names' shared start is left off")
        attach(app, name: "dashboard-skim")
        views.buttons["图表"].tap()
        XCTAssertTrue(app.staticTexts["Pages"].waitForExistence(timeout: 5), "a text card is a heading among the charts too")
        attach(app, name: "dashboard-charts")

        web.swipeLeft()
        let all = app.buttons["boardChip-all"]
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        all.tap()
        let star = app.buttons["star-104"]
        XCTAssertTrue(star.waitForExistence(timeout: 10))
        XCTAssertEqual(star.label, "加入常看")
        XCTAssertFalse(app.buttons["board-106"].exists, "dashboards PostHog made itself are folded away")
        attach(app, name: "dashboard-all")
        star.tap()
        XCTAssertEqual(star.label, "移出常看")
        app.buttons["board-104"].tap()
        let onboarding = app.buttons["boardChip-104"]
        XCTAssertTrue(onboarding.waitForExistence(timeout: 10), "a starred dashboard joins the chips")
        XCTAssertTrue(onboarding.isSelected, "and opens")
    }

    /// Scroll past charts of different heights while their cached results refresh on first appearance.
    func testScrollToRetentionOnARefreshingDashboard() async throws {
        let app = makeApp(["-resetState", "-sampleWorkspace"])
        app.launch()
        projectHeader(app).tap()
        let board = app.buttons["boardChip-101"]
        XCTAssertTrue(board.waitForExistence(timeout: 10))
        board.tap()
        XCTAssertTrue(app.buttons["chartMenu-1011"].waitForExistence(timeout: 10))

        let retention = app.buttons["chartMenu-10103"]
        let title = app.staticTexts["Weekly retention"]
        let top = app.frame.minY + app.frame.height * 0.15
        // Stop on the title, which exists even while the lazy chart is still loading its menu.
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.065, dy: 0.73))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.065, dy: 0.57))
        for _ in 0..<18 {
            if title.exists, (top..<app.frame.midY).contains(title.frame.midY) { break }
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        attach(app, name: "retention-after-scroll")
        XCTAssertTrue(retention.waitForExistence(timeout: 10))
        let y = retention.frame.midY
        XCTAssertTrue((top..<app.frame.midY).contains(y), "bring the retention grid on screen with its title")
        for _ in 0..<4 {
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertEqual(retention.frame.midY, y, accuracy: 1, "the chart stays in place after scrolling stops")
        }
        retention.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["问问这张图"].waitForExistence(timeout: 5))
    }

    /// A cohort table written in HogQL draws as retention: the curve with its readout, and the shaded grid. Touching
    /// the curve moves the readout to that period.
    func testHogQLRetentionDrawsACurveAndAGrid() { checkRetention("zh-Hans", average: "平均", latest: "最新一批") }
    func testHogQLRetentionDrawsACurveAndAGrid_de() { checkRetention("de", average: "Mittel", latest: nil) }
    func testHogQLRetentionDrawsACurveAndAGrid_ar() { checkRetention("ar", average: nil, latest: nil) }

    private func checkRetention(_ language: String, average: String?, latest: String?) {
        let app = makeApp(["-resetState", "-sampleWorkspace"], language: language)
        app.launch()
        projectHeader(app).tap()
        let board = app.buttons["boardChip-101"]
        XCTAssertTrue(board.waitForExistence(timeout: 10))
        board.tap()
        XCTAssertTrue(app.buttons["chartMenu-1011"].waitForExistence(timeout: 10))

        let title = app.staticTexts["7-day retention: new users"]
        let top = app.frame.minY + app.frame.height * 0.12
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.065, dy: 0.8))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.065, dy: 0.55))
        for _ in 0..<30 {
            if title.exists, (top..<app.frame.midY).contains(title.frame.midY) { break }
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let readout = app.descendants(matching: .any).matching(identifier: "retentionReadout-10112").firstMatch
        XCTAssertTrue(readout.waitForExistence(timeout: 10), "the readout over the curve")
        if let average { XCTAssertTrue(readout.label.contains(average), readout.label) }
        if let latest { XCTAssertTrue(readout.label.contains(latest), readout.label) }
        let before = readout.label
        let grid = app.descendants(matching: .any).matching(identifier: "retentionGrid-10112").firstMatch
        XCTAssertTrue(grid.exists, "the grid under the curve")
        attach(app, name: "hogql-retention-\(language)")

        // The far right of the curve is its last period.
        let curve = app.descendants(matching: .any).matching(identifier: "retentionCurve-10112").firstMatch
        XCTAssertTrue(curve.exists)
        curve.coordinate(withNormalizedOffset: CGVector(dx: language == "ar" ? 0.12 : 0.92, dy: 0.5)).tap()
        let moved = NSPredicate(format: "label != %@", before)
        XCTAssertEqual(XCTWaiter().wait(for: [expectation(for: moved, evaluatedWith: readout)], timeout: 5), .completed, "the readout follows the touch")
        attach(app, name: "hogql-retention-\(language)-selected")
    }

    /// A dashboard chart onto the card: one of its numbers, renamed, as a small number; then as the days of a surface
    /// row, which the surface's page switches back to Snuffle's own.
    func testPinAChartToTheCard() {
        let app = makeApp(["-resetState", "-sampleWorkspace"])
        app.launch()
        projectHeader(app).tap()
        let main = app.buttons["boardChip-101"]
        XCTAssertTrue(main.waitForExistence(timeout: 10))
        main.tap()
        let chart = app.buttons["chartMenu-1011"]
        XCTAssertTrue(chart.waitForExistence(timeout: 10))

        chart.tap()
        app.buttons["放到总览"].tap()
        let name = app.textFields["pinName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["pick-latest"].isSelected)
        XCTAssertTrue(app.buttons["pick-previous"].exists)
        XCTAssertFalse(app.buttons["pick-total"].exists, "people on several days are not added up")
        attach(app, name: "pin-number")
        name.tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 40) + "Daily active")
        app.buttons["pinChart"].tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 5))

        app.buttons["返回"].firstMatch.tap()
        let card = app.buttons["card-Lumen Notes"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        expectation(for: NSPredicate(format: "label CONTAINS 'Daily active'"), evaluatedWith: card)
        waitForExpectations(timeout: 10)
        attach(app, name: "pin-card")

        projectHeader(app).tap()
        XCTAssertTrue(chart.waitForExistence(timeout: 10))
        chart.tap()
        app.buttons["放到总览"].tap()
        let place = app.buttons["pinPlace"]
        XCTAssertTrue(place.waitForExistence(timeout: 5))
        place.tap()
        let ios = app.buttons["iOS 这一端"]
        XCTAssertTrue(ios.waitForExistence(timeout: 5))
        ios.tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 5), "a surface keeps its own name")
        attach(app, name: "pin-surface")
        app.buttons["pinChart"].tap()
        XCTAssertTrue(place.waitForNonExistence(timeout: 5))

        app.buttons["projectMenu"].tap()
        app.buttons["editCounting"].tap()
        let row = app.buttons["surface-ios"]
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let board = app.buttons["surfaceBoard"]
        XCTAssertTrue(board.waitForExistence(timeout: 5))
        XCTAssertTrue(board.isSelected)
        attach(app, name: "surface-board")
        app.buttons["surfaceAuto"].tap()
        XCTAssertTrue(app.buttons["surfaceAuto"].isSelected)
    }

    /// Reordering opens Projects from the card menu, where a drag changes the Overview order.
    func testHomeCardReorderMenu() {
        let app = checkHomeCardReorderMenu(language: "zh-Hans", reorder: "调整顺序", removed: ["向上移动", "向下移动"])
        let first = app.buttons["projectRow-Lumen Notes"]
        let second = app.buttons["projectRow-Pocket Ferry"]
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        XCTAssertLessThan(first.frame.minY, second.frame.minY)
        first.press(forDuration: 1, thenDragTo: second, withVelocity: .slow, thenHoldForDuration: 0.6)
        XCTAssertGreaterThan(first.frame.minY, second.frame.minY)

        app.buttons["返回"].tap()
        app.buttons["完成"].tap()
        let firstCard = app.buttons["card-Lumen Notes"]
        let secondCard = app.buttons["card-Pocket Ferry"]
        XCTAssertTrue(secondCard.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(firstCard.frame.minY, secondCard.frame.minY)
    }

    func testHomeCardReorderMenuGerman() {
        checkHomeCardReorderMenu(language: "de", reorder: "Neu anordnen", removed: ["Nach oben", "Nach unten"])
    }

    func testHomeCardReorderMenuArabic() {
        checkHomeCardReorderMenu(language: "ar", reorder: "إعادة الترتيب", removed: ["نقل لأعلى", "نقل لأسفل"])
    }

    @discardableResult
    private func checkHomeCardReorderMenu(language: String, reorder: String, removed: [String]) -> XCUIApplication {
        let app = makeApp(["-resetState", "-sampleWorkspace"], language: language)
        app.launch()
        projectHeader(app).press(forDuration: 1.2)
        let action = app.buttons[reorder]
        XCTAssertTrue(action.waitForExistence(timeout: 5))
        for label in removed {
            XCTAssertFalse(app.buttons[label].exists, label)
        }
        attach(app, name: "home-card-menu-\(language)")
        action.tap()
        XCTAssertTrue(app.buttons["projectRow-Lumen Notes"].waitForExistence(timeout: 5))
        return app
    }

    /// Holding a number drags it: onto another number the two trade places, onto "再加一行数" it starts a second row,
    /// and the home card keeps both rows.
    func testCardNumbersDragAcrossRows() {
        let app = makeApp(["-resetState", "-sampleWorkspace"])
        app.launch()
        projectHeader(app).press(forDuration: 1.2)
        app.buttons["编辑卡片"].tap()
        XCTAssertTrue(app.buttons["saveCard"].waitForExistence(timeout: 5))
        let big = app.buttons["slot-big-0"]
        // The single total can fit beside its title, with the number read first.
        let initial = big.label
        XCTAssertTrue(initial.split { $0.isPunctuation || $0.isWhitespace }.contains("累计用户"), initial)
        XCTAssertTrue(initial.contains(where: \.isNumber), initial)
        attach(app, name: "card-editor-start")

        app.buttons["slot-0-2"].press(forDuration: 1, thenDragTo: big, withVelocity: .slow, thenHoldForDuration: 0.6)
        XCTAssertTrue(big.label.hasPrefix("收入"), big.label)
        XCTAssertTrue(app.buttons["slot-0-2"].label.hasPrefix("累计用户"), app.buttons["slot-0-2"].label)
        // Nothing stays lifted once the number is dropped.
        XCTAssertTrue(app.buttons["移除"].waitForExistence(timeout: 2))

        app.buttons["slot-0-0"].press(forDuration: 1, thenDragTo: app.buttons["addRow"], withVelocity: .slow, thenHoldForDuration: 0.6)
        let second = app.buttons["slot-1-0"]
        XCTAssertTrue(second.waitForExistence(timeout: 2))
        XCTAssertTrue(second.label.hasPrefix("今日活跃"), second.label)
        XCTAssertFalse(app.buttons["addRow"].exists, "two rows are the most")
        XCTAssertTrue(app.buttons["移除"].waitForExistence(timeout: 2))
        let openings = app.buttons.matching(identifier: "addNumber").allElementsBoundByIndex
        XCTAssertEqual(openings.count, 2)
        XCTAssertTrue(openings.contains { abs($0.frame.minY - second.frame.minY) < 1 && abs($0.frame.height - second.frame.height) < 1 })
        attach(app, name: "card-editor-two-rows")

        app.buttons["saveCard"].tap()
        let card = app.buttons["card-Lumen Notes"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(card.label.contains("今日活跃"), card.label)
        attach(app, name: "home-two-rows")
    }

    /// The card editor, outside demo mode (its projects are fixed): a number counted on one surface, named in the
    /// library; the big number renamed on the card; website visitors counted as users from their row; and the counting
    /// page from the card, whose new rule reads the project again quietly once the card is saved.
    func testCardEditorAndCounting() {
        let app = makeApp(["-resetState", "-sampleWorkspace"])
        app.launch()
        // Read once, so the card knows which surfaces people used and gives them rows.
        refresh(app)
        projectHeader(app).press(forDuration: 1.2)
        app.buttons["编辑卡片"].tap()
        XCTAssertTrue(app.buttons["saveCard"].waitForExistence(timeout: 5))
        // Two big numbers: the first small one moves up, which frees a slot.
        app.buttons["两个大数"].tap()
        let opening = app.buttons["addNumber"]
        XCTAssertTrue(opening.waitForExistence(timeout: 5))
        let neighbor = app.buttons["slot-0-1"]
        XCTAssertEqual(opening.frame.minY, neighbor.frame.minY, accuracy: 1)
        XCTAssertEqual(opening.frame.height, neighbor.frame.height, accuracy: 1)
        XCTAssertEqual(opening.frame.width, neighbor.frame.width, accuracy: 1)
        opening.tap()
        XCTAssertTrue(app.staticTexts["加一个数"].waitForExistence(timeout: 5))
        attach(app, name: "metric-library")
        // One surface's number, named before it goes on the card.
        app.buttons["scope-visitors"].tap()
        let visitorsWeek = app.buttons["metric-surface:week:visitors"]
        XCTAssertTrue(visitorsWeek.waitForExistence(timeout: 5))
        visitorsWeek.tap()
        let name = app.textFields["libraryName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        // Return puts the keyboard away first: a test's tap while it goes down lands where the button was.
        name.typeText("访客 7 日\n")
        attach(app, name: "metric-library-scope")
        app.buttons["placeNumber"].tap()
        let placed = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '访客 7 日'")).firstMatch
        XCTAssertTrue(placed.waitForExistence(timeout: 5))

        // The big number renamed on the card.
        app.buttons["slot-big-0"].tap()
        let numberName = app.textFields["numberName"]
        XCTAssertTrue(numberName.waitForExistence(timeout: 5))
        numberName.tap()
        // The field starts from the number's name: clear it, then type the new one.
        let current = numberName.value as? String ?? ""
        numberName.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count) + "累计读者\n")
        attach(app, name: "number-sheet")
        app.buttons["numberDone"].tap()
        XCTAssertTrue(numberName.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["slot-big-0"].label.hasPrefix("累计读者"), app.buttons["slot-big-0"].label)

        // Web identity is an event property. A person can appear in both rows.
        XCTAssertTrue(app.buttons["row-web"].label.contains("网页 · 已识别"))
        // Website visitors, watched alone, counted as users from their row.
        let visitors = app.buttons["row-visitors"]
        XCTAssertTrue(visitors.waitForExistence(timeout: 5))
        XCTAssertTrue(visitors.label.contains("网页 · 匿名访问"))
        visitors.tap()
        let role = app.buttons["surfaceDone"]
        XCTAssertTrue(role.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["同一个人先匿名浏览，随后被网站识别（例如登录后），两行都会计入。"].exists)
        app.buttons["用户"].firstMatch.tap()
        XCTAssertTrue(app.buttons["用户"].firstMatch.isSelected)
        attach(app, name: "surface-sheet")
        role.tap()
        XCTAssertTrue(role.waitForNonExistence(timeout: 5))

        // A project that identifies at sign-in can give the web row its own name.
        let web = app.buttons["row-web"]
        web.tap()
        let webName = app.textFields["surfaceName"]
        XCTAssertTrue(webName.waitForExistence(timeout: 5))
        webName.tap()
        let defaultName = webName.value as? String ?? ""
        webName.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: defaultName.count) + "网页 · 已登录\n")
        role.tap()
        XCTAssertTrue(role.waitForNonExistence(timeout: 5))
        XCTAssertTrue(web.label.contains("网页 · 已登录"))

        // The counting page from the card.
        app.buttons["counting"].tap()
        XCTAssertTrue(app.buttons["readDashboard"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["activityEvent"].exists)
        attach(app, name: "counting")
        app.buttons["addCondition"].tap()
        let condition = app.textViews["conditionField"].exists ? app.textViews["conditionField"] : app.textFields["conditionField"]
        XCTAssertTrue(condition.waitForExistence(timeout: 5))
        condition.tap()
        condition.typeText("properties.app_environment = 'release'")
        app.buttons["试一下"].tap()
        let add = app.buttons["加上"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertTrue(NSPredicate(format: "isEnabled == true").evaluate(with: add) || XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: add)], timeout: 5) == .completed)
        add.tap()
        app.buttons["countingDone"].tap()
        attach(app, name: "card-editor")
        app.buttons["saveCard"].tap()
        let card = app.buttons["card-Lumen Notes"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        XCTAssertTrue(card.label.contains("访客 7 日"), card.label)
        XCTAssertTrue(card.label.contains("累计读者"), card.label)
        // The project is read again quietly: only the person starts a refresh, so no second one is counted.
        let status = refreshStatus(app)
        let counted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS '第 2 次'"), object: status)
        XCTAssertEqual(XCTWaiter.wait(for: [counted], timeout: 5), .timedOut, "saving the card started a refresh: \(status.label)")
        attach(app, name: "home-customized")
    }

    /// Overview traffic curve switches metrics, time ranges and surface filters in place without navigating away,
    /// and gates 30d behind Pro for non-Pro workspaces.
    func testOverviewTrafficCurveSwitching() throws {
        let session = try startFreeStoreKitSession()
        defer { session.clearTransactions() }
        let app = makeApp(["-resetState", "-sampleWorkspace"])
        app.launch()
        refresh(app)

        let presentation = app.buttons["surfaceLayout"].firstMatch
        XCTAssertTrue(presentation.waitForExistence(timeout: 5))
        attach(app, name: "overview-platform-cards")
        let pv = app.buttons["trafficMetric-pv"].firstMatch
        XCTAssertTrue(pv.waitForExistence(timeout: 5))
        pv.tap()
        XCTAssertTrue(app.staticTexts["总览"].exists, "tapping visits must stay on Home")
        XCTAssertTrue(pv.isSelected)

        let range24h = app.buttons["trafficRange-24h"].firstMatch
        range24h.tap()
        XCTAssertTrue(app.staticTexts["总览"].exists, "tapping 24h must stay on Home")
        XCTAssertTrue(range24h.isSelected)

        let range7d = app.buttons["trafficRange-7d"].firstMatch
        range7d.tap()
        XCTAssertTrue(range7d.isSelected)

        // A proactive nudge can cover the surface rows after the test workspace refreshes.
        let dismissNudge = app.buttons["catNudgeDismiss"]
        if dismissNudge.exists {
            dismissNudge.tap()
            XCTAssertTrue(dismissNudge.waitForNonExistence(timeout: 5))
        }
        presentation.tap()
        XCTAssertEqual(presentation.value as? String, "列表")
        XCTAssertTrue(range7d.isSelected)
        XCTAssertTrue(pv.isSelected)
        attach(app, name: "overview-platform-list")
        let visitors = app.buttons["trafficSurface-visitors"].firstMatch
        XCTAssertTrue(visitors.waitForExistence(timeout: 5))
        visitors.tap()
        XCTAssertTrue(app.staticTexts["总览"].exists, "tapping a surface row must focus curve in place")
        let clear = app.buttons["clearSurfaceFilter"].firstMatch
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        attach(app, name: "home-traffic-surface-filtered")
        presentation.tap()
        XCTAssertEqual(presentation.value as? String, "卡片")
        XCTAssertTrue(clear.exists)
        clear.tap()
        XCTAssertTrue(clear.waitForNonExistence(timeout: 5))

        // Non-Pro workspace: 30d opens the Pro paywall.
        let range30d = app.buttons["trafficRange-30d"].firstMatch
        let locked = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'Pro'"), object: range30d)
        XCTAssertEqual(XCTWaiter.wait(for: [locked], timeout: 5), .completed, "30d should be gated for non-Pro: \(range30d.label)")
        range30d.tap()
        XCTAssertTrue(app.buttons["closePaywall"].waitForExistence(timeout: 5))
        app.buttons["closePaywall"].tap()
        XCTAssertTrue(app.staticTexts["总览"].waitForExistence(timeout: 5))
    }

    /// Tapping anywhere on a locked project card opens the paywall rather than navigating into the project detail.
    func testLockedProjectCardOpensPaywallFromAnywhere() {
        let app = makeApp(["-resetState", "-sampleWorkspace"])
        app.launch()
        let card = app.buttons["card-Quiet Atlas"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        for _ in 0..<6 {
            if card.frame.maxY < app.buttons["tab-today"].frame.minY && card.frame.minY > 120 { break }
            app.swipeUp(velocity: .fast)
        }
        XCTAssertLessThan(card.frame.maxY, app.buttons["tab-today"].frame.minY)

        for offset in [CGVector(dx: 0.25, dy: 0.15), CGVector(dx: 0.5, dy: 0.5), CGVector(dx: 0.75, dy: 0.85)] {
            card.coordinate(withNormalizedOffset: offset).tap()
            let close = app.buttons["closePaywall"]
            XCTAssertTrue(close.waitForExistence(timeout: 5), "tapping locked card at \(offset) should open paywall")
            close.tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["总览"].exists, "closing paywall should remain on overview, not project detail")
        }
    }

    /// A number a connector reads (Google Play's crash rate) is offered on its shelf with its value, and the card
    /// shows it once placed: read through the connection once, not by the project's own read.
    func testConnectorNumberGoesOnTheCard() {
        let app = makeApp(["-resetState", "-sampleWorkspace"])
        app.launch()
        refresh(app)
        let card = app.buttons["card-Quiet Atlas"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.press(forDuration: 1.2)
        app.buttons["编辑卡片"].tap()
        XCTAssertTrue(app.buttons["saveCard"].waitForExistence(timeout: 5))
        // Two big numbers free a slot for it.
        app.buttons["两个大数"].tap()
        let opening = app.buttons["addNumber"]
        XCTAssertTrue(opening.waitForExistence(timeout: 5))
        opening.tap()
        XCTAssertTrue(app.staticTexts["加一个数"].waitForExistence(timeout: 5))
        // The library's 商店, not the tab bar's under the sheet.
        app.buttons.matching(NSPredicate(format: "label == '商店' AND identifier != 'tab-store'")).firstMatch.tap()
        let crash = app.buttons["metric-crash_rate"]
        XCTAssertTrue(crash.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["metric-anr_rate"].exists)
        XCTAssertTrue(crash.label.contains("1.27%"), crash.label)
        attach(app, name: "store-shelf")
        crash.tap()
        app.buttons["placeNumber"].tap()
        app.buttons["saveCard"].tap()
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        // Saving the layout starts an asynchronous reread. The label can show the slot before its value.
        let updated = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "崩溃率", "1.27%"), object: card)
        XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 10), .completed, card.label)
        attach(app, name: "card-with-crash-rate")
    }

    /// 商店: every project's ratings side by side, one project's two stores with their numbers, a star picked from the
    /// bars, and a store the project is not on offered as a slot.
    func testStoreTab() {
        let app = launch()
        app.buttons["tab-store"].tap()
        let lumen = app.buttons["storeRow-Lumen Notes"]
        XCTAssertTrue(lumen.waitForExistence(timeout: 10))
        attach(app, name: "store-all")
        app.buttons["storeScope-Pocket Ferry"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '2.5.0 审核中'")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["connectSlot-googlePlay"].exists, "a store the project could be on")
        attach(app, name: "store-ferry")
        app.buttons["storeScope-all"].tap()
        app.buttons["storeRow-Quiet Atlas"].tap()
        let picked = app.buttons["storeScope-Quiet Atlas"]
        XCTAssertTrue(picked.waitForExistence(timeout: 5))
        let visibleSelection = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard picked.exists else { return false }
            let frame = picked.frame
            let visible = frame.intersection(app.frame)
            return !visible.isEmpty && visible.width >= frame.width - 2 && visible.height >= frame.height - 2
        }, object: nil)
        let selected = XCTWaiter.wait(for: [visibleSelection], timeout: 5)
        attach(app, name: "store-atlas")
        XCTAssertEqual(selected, .completed, "the picked project's chip scrolls into view")
        XCTAssertTrue(app.buttons["connectSlot-appStore"].waitForExistence(timeout: 5))
        let lumenChip = app.buttons["storeScope-Lumen Notes"]
        for _ in 0..<4 where !lumenChip.exists || !app.frame.contains(lumenChip.frame) { picked.swipeRight() }
        XCTAssertTrue(lumenChip.waitForExistence(timeout: 5))
        lumenChip.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let one = app.buttons.matching(NSPredicate(format: "label == '1 星'")).firstMatch
        XCTAssertTrue(one.waitForExistence(timeout: 5))
        one.tap()
        XCTAssertTrue(app.buttons["storeStarsFilter"].waitForExistence(timeout: 5))
        attach(app, name: "store-lumen-one-star")
        app.buttons["storeRegion"].tap()
        let japan = app.buttons["region-jp"]
        XCTAssertTrue(japan.waitForExistence(timeout: 5), "every region either store rates in")
        XCTAssertTrue(app.buttons["region-in"].exists, "a Google Play country the App Store has no ratings in")
        attach(app, name: "store-regions")
        japan.tap()
        XCTAssertTrue(app.buttons["storeRegion"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["storeRegion"].label.contains("日本"), app.buttons["storeRegion"].label)
        attach(app, name: "store-japan")
    }

    func testReportingLayout_de() { checkReportingLayout("de") }
    func testReportingLayout_ar() { checkReportingLayout("ar") }

    private func checkReportingLayout(_ language: String) {
        let app = makeApp(["-resetState", "-sampleWorkspace", "-forcePro"], language: language)
        app.launch()
        homeMenu(app, "settings")
        tapMenuItem(app, "settingsZone")
        XCTAssertTrue(app.buttons["zone-UTC"].waitForExistence(timeout: 8))
        attach(app, name: "reporting-\(language)")
        app.buttons["zone-UTC"].tap()
        tapMenuItem(app, "settingsProjects")
        tapMenuItem(app, "projectRow-Lumen Notes")
        tapMenuItem(app, "projectMenu")
        tapMenuItem(app, "editCard")
        let first = app.buttons["foldSlot-0"]
        let last = app.buttons["foldSlot-2"]
        XCTAssertTrue(last.waitForExistence(timeout: 6))
        if !last.isHittable { app.swipeUp() }
        XCTAssertEqual(first.frame.minX > last.frame.minX, language == "ar")
        XCTAssertTrue(app.frame.contains(last.frame))
        attach(app, name: "folded-\(language)")
    }

    func testReportingZoneAndProjectOverride() {
        let app = launchLive(["-forcePro"])
        homeMenu(app, "settings")
        let global = app.buttons["settingsZone"]
        XCTAssertTrue(global.waitForExistence(timeout: 8))
        XCTAssertTrue(global.label.contains("UTC"), global.label)
        global.tap()
        let beijing = app.buttons["zone-Asia/Shanghai"]
        XCTAssertTrue(beijing.waitForExistence(timeout: 5))
        attach(app, name: "reporting-zones")
        beijing.tap()
        XCTAssertTrue(global.waitForExistence(timeout: 5))
        XCTAssertTrue(global.label.contains("北京时间"))
        app.buttons["settingsProjects"].tap()
        app.buttons["projectRow-Lumen Notes"].tap()
        tapMenuItem(app, "projectMenu")
        tapMenuItem(app, "项目设置")
        let local = app.buttons["projectZone"]
        XCTAssertTrue(local.waitForExistence(timeout: 5))
        local.tap()
        XCTAssertTrue(app.buttons["zone-inherit"].waitForExistence(timeout: 5))
        attach(app, name: "reporting-override")
        app.buttons["zone-UTC"].tap()
        XCTAssertTrue(local.waitForExistence(timeout: 5))
        XCTAssertTrue(local.label.contains("UTC"))
        app.buttons["保存"].tap()
        tapMenuItem(app, "projectMenu")
        tapMenuItem(app, "项目设置")
        XCTAssertTrue(local.waitForExistence(timeout: 5))
        XCTAssertTrue(local.label.contains("UTC"))
        attach(app, name: "reporting-project")
    }

    /// Collapse first so the system menu can sit below its preview even on short screens.
    private func openFoldedEditor(_ app: XCUIApplication) {
        let toggle = app.buttons["toggleTraffic-Lumen Notes"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 6))
        toggle.tap()
        XCTAssertEqual(toggle.label, "展开")
        let dismiss = app.buttons["catNudgeDismiss"]
        if dismiss.exists { dismiss.tap() }
        projectHeader(app).press(forDuration: 1.2)
        let item = app.buttons["编辑卡片"]
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(item.waitForNonExistence(timeout: 5))
    }

    // The native menu exposes its choices by label. The expanded charts have the same labels.
    private func selectFoldedRange(_ app: XCUIApplication, rolling: Bool, today: String = "今日",
                                   lastDay: String = "近 24 小时", capture: String? = nil) {
        let menu = app.collectionViews.buttons
        XCTAssertFalse(menu[lastDay].exists)
        app.buttons["homeMore"].tap()
        let option = menu[rolling ? lastDay : today]
        let current = menu[rolling ? today : lastDay]
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        XCTAssertTrue(current.isSelected)
        if let capture { attach(app, name: capture) }
        option.tap()
        XCTAssertTrue(option.waitForNonExistence(timeout: 5))
    }

    func testFoldedRange() {
        let app = launchLive(["-forcePro"])
        refresh(app)
        let dismiss = app.buttons["catNudgeDismiss"]
        if dismiss.exists { dismiss.tap() }
        let week = app.buttons["trafficRange-7d"].firstMatch
        week.tap()
        selectFoldedRange(app, rolling: true)
        XCTAssertTrue(week.isSelected)
        let names = ["Lumen Notes", "Pocket Ferry", "Quiet Atlas"]
        for name in names {
            let toggle = app.buttons["toggleTraffic-\(name)"].firstMatch
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            if toggle.label == "收起" { toggle.tap() }
            XCTAssertEqual(toggle.label, "展开")
        }
        selectFoldedRange(app, rolling: false)
        Thread.sleep(forTimeInterval: 0.8)
        attach(app, name: "range-today")
        for name in names {
            let label = app.buttons["card-\(name)"].label
            XCTAssertTrue(label.contains("今日活跃"), label)
        }
        let status = refreshStatus(app).label
        selectFoldedRange(app, rolling: true, capture: "range-menu")
        Thread.sleep(forTimeInterval: 0.8)
        attach(app, name: "range-rolling")
        for name in names {
            let label = app.buttons["card-\(name)"].label
            XCTAssertTrue(label.contains("近 24 小时"), label)
            XCTAssertFalse(label.contains("今日活跃") || label.contains("昨天此时") || label.contains("刷新后可见"), label)
        }
        XCTAssertEqual(refreshStatus(app).label, status)
        app.buttons["toggleTraffic-Lumen Notes"].firstMatch.tap()
        XCTAssertTrue(week.isSelected)
        selectFoldedRange(app, rolling: false)
        XCTAssertTrue(week.isSelected)
        selectFoldedRange(app, rolling: true)
        XCTAssertTrue(week.isSelected)
        app.terminate()
        let restored = makeApp(["-sampleWorkspace", "-forcePro"])
        restored.launch()
        restored.buttons["homeMore"].tap()
        XCTAssertTrue(restored.collectionViews.buttons["近 24 小时"].waitForExistence(timeout: 6))
        XCTAssertTrue(restored.collectionViews.buttons["近 24 小时"].isSelected)
    }

    func testFoldedRangeLanguages() {
        for (language, today, lastDay) in [("de", "Heute", "Letzte 24 Stunden"), ("ar", "اليوم", "آخر 24 ساعة")] {
            let app = makeApp(["-resetState", "-sampleWorkspace", "-forcePro"], language: language)
            app.launch()
            selectFoldedRange(app, rolling: true, today: today, lastDay: lastDay)
            selectFoldedRange(app, rolling: false, today: today, lastDay: lastDay, capture: "range-\(language)")
            app.terminate()
        }
    }

    func testFoldedCardCustomization() {
        let app = launchLive(["-forcePro"])
        refresh(app)
        openFoldedEditor(app)
        let third = app.buttons["foldSlot-2"]
        XCTAssertTrue(third.waitForExistence(timeout: 5))
        if !third.isHittable { app.swipeUp() }
        third.tap()
        let total = app.buttons["foldMetric-total_users"]
        XCTAssertTrue(total.waitForExistence(timeout: 5))
        attach(app, name: "folded-choices")
        total.tap()
        // Let the first presentation finish dismissing before reusing the same sheet on short displays.
        XCTAssertTrue(total.waitForNonExistence(timeout: 5))
        XCTAssertTrue(third.label.contains("累计用户"), third.label)
        let first = app.buttons["foldSlot-0"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        first.tap()
        tapMenuItem(app, "foldMetric-active_today")
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertTrue(first.label.contains("今日活跃"), first.label)
        XCTAssertTrue(app.buttons["foldSlot-1"].label.contains("新增用户"))
        let all = app.descendants(matching: .any)["foldAll"].firstMatch
        if !all.isHittable { app.swipeUp() }
        all.tap()
        attach(app, name: "folded-editor")
        let save = app.buttons["saveCard"]
        if !save.isHittable { app.swipeDown() }
        save.tap()
        for name in ["Lumen Notes", "Pocket Ferry", "Quiet Atlas"] {
            let toggle = app.buttons["toggleTraffic-\(name)"].firstMatch
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            if toggle.label == "收起" { toggle.tap() }
            XCTAssertEqual(toggle.label, "展开")
            let card = app.buttons["card-\(name)"]
            XCTAssertTrue(card.label.contains("累计用户"), card.label)
            XCTAssertFalse(card.label.contains("收入"), card.label)
        }
        let dismiss = app.buttons["catNudgeDismiss"]
        if dismiss.exists { dismiss.tap() }
        Thread.sleep(forTimeInterval: 0.7)
        attach(app, name: "folded-result")
        selectFoldedRange(app, rolling: true, capture: "folded-menu")
        Thread.sleep(forTimeInterval: 0.7)
        attach(app, name: "folded-total-24h")
        for name in ["Lumen Notes", "Pocket Ferry", "Quiet Atlas"] {
            let label = app.buttons["card-\(name)"].label
            XCTAssertTrue(label.contains("累计用户") && label.contains("24h +"), label)
            XCTAssertFalse(label.contains("今天 +"), label)
        }
    }

    func testOverviewDisclosures() {
        let app = launch()
        let toggle = app.buttons["toggleTraffic-Lumen Notes"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 8))
        let week = app.buttons["trafficRange-7d"].firstMatch
        week.tap()
        XCTAssertTrue(week.isSelected)
        let dismissNudge = app.buttons["catNudgeDismiss"]
        if dismissNudge.exists { dismissNudge.tap() }
        // Capture settled numbers, after the animated digit columns have rolled.
        Thread.sleep(forTimeInterval: 1)
        attach(app, name: "overview-expanded")
        toggle.tap()
        XCTAssertEqual(toggle.label, "展开")
        Thread.sleep(forTimeInterval: 0.4)
        attach(app, name: "overview-folded")
        toggle.tap()
        XCTAssertTrue(week.isSelected)
        app.buttons["homeMore"].tap()
        attach(app, name: "overview-menu")
        tapMenuItem(app, "settings")
        XCTAssertTrue(app.buttons["settingsLeaveDemo"].waitForExistence(timeout: 5))
        attach(app, name: "overview-settings")
    }

    func testInboxPinning() {
        let app = launch()
        let card = app.buttons["todo-reviews"]
        for pinned in [true, false] {
            app.buttons["homeInbox"].tap()
            let pin = app.switches["pinInbox"].firstMatch
            XCTAssertTrue(pin.waitForExistence(timeout: 5))
            if !pin.isHittable { app.swipeUp() }
            pin.tap()
            app.buttons["closeInbox"].tap()
            XCTAssertTrue(app.buttons["closeInbox"].waitForNonExistence(timeout: 5))
            XCTAssertEqual(card.exists, pinned)
        }
    }

    /// The inbox groups reviews waiting across projects, one tap from answering them on 商店. One the
    /// person will not answer is set aside from its card's menu and leaves the count.
    func testWaitingForYou() throws {
        let app = launch()
        refresh(app)
        XCTAssertFalse(app.buttons["todo-reviews"].exists)
        app.buttons["homeInbox"].tap()
        let todo = app.buttons["todo-reviews"]
        XCTAssertTrue(todo.waitForExistence(timeout: 5), "the demo's stores have reviews to answer")
        let linear = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'todo-linear.'"))
        XCTAssertEqual(linear.count, 2, "the demo account's own issues and inbox sit beside the reviews")
        attach(app, name: "todo")
        // "待回复评论 7" or "待回复评论 7，新来 2 个".
        func waiting() -> Int? { todo.label.components(separatedBy: "，")[0].split(separator: " ").last.flatMap { Int($0) } }
        let before = try XCTUnwrap(waiting(), todo.label)
        todo.tap()
        XCTAssertTrue(app.buttons["storeScope-all"].waitForExistence(timeout: 5), "every project's reviews")
        let reply = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'reply-'")).firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 5))
        let answered = app.buttons[reply.identifier]
        let review = app.staticTexts["reviewBody-" + reply.identifier.dropFirst("reply-".count)]
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        let viewport = app.frame
        let visible = (viewport.minY + viewport.height * 0.16)..<(viewport.minY + viewport.height * 0.82)
        for _ in 0..<4 {
            let y = review.frame.midY
            if visible.contains(y) { break }
            if y < visible.lowerBound { app.swipeDown() } else { app.swipeUp() }
        }
        attach(app, name: "todo-store")
        XCTAssertTrue(visible.contains(review.frame.midY))
        review.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
        let aside = app.buttons["不用回"]
        XCTAssertTrue(aside.waitForExistence(timeout: 5))
        aside.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: answered)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 5), .completed, "set aside, it leaves 待回复")
        app.buttons["tab-today"].tap()
        app.buttons["homeInbox"].tap()
        XCTAssertTrue(todo.waitForExistence(timeout: 5))
        XCTAssertEqual(waiting(), before - 1, todo.label)
    }

    /// 设置 › 连上的服务: each account by service; one opens on the projects it is used in, what it can put on a card and
    /// what 问问 sends from it, and is removed from there.
    func testConnectionsPage() {
        let app = makeApp(["-resetState", "-sampleWorkspace", "-sampleConnections"])
        app.launch()
        homeMenu(app, "settings")
        let row = app.buttons["connections"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let posthog = app.buttons["connection-posthog"]
        XCTAssertTrue(posthog.waitForExistence(timeout: 5))
        for service in ["revenueCat", "appStore", "googlePlay"] {
            XCTAssertTrue(app.buttons["connection-\(service)"].exists, service)
        }
        attach(app, name: "connections")
        posthog.tap()
        XCTAssertTrue(app.staticTexts["能放上卡片"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH '发给模型'")).firstMatch.exists)
        attach(app, name: "connection-posthog")
        let remove = app.buttons["removeConnection"]
        for _ in 0..<3 where !remove.isHittable { app.swipeUp() }
        attach(app, name: "connection-posthog-bottom")
        remove.tap()
        let confirm = app.buttons["移除 Example Studio"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.buttons["connection-revenueCat"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["connection-posthog"].exists)
    }

    private func waitForFeedbackKeyboard(in app: XCUIApplication) {
        let keyboard = app.keyboards.firstMatch
        let send = app.buttons["askReportSend"]
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            if keyboard.exists, keyboard.frame.minY < app.frame.maxY - 100 {
                let gap = keyboard.frame.minY - send.frame.maxY
                if gap >= 0, gap < 80, send.isHittable { return }
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTFail("The feedback send button did not settle above the onscreen keyboard")
    }

    func testDownvoteOffersOptionalFeedback() {
        let app = launchLive(["-feedbackFixture", "-askServer", "http://127.0.0.1:1"])
        app.buttons["tab-ask"].tap()
        let up = app.buttons["askRateUp"]
        let down = app.buttons["askRateDown"]
        XCTAssertTrue(up.waitForExistence(timeout: 5))
        up.tap()
        XCTAssertTrue(up.isSelected)
        down.tap()
        XCTAssertTrue(app.buttons["askReportSend"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.keyboards.firstMatch.exists)
        let title = app.staticTexts["反馈这条回答"]
        XCTAssertLessThan(title.frame.minY, app.frame.height * 0.6, "the sheet opens at least halfway up the screen")
        attach(app, name: "feedback-open")
        let note = app.descendants(matching: .any)["askReportNote"].firstMatch
        note.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        note.typeText("Missing chart")
        waitForFeedbackKeyboard(in: app)
        attach(app, name: "feedback-keyboard")
        let screenBottom = app.frame.maxY
        let keyboardTop = min(keyboard.frame.minY, screenBottom)
        let send = app.buttons["askReportSend"]
        // The keyboard accessibility frame can start below its prediction bar, or offscreen with a hardware keyboard.
        let gap = keyboardTop - send.frame.maxY
        XCTAssertGreaterThanOrEqual(gap, 0)
        XCTAssertLessThan(gap, 80)
        XCTAssertTrue(send.isHittable)
        app.buttons["取消"].tap()
        XCTAssertTrue(down.isSelected)
        XCTAssertFalse(up.isSelected)
        down.tap()
        XCTAssertFalse(down.isSelected)
        XCTAssertFalse(app.buttons["askReportSend"].exists)
    }

    func testFeedbackExplainsLostProjectAccess() {
        for language in ["zh-Hans", "de", "ar"] {
            let app = makeApp(["-resetState", "-sampleWorkspace", "-feedbackFixture", "-feedbackRestricted",
                               "-askServer", "http://127.0.0.1:1", "-tab", "ask"], language: language)
            if language == "de" { app.launchArguments += ["-AppleInterfaceStyle", "Dark"] }
            app.launch()
            let down = app.buttons["askRateDown"]
            XCTAssertTrue(down.waitForExistence(timeout: 8))
            down.tap()
            let reason = app.staticTexts["askReportUnavailable"]
            XCTAssertTrue(reason.waitForExistence(timeout: 5))
            XCTAssertTrue(app.frame.insetBy(dx: 16, dy: 44).contains(reason.frame),
                          "The explanation must clear the rounded bottom corners of the compact sheet.")
            XCTAssertFalse(app.buttons["askReportSend"].exists)
            attach(app, name: "feedback-access-" + language)
            app.terminate()
        }
    }

    func testOwnKeyAnswerOffersFeedbackOnLongPress() {
        let app = launchLive(["-feedbackFixture", "-ownKeyFixture", "-askServer", "http://127.0.0.1:1"])
        app.buttons["tab-ask"].tap()
        let answer = app.descendants(matching: .any)["askAnswer"].firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["askRateDown"].exists)
        answer.press(forDuration: 1)
        let report = app.menuItems["反馈这条回答"]
        XCTAssertTrue(report.waitForExistence(timeout: 5))
        report.tap()
        XCTAssertTrue(app.buttons["askReportSend"].waitForExistence(timeout: 5))
    }

    /// Hold each loopback response until the sending state has been checked, then fail once and retry.
    func testFeedbackRetryAndReceipt() async throws {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params)
        let ready = expectation(description: "feedback listener ready")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        let replies = AsyncStream<String>.makeStream()
        let queue = DispatchQueue(label: "feedback-test")
        // A consenting Ask session also refreshes its account when the tab opens. Only feedback can consume a reply.
        let feedback = Data("POST /api/v1/ask/feedback ".utf8)
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: feedback.count, maximumLength: 65536) { data, _, _, _ in
                guard data?.starts(with: feedback) == true else { connection.cancel(); return }
                Task {
                    var iterator = replies.stream.makeAsyncIterator()
                    guard let status = await iterator.next() else { connection.cancel(); return }
                    let response = "HTTP/1.1 \(status)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
                }
            }
        }
        listener.start(queue: queue)
        defer { listener.cancel(); replies.continuation.finish() }
        await fulfillment(of: [ready], timeout: 5)
        let port = try XCTUnwrap(listener.port)
        let app = launchLive(["-feedbackFixture", "-ownKeyFixture", "-askServer", "http://127.0.0.1:\(port.rawValue)"])
        app.buttons["tab-ask"].tap()
        app.descendants(matching: .any)["askAnswer"].firstMatch.press(forDuration: 1)
        let report = app.menuItems["反馈这条回答"]
        XCTAssertTrue(report.waitForExistence(timeout: 5))
        report.tap()
        let note = app.descendants(matching: .any)["askReportNote"].firstMatch
        note.tap()
        note.typeText("Missing chart")
        waitForFeedbackKeyboard(in: app)
        let send = app.buttons["askReportSend"]
        send.tap()
        XCTAssertEqual(send.label, "发送中…")
        XCTAssertFalse(send.isEnabled)
        attach(app, name: "feedback-sending")
        replies.continuation.yield("503 Service Unavailable")
        XCTAssertTrue(app.staticTexts["没发出去，稍后再试"].waitForExistence(timeout: 8))
        XCTAssertEqual(note.value as? String, "Missing chart")
        XCTAssertFalse(app.staticTexts["感谢反馈"].exists)
        send.tap()
        replies.continuation.yield("204 No Content")
        let thanks = app.descendants(matching: .any)["askFeedbackThanks"].firstMatch
        XCTAssertTrue(thanks.waitForExistence(timeout: 8))
        XCTAssertFalse(send.exists)
        attach(app, name: "feedback-thanks")
        XCTAssertTrue(thanks.waitForNonExistence(timeout: 6))
    }

    /// The questions to go on with sit at the foot of the newest answer, above the input and clear of its top edge
    /// with the keyboard up; one tapped is asked, and they go with the answer they belonged to.
    func testFollowUpsSitUnderTheAnswer() {
        let app = launch(["-askConsented", "-askFollowUpFixture", "-askServer", "http://127.0.0.1:1"])
        app.buttons["tab-ask"].tap()
        let followUps = app.descendants(matching: .any)["askFollowUps"].firstMatch
        XCTAssertTrue(followUps.waitForExistence(timeout: 5))
        let input = askField(in: app)
        XCTAssertLessThanOrEqual(followUps.frame.maxY, input.frame.minY)
        attach(app, name: "ask-followups")
        tapOnceSettled(input)
        _ = composerGapAboveKeyboard(in: app)
        XCTAssertLessThanOrEqual(followUps.frame.maxY, input.frame.minY)
        attach(app, name: "ask-followups-keyboard")
        let first = followUps.buttons.firstMatch
        let question = first.label
        first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(followUps.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.textViews[question].waitForExistence(timeout: 5), "the visible follow-up becomes the next question")
    }

    /// An answer that asks which they mean offers its options in place of questions to go on with: 其他 brings up the
    /// keyboard, and an option tapped is sent as their reply.
    func testAskChoicesSendTheTappedOption() throws {
        let replay: [[String: Any]] = [[
            "question": "How is conversion doing?",
            "steps": [],
            "draft": "Which step do you mean? Sign-up to paid and visit to sign-up move for different reasons.",
            "answer": [
                "answer": "Which step do you mean? Sign-up to paid and visit to sign-up move for different reasons.",
                "followUps": ["Both"],
                "choices": [["label": "Sign-up to paid", "detail": "Who starts paying"], ["label": "Visit to sign-up", "detail": NSNull()]]
            ]
        ]]
        let file = FileManager.default.temporaryDirectory.appending(path: "ask-replay-\(UUID().uuidString).json")
        try JSONSerialization.data(withJSONObject: replay).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let app = launch(["-askConsented", "-tab", "ask", "-askReplay", file.path, "-askServer", "http://127.0.0.1:1"])
        let choices = app.descendants(matching: .any)["askChoices"].firstMatch
        XCTAssertTrue(choices.waitForExistence(timeout: 30))
        XCTAssertFalse(app.descendants(matching: .any)["askFollowUps"].firstMatch.exists, "options take the place of questions")
        if app.buttons["askJump"].exists { app.buttons["askJump"].tap() }
        attach(app, name: "ask-choices")
        app.buttons["askChoiceOther"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "其他 brings up the keyboard")
        let input = askField(in: app)
        let first = app.buttons["askChoice-1"]
        XCTAssertTrue(waitUntil(3) { first.frame.maxY <= input.frame.minY }, "the options stay above the input")
        attach(app, name: "ask-choices-keyboard")
        first.tap()
        XCTAssertTrue(choices.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.textViews["Sign-up to paid"].waitForExistence(timeout: 5), "the option is the next question")
    }

    func testAskResearchReportOpensInline() throws { try checkAskReport("zh-Hans") }
    func testAskResearchReportGermanLayout() throws { try checkAskReport("de") }
    func testAskResearchReportArabicLayout() throws { try checkAskReport("ar") }
    func testAskLongReportCanJumpToItsEnd() throws { try checkAskReport("en", long: true) }

    private func checkAskReport(_ language: String, long: Bool = false) throws {
        let points = [112, 147, 128, 174, 162, 211, 237].enumerated().map {
            ["label": "2026-11-0\($0 + 1)", "value": $1] as [String: Any]
        }
        let project = UUID().uuidString
        var text = "237[1] signups on the last day.\nOnly full days count.\n[[chart1]]\n\nWhich days changed?\nThe last two days both exceeded 200 signups.\n\nThe next release was still in review."
        if long { text += String(repeating: "\n\nThe change started before the new release was available to everyone.", count: 20) }
        let replay: [[String: Any]] = [[
            "question": "How did signups change?",
            "steps": [
                ["id": "trend", "title": "Signups", "source": "posthog", "name": "r1", "projectId": project,
                 "query": "SELECT day, people FROM signups", "searching": false, "done": true,
                 "visual": ["kind": "trend", "points": points, "money": false, "partialLast": false]],
                ["id": "release", "title": "Releases", "source": "github", "name": "r2", "projectId": project,
                 "query": "Releases", "searching": false, "done": true]
            ],
            "draft": "",
            "answer": ["answer": text, "summaryParagraphs": 2, "charts": ["trend"],
                       "cards": [["label": "Signups", "value": 237, "format": "count", "source": "posthog",
                                  "callId": "trend", "field": "rows.6.1"]]]
        ]]
        let file = FileManager.default.temporaryDirectory.appending(path: "ask-report-\(UUID().uuidString).json")
        try JSONSerialization.data(withJSONObject: replay).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let app = makeApp(["-resetState", "-demo", "-askConsented", "-tab", "ask", "-askReplay", file.path], language: language)
        app.launch()
        let expand = app.buttons["askExpandReport"].firstMatch
        XCTAssertTrue(expand.waitForExistence(timeout: 30))
        func paragraph(_ text: String) -> XCUIElement {
            app.textViews.matching(NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", text, text)).firstMatch
        }
        XCTAssertTrue(paragraph("Only full days count.").exists)
        XCTAssertFalse(paragraph("Which days changed?").exists)
        if expand.frame.maxY > app.frame.height * 0.79 { app.swipeUp() }
        attach(app, name: "ask-report-\(language)")
        XCTAssertTrue(app.frame.contains(expand.frame))
        let jump = app.buttons["askJump"].firstMatch
        if jump.exists { XCTAssertFalse(jump.frame.intersects(expand.frame)) }
        if language == "zh-Hans" {
            let share = app.buttons["askShare"].firstMatch
            if !share.isHittable { app.swipeUp() }
            share.tap()
            XCTAssertTrue(app.buttons["shareSave"].waitForExistence(timeout: 5))
            app.descendants(matching: .any)["sharePreview"].firstMatch.swipeUp()
            attach(app, name: "ask-report-share")
            app.buttons["shareClose"].tap()
            XCTAssertTrue(app.buttons["shareSave"].waitForNonExistence(timeout: 5))
        }
        expand.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(expand.waitForNonExistence(timeout: 4))
        XCTAssertTrue(paragraph("Which days changed?").waitForExistence(timeout: 4))
        XCTAssertTrue(paragraph("still in review.").exists)
        attach(app, name: "ask-report-open-\(language)")
        if long {
            XCTAssertTrue(jump.waitForExistence(timeout: 4))
            jump.tap()
            XCTAssertTrue(jump.waitForNonExistence(timeout: 4))
            let share = app.buttons["askShare"].firstMatch
            let input = askField(in: app)
            XCTAssertTrue(waitUntil(3) { share.exists && share.frame.maxY <= input.frame.minY })
            app.swipeDown()
            XCTAssertTrue(jump.waitForExistence(timeout: 4))
        } else {
            XCTAssertFalse(jump.exists)
        }
    }

    func testAskCatJugglesThenYieldsToTheAnswer() throws {
        try checkToolStage("zh-Hans", seed: 1, sources: ["posthog", "linear"])
    }

    func testAskCatGermanLayout() throws { try checkToolStage("de", seed: 1, sources: ["posthog"]) }
    func testAskCatArabicLayout() throws { try checkToolStage("ar", seed: 180, sources: ["posthog", "linear", "revenueCat"]) }
    func testAskCatMixerCanStop() throws { try checkToolStage("en", seed: 245, sources: ["posthog", "linear"], stop: true) }

    private func checkToolStage(_ language: String, seed: Int, sources: [String], stop: Bool = false) throws {
        let steps: [[String: Any]] = (1...4).map { i in
            ["id": "step-\(i)", "title": "Sign-ups and revenue", "sources": sources, "done": true, "searching": false]
        }
        let replay: [[String: Any]] = [[
            "question": "Compare the last two releases", "catSeed": seed, "steps": steps,
            "draft": "The first release had more sign-ups.", "answer": ["answer": "The first release had more sign-ups."]
        ]]
        let file = FileManager.default.temporaryDirectory.appending(path: "ask-cat-\(UUID().uuidString).json")
        try JSONSerialization.data(withJSONObject: replay).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let app = makeApp(["-resetState", "-demo", "-askConsented", "-tab", "ask", "-askReplay", file.path], language: language)
        app.launch()
        let trace = app.descendants(matching: .any)["askTrace"].firstMatch
        XCTAssertTrue(waitUntil(12) { trace.exists && trace.frame.height > 75 }, "the tools have arrived")
        let stage = trace.frame
        XCTAssertTrue(app.frame.contains(stage))
        XCTAssertLessThan(stage.maxY, askField(in: app).frame.minY)
        attach(app, name: "ask-cat-\(language)")
        if stop {
            app.buttons["askStop"].tap()
            XCTAssertTrue(app.buttons["askRetry"].waitForExistence(timeout: 6))
        } else {
            XCTAssertTrue(app.descendants(matching: .any)["askAnswer"].firstMatch.waitForExistence(timeout: 22))
        }
        XCTAssertTrue(waitUntil(5) { trace.exists && trace.frame.height < 65 }, "the stage gives way to the summary")
    }

    func testAskStopKeepsTheVisibleDraftAndRetryStartsClean() throws {
        let replay: [[String: Any]] = [[
            "question": "Look up last month",
            "steps": [],
            "draft": "Reading the figures. " + String(repeating: "more ", count: 45),
            "answer": ["answer": "This cancelled reply must never land.", "followUps": ["Wrong reply"]]
        ]]
        let file = FileManager.default.temporaryDirectory.appending(path: "ask-replay-\(UUID().uuidString).json")
        try JSONSerialization.data(withJSONObject: replay).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let app = launch(["-askConsented", "-tab", "ask", "-askReplay", file.path])
        let answer = app.descendants(matching: .any)["askAnswer"].firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 20))
        let streaming = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Reading'")).firstMatch
        XCTAssertTrue(streaming.waitForExistence(timeout: 5))
        app.buttons["askStop"].tap()
        let retry = app.buttons["askRetry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        let text = app.textViews.matching(NSPredicate(format: "value BEGINSWITH 'Reading' OR label BEGINSWITH 'Reading'")).firstMatch
        XCTAssertTrue(text.exists)
        retry.tap()
        XCTAssertTrue(retry.waitForNonExistence(timeout: 5))
        XCTAssertTrue(answer.waitForExistence(timeout: 5))
        XCTAssertFalse(text.exists)
        XCTAssertFalse(app.descendants(matching: .any)["askFollowUps"].firstMatch.waitForExistence(timeout: 2))
    }

    /// An answer written while nothing is touched: its words run past the screen, then its chart, cards and next
    /// questions land under them, and none of it scrolls the answer being read. The button goes down to them.
    func testAskAnswerLandsWithoutScrolling() throws {
        let paragraph = "Weekly sign-ups peaked in mid October and have slid since, by about two fifths from the top, while active people fell by a fifth."
        let text = Array(repeating: paragraph, count: 6).joined(separator: "\n\n")
        let days = (0..<40).map { Calendar(identifier: .gregorian).date(byAdding: .day, value: $0, to: Date(timeIntervalSince1970: 1_790_000_000))! }
        let points = days.enumerated().map { ["label": $1.formatted(.iso8601.year().month().day()), "value": Double(30_000 - $0 * 200)] }
        let replay: [[String: Any]] = [[
            "question": "How did sign-ups do over the last two months?",
            "steps": [[
                "id": "call_1", "title": "Sign-ups", "source": "posthog", "name": "r1", "searching": false, "done": true,
                "visual": ["kind": "trend", "points": points, "money": false, "partialLast": true]
            ]],
            "draft": text + "\n\n[[r1]]",
            "answer": [
                "answer": text + "\n\n[[chart1]]",
                "charts": ["call_1"],
                "cards": [
                    ["label": "Sign-ups, 7 days", "value": 23_422, "format": "count", "previous": 24_790, "source": "posthog"],
                    ["label": "Active, 7 days", "value": 42_033, "format": "count", "previous": 44_811, "source": "posthog"]
                ],
                "followUps": ["By platform", "By source", "Since the release"]
            ]
        ]]
        let file = FileManager.default.temporaryDirectory.appending(path: "ask-replay-\(UUID().uuidString).json")
        try JSONSerialization.data(withJSONObject: replay).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let app = launch(["-askConsented", "-tab", "ask", "-askReplay", file.path])
        let answer = app.descendants(matching: .any)["askAnswer"].firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 20))
        let top = answer.frame.minY
        let followUps = app.descendants(matching: .any)["askFollowUps"].firstMatch
        XCTAssertTrue(followUps.waitForExistence(timeout: 60))
        // What landed comes in over a moment; anything pulling the conversation would have pulled it by now.
        _ = XCTWaiter.wait(for: [XCTestExpectation(description: "settled")], timeout: 1.5)
        XCTAssertEqual(answer.frame.minY, top, accuracy: 1, "the answer stays where it was read")
        let input = askField(in: app)
        XCTAssertGreaterThan(followUps.frame.minY, input.frame.minY, "the next questions wait out of sight below")
        attach(app, name: "ask-landed-below")
        let jump = app.buttons["askJump"]
        XCTAssertTrue(jump.exists)
        jump.tap()
        XCTAssertTrue(waitUntil(3) { followUps.frame.maxY <= input.frame.minY }, "↓ goes down to the next questions")
        XCTAssertLessThan(answer.frame.minY, top)
        XCTAssertTrue(jump.waitForNonExistence(timeout: 3))
        attach(app, name: "ask-landed-end")
    }

    private func startFreeStoreKitSession() throws -> SKTestSession {
        let session = try SKTestSession(configurationFileNamed: "Products")
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
        return session
    }

    /// A chart brought from another tab offers its questions inside the input, under it, until something is typed;
    /// the allowance running low shows along the input's top.
    func testAttachedChartAndAllowanceSitInsideTheInput() throws {
        let session = try startFreeStoreKitSession()
        defer { session.clearTransactions() }
        let app = launchLive(["-askConsented", "-askAttachFixture", "-askQuotaFixture", "low", "-askServer", "http://127.0.0.1:1"])
        app.buttons["tab-ask"].tap()
        let suggestion = app.buttons["askAttachedSuggestion-0"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        let low = app.descendants(matching: .any)["askLow"].firstMatch
        XCTAssertTrue(low.waitForExistence(timeout: 10))
        let input = askField(in: app)
        XCTAssertLessThan(low.frame.maxY, suggestion.frame.minY)
        XCTAssertLessThan(suggestion.frame.maxY, input.frame.minY + 1)
        attach(app, name: "ask-quote-low")
        input.tap()
        input.typeText("为什么")
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: suggestion)
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 5), .completed)
        let chip = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'askAttachment-chart-4242-'")).firstMatch
        XCTAssertTrue(chip.exists)
        attach(app, name: "ask-quote-typing")
    }

    func testTopUpAddsToTheVisibleBalance() throws {
        let session = try startFreeStoreKitSession()
        defer { session.clearTransactions() }
        for (language, total, cycle, topUp) in [
            ("zh-Hans", "合计可用", "本期剩余", "加油包（不过期）"),
            ("de", "Insgesamt verfügbar", "Rest im Zeitraum", "Zusatzguthaben (unbefristet)"),
            ("ar", "الإجمالي المتاح", "الرصيد المتبقي للدورة", "رصيد الشحن (لا تنتهي صلاحيته)")
        ] {
            let app = makeApp(["-resetState", "-sampleWorkspace", "-askConsented", "-tab", "ask",
                               "-askQuotaFixture", "ok", "-askServer", "http://127.0.0.1:1"], language: language)
            app.launch()
            let badge = app.buttons["askQuota"]
            XCTAssertTrue(badge.waitForExistence(timeout: 10))
            XCTAssertTrue((badge.value as? String)?.contains("583") == true)
            badge.tap()
            for (title, amount) in [(total, "583"), (cycle, "83"), (topUp, "500")] {
                let label = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", title, amount)
                XCTAssertTrue(app.descendants(matching: .any).matching(label).firstMatch.waitForExistence(timeout: 5), title)
            }
            attach(app, name: "top-up-balance-\(language)")
        }
    }

    func testSubscriberCanTypeWithStaleFreeQuotaAndOfflineRelay() async throws {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        try XCTSkipIf(os.majorVersion == 26 && os.minorVersion == 5, "StoreKitTest is unavailable on iOS 26.5")
        let session = try SKTestSession(configurationFileNamed: "Products")
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
        defer { session.clearTransactions() }
        _ = try await session.buyProduct(identifier: "ai.snuffle.pro.monthly", options: [])

        let app = launchLive(["-askConsented", "-askQuotaFixture", "out", "-askServer", "http://127.0.0.1:1", "-paywall", "ask"])
        let monthly = app.buttons["plan-ai.snuffle.pro.monthly"]
        XCTAssertTrue(monthly.waitForExistence(timeout: 10))
        let current = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == false"), object: monthly)
        XCTAssertEqual(XCTWaiter.wait(for: [current], timeout: 10), .completed)
        app.buttons["closePaywall"].tap()
        app.buttons["tab-ask"].tap()
        let field = askField(in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(field.isEnabled)
        field.tap()
        field.typeText("draft")
        XCTAssertEqual(field.value as? String, "draft")
        XCTAssertTrue(app.buttons["askSend"].isEnabled)
        XCTAssertFalse(app.buttons["askOutPro"].exists)
    }

    func testMicrophoneDenialLeavesTypedDraftAvailable() {
        let app = makeApp(["-resetState", "-demo"])
        app.resetAuthorizationStatus(for: .microphone)
        app.launch()
        app.buttons["tab-ask"].tap()
        let field = askField(in: app)
        field.tap()
        field.typeText("draft")
        tapMicAboveKeyboard(in: app)
        let prompt = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        XCTAssertTrue(prompt.waitForExistence(timeout: 8))
        prompt.buttons.element(boundBy: 0).tap()
        let denied = app.alerts.firstMatch
        XCTAssertTrue(denied.waitForExistence(timeout: 5))
        XCTAssertTrue(denied.buttons["设置"].exists)
        denied.buttons["取消"].tap()
        XCTAssertEqual(field.value as? String, "draft")
        XCTAssertTrue(app.buttons["askSend"].isEnabled)
    }

    /// No text or level updates to incidentally redraw the seat. Start with the tab bar
    /// visible, refresh during recording, then repeat from the keyboard.
    func testSilentDictationOwnsTheCatWithoutKeyboard() {
        let app = launch(["-dictationFixture", "-silentDictation", "-catProbe"])
        app.buttons["tab-ask"].tap()
        let mic = app.buttons["askMic"]
        let discard = app.buttons["askDiscardVoice"]
        let field = askField(in: app)
        let cats = app.descendants(matching: .any).matching(identifier: "snuffle")

        func checkPerch() {
            XCTAssertTrue(discard.waitForExistence(timeout: 3))
            XCTAssertFalse(app.keyboards.firstMatch.exists)
            XCTAssertEqual(cats.count, 1)
            let head = cats.firstMatch.frame
            XCTAssertLessThan(abs(head.maxY - field.frame.minY), 40)
            XCTAssertLessThan(head.midX, field.frame.midX)
        }

        XCTAssertFalse(app.keyboards.firstMatch.exists)
        mic.tap()
        checkPerch()
        attach(app, name: "ask-voice-before-words")
        app.buttons["refreshButton"].tap()
        checkPerch()
        attach(app, name: "ask-voice-refresh")
        discard.tap()
        XCTAssertFalse(discard.exists)
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        mic.tap()
        checkPerch()
        discard.tap()
        XCTAssertFalse(discard.exists)
    }

    func testRefreshFailureDoesNotCoverLiveDictation() {
        let app = launch(["-dictationFixture", "-catProbe", "-scenario", "failure"])
        app.buttons["tab-ask"].tap()
        app.buttons["askMic"].tap()
        app.buttons["refreshButton"].tap()
        let notice = app.descendants(matching: .any)["refreshNotice"].firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 25))
        let cat = app.descendants(matching: .any).matching(identifier: "snuffle").firstMatch
        let discard = app.buttons["askDiscardVoice"]
        attach(app, name: "ask-voice-refresh-notice")
        XCTAssertGreaterThan(notice.frame.minY, max(cat.frame.maxY, discard.frame.maxY), "the notice sits below the centered dictation controls")
        XCTAssertTrue(app.buttons["askMic"].isHittable)
        XCTAssertTrue(discard.isHittable)
    }

    func testDictationShowsWordsThenStopsForEditing() {
        let app = launch(["-dictationFixture"])
        app.buttons["tab-ask"].tap()
        let mic = app.buttons["askMic"]
        let send = app.buttons["askSend"]
        XCTAssertTrue(mic.waitForExistence(timeout: 5))
        // Empty, the microphone is the ink button; with words it steps left of send.
        XCTAssertFalse(send.exists)
        let field = askField(in: app)
        field.tap()
        field.typeText("Q:")
        _ = composerGapAboveKeyboard(in: app)
        XCTAssertLessThan(mic.frame.midX, send.frame.midX)
        mic.tap()
        XCTAssertTrue(send.isEnabled)
        attach(app, name: "ask-live-dictation")
        XCTAssertTrue((field.value as? String)?.contains("weekly revenue") == true)
        mic.tap()
        XCTAssertTrue((field.value as? String)?.contains("weekly revenue trend") == true)
        XCTAssertTrue((field.value as? String)?.hasPrefix("Q:") == true)
        let beforeEditing = field.value as? String
        field.typeText("9")
        let edited = field.value as? String
        XCTAssertTrue(edited?.contains("9") == true, "Expected an editable draft: \(edited ?? "")")
        XCTAssertEqual(edited?.replacingOccurrences(of: "9", with: ""), beforeEditing)
    }

    /// The accessibility value includes offscreen words. Inspect the actual pixels, including
    /// after a shorter replacement, and after the keyboard takes over from live recognition.
    func testLongDictationFollowsRevisionsAndStopsAtEnd() throws {
        let app = launch(["-dictationFixture", "-longDictation", "-catProbe"])
        app.buttons["tab-ask"].tap()
        let mic = app.buttons["askMic"]
        mic.tap()
        let field = askField(in: app)

        try checkTail("REVENUE", in: app, field: field)
        try checkTail("PostHog", in: app, field: field)
        let cats = app.descendants(matching: .any).matching(identifier: "snuffle")
        XCTAssertEqual(cats.count, 1)
        XCTAssertLessThan(abs(cats.firstMatch.frame.maxY - field.frame.minY), 40)
        mic.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
        try checkTail("RevenueCat", in: app, field: field)
        field.typeText("9")
        XCTAssertTrue((field.value as? String)?.hasSuffix("RevenueCat9") == true)
    }

    func testArabicDictationFollowsTail() throws {
        let app = makeApp(["-resetState", "-demo", "-dictationFixture", "-arabicDictation"], language: "ar")
        app.launch()
        app.buttons["tab-ask"].tap()
        app.buttons["askMic"].tap()
        let field = askField(in: app)
        try checkTail("REVENUE", in: app, field: field)
        app.buttons["askDiscardVoice"].tap()
        XCTAssertFalse(app.buttons["askSend"].exists)
    }

    func testFullDictationStaysAtEnd() throws {
        let app = launch(["-dictationFixture", "-fullDictation"])
        app.buttons["tab-ask"].tap()
        app.buttons["askMic"].tap()
        let field = askField(in: app)
        try checkTail("REVENUE", in: app, field: field)
        XCTAssertFalse(app.buttons["askMic"].isEnabled)
        XCTAssertTrue(app.buttons["askSend"].isEnabled)
    }

    /// XCTest can briefly replace the software keyboard while injecting typeText. A tap
    /// using that temporary layout lands on the keys when they return. Wait for the
    /// actual button above the keyboard, then send exactly one tap.
    private func tapMicAboveKeyboard(in app: XCUIApplication) {
        _ = composerGapAboveKeyboard(in: app)
        app.buttons["askMic"].tap()
    }

    private func composerGapAboveKeyboard(in app: XCUIApplication) -> CGFloat {
        let keyboard = app.keyboards.firstMatch
        let field = askField(in: app)
        let mic = app.buttons["askMic"]
        let screenBottom = app.frame.maxY
        let deadline = Date.now.addingTimeInterval(10)
        while Date.now < deadline {
            // XCTest exposes the keyboard below the screen before its entrance animation.
            if keyboard.exists, field.isHittable, mic.isHittable {
                let keys = keyboard.frame
                let gap = keys.minY - mic.frame.maxY
                if keys.height > 0, keys.maxY <= screenBottom + 1, gap > 0, field.frame.maxY <= keys.minY {
                    return gap
                }
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        XCTFail("The input and microphone did not appear above the software keyboard")
        return .nan
    }

    /// On 问问's home the input sits between its line and its questions, also once a conversation has slid off it.
    private func assertInputCentered(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let headline = app.staticTexts["askLine"]
        let question = app.descendants(matching: .any)["askSuggestion-0"]
        let field = askField(in: app)
        var gaps = (above: CGFloat.zero, below: CGFloat.zero)
        // The input springs up from the foot as the conversation goes.
        let deadline = Date.now.addingTimeInterval(5)
        while Date.now < deadline {
            if headline.exists, question.exists, field.exists {
                gaps = (field.frame.minY - headline.frame.maxY, question.frame.minY - field.frame.maxY)
                if gaps.above > 0, gaps.below > 0 { return }
            }
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.2))
        }
        XCTFail("the input is not between the line and the questions: \(gaps)", file: file, line: line)
    }

    private func askField(in app: XCUIApplication) -> XCUIElement {
        app.textViews["askInput"].exists ? app.textViews["askInput"] : app.textFields["askInput"]
    }

    /// Taps an element once it has stopped moving. 问问's input springs between the home's middle and a conversation's
    /// foot, and a tap aimed at it mid-flight lands where it was.
    private func tapOnceSettled(_ element: XCUIElement) {
        var last = CGRect.null
        for _ in 0..<20 {
            let frame = element.frame
            if frame == last { break }
            last = frame
            Thread.sleep(forTimeInterval: 0.15)
        }
        element.tap()
    }

    private func checkTail(_ word: String, in app: XCUIApplication, field: XCUIElement) throws {
        let value = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value ENDSWITH %@", word), object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [value], timeout: 15), .completed)
        attach(app, name: "ask-tail-" + word)
        let image = try XCTUnwrap(field.screenshot().image.cgImage)
        let request = VNRecognizeTextRequest()
        // Mixed Han and Latin on a dark background can lose letters with English-only OCR.
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image).perform([request])
        let bottom = (request.results ?? []).filter { $0.boundingBox.midY < 0.35 }
            .compactMap { $0.topCandidates(1).first?.string }.joined()
        XCTAssertTrue(bottom.localizedCaseInsensitiveContains(word), "Visible bottom: \(bottom)")
    }

    func testDiscardDictationRestoresTypedDraft() {
        let app = launch(["-dictationFixture"])
        app.buttons["tab-ask"].tap()
        let field = askField(in: app)
        field.tap()
        field.typeText("42")
        tapMicAboveKeyboard(in: app)
        app.buttons["askDiscardVoice"].tap()
        XCTAssertEqual(field.value as? String, "42")
        XCTAssertTrue(app.buttons["askSend"].isEnabled)
    }

    func testDictatedSendIncludesFinalWordsAndRespectsConsent() {
        let app = launchLive(["-dictationFixture"])
        app.buttons["tab-ask"].tap()
        app.buttons["askMic"].tap()
        app.buttons["askSend"].tap()
        XCTAssertTrue(app.buttons["askConsent"].waitForExistence(timeout: 5))
        app.buttons["askConsentDecline"].tap()
        let field = askField(in: app)
        XCTAssertEqual(field.value as? String, "weekly revenue trend")
        XCTAssertTrue(app.buttons["askSend"].isEnabled)
    }

    func testMemoryEditorMovesAndEditsOneNote() {
        let app = launch(["-askConsented", "-askServer", "http://127.0.0.1:1", "-tab", "ask"])
        app.buttons["askQuota"].tap()
        app.buttons["settingsAskMemory"].tap()
        let field = app.descendants(matching: .any)["memoryField"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        let scope = app.buttons["memoryScope"]
        XCTAssertTrue(scope.label.contains("全部项目"))
        scope.tap()
        tapMemoryScope(app, named: "Lumen Notes")
        XCTAssertTrue(scope.label.contains("Lumen Notes"))
        field.tap()
        field.typeText("Use UTC")
        checkMemoryKeyboard(app, editing: false)
        app.buttons["memoryAdd"].tap()
        let row = app.buttons["memoryNote-0"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("Lumen Notes"))
        XCTAssertTrue(row.label.contains("Use UTC"))
        attach(app, name: "memory-in-project")
        row.tap()
        let editor = app.descendants(matching: .any)["memoryEditField"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.tap()
        editor.typeText(" time")
        checkMemoryKeyboard(app, editing: true)
        app.buttons["memoryEditScope"].tap()
        tapMemoryScope(app, named: "全部项目")
        app.buttons["memoryEditSave"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("全部项目"))
        XCTAssertTrue(row.label.contains("time"))
        XCTAssertFalse(app.buttons["memoryNote-1"].exists)
        attach(app, name: "memory-global")
        row.tap()
        checkMemoryKeyboard(app, editing: true)
        app.buttons["memoryEditCancel"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("Use UTC time"))
        app.buttons["memoryDelete-0"].tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
    }

    func testMemoryCorrectionHasOneUndoAndClear() {
        let app = launch(["-askMemoryCorrectionFixture", "-tab", "ask"])
        let undo = app.buttons["memoryUndo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 8))
        XCTAssertEqual(app.buttons.matching(identifier: "memoryUndo").count, 1)
        attach(app, name: "memory-correction")
        undo.tap()
        XCTAssertTrue(undo.waitForNonExistence(timeout: 5))
        app.descendants(matching: .any)["memoryChange"].firstMatch.tap()
        let row = app.buttons["memoryNote-0"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("Lumen Notes"))
        XCTAssertTrue(row.label.contains("Original rule"))
        attach(app, name: "memory-restored")
        row.tap()
        checkMemoryKeyboard(app, editing: true)
        attach(app, name: "memory-edit-zh")
        let cancel = app.buttons["memoryEditCancel"]
        cancel.tap()
        // The sheet returns to its smaller detent as the keyboard closes, moving the footer.
        let clear = app.buttons["memoryClear"]
        var previousFrame: CGRect?
        XCTAssertTrue(waitUntil(5) {
            guard !cancel.exists, !app.keyboards.firstMatch.exists, row.exists, row.isHittable,
                  clear.exists, clear.isHittable else { return false }
            let frame = clear.frame
            defer { previousFrame = frame }
            return previousFrame == frame
        })
        clear.tap()
        let confirm = app.buttons["memoryConfirmClear"].firstMatch
        XCTAssertTrue(waitUntil(5) { confirm.exists && confirm.isHittable })
        confirm.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
    }

    func testMemoryEditorInGermanAndArabic() {
        for language in ["de", "ar"] {
            let app = makeApp(["-resetState", "-demo", "-askMemoryCorrectionFixture", "-tab", "ask"], language: language)
            app.launch()
            let receipt = app.descendants(matching: .any)["memoryChange"].firstMatch
            XCTAssertTrue(receipt.waitForExistence(timeout: 8))
            // The selectable transcript hosts SwiftUI controls. Exercise the action and its result directly.
            let undo = app.buttons["memoryUndo"]
            XCTAssertTrue(undo.waitForExistence(timeout: 5))
            attach(app, name: "memory-receipt-" + language)
            undo.tap()
            XCTAssertTrue(undo.waitForNonExistence(timeout: 5))
            receipt.tap()
            let row = app.buttons["memoryNote-0"]
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            XCTAssertTrue(row.label.contains("Original rule"))
            row.tap()
            checkMemoryKeyboard(app, editing: true)
            XCTAssertTrue(app.buttons["memoryEditCancel"].isHittable)
            attach(app, name: "memory-edit-" + language)
            app.terminate()
        }
    }

    func testMemoryDefinitionNeedsConfirmationAfterChangingSource() {
        for language in ["zh-Hans", "de", "ar"] {
            let app = makeApp(["-resetState", "-demo", "-askMemoryDefinitionFixture", "-tab", "ask"], language: language)
            app.launch()
            let receipt = app.descendants(matching: .any)["memoryChange"].firstMatch
            XCTAssertTrue(receipt.waitForExistence(timeout: 8))
            XCTAssertTrue(app.buttons["memoryUndo"].waitForExistence(timeout: 5))
            receipt.tap()
            let row = app.buttons["memoryNote-0"]
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            XCTAssertTrue(row.label.contains("board_open"))
            row.tap()
            let warning = app.staticTexts["memoryWarning"].firstMatch
            XCTAssertTrue(warning.waitForExistence(timeout: 5))
            checkMemoryKeyboard(app, editing: true)
            let save = app.buttons["memoryEditSave"]
            XCTAssertTrue(save.isEnabled)
            attach(app, name: "memory-changed-source-" + language)
            save.tap()
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            XCTAssertTrue(row.label.contains("board_open"))
            XCTAssertFalse(app.buttons["memoryNote-1"].exists)
            row.tap()
            XCTAssertTrue(save.waitForExistence(timeout: 5))
            XCTAssertFalse(save.isEnabled)
            XCTAssertFalse(warning.exists)
            app.terminate()
        }
    }

    func testMemoryRejectionShowsAVisibleReceiptInsteadOfAnUndo() {
        let app = launch(["-askMemoryRejectedFixture", "-tab", "ask"])
        let warning = app.descendants(matching: .any)["memoryRejected"].firstMatch
        XCTAssertTrue(warning.waitForExistence(timeout: 8))
        XCTAssertTrue(waitUntil(5) { app.frame.contains(warning.frame) && !warning.frame.isEmpty })
        XCTAssertTrue(warning.label.contains("没有保存"))
        XCTAssertFalse(app.buttons["memoryUndo"].exists)
        XCTAssertFalse(app.staticTexts["Use net revenue everywhere"].exists)
        attach(app, name: "memory-rejected")
    }

    private func checkMemoryKeyboard(_ app: XCUIApplication, editing: Bool) {
        let keys = app.keyboards.firstMatch
        let field = app.descendants(matching: .any)[editing ? "memoryEditField" : "memoryField"].firstMatch
        let scope = app.buttons[editing ? "memoryEditScope" : "memoryScope"]
        let save = app.buttons[editing ? "memoryEditSave" : "memoryAdd"]
        XCTAssertTrue(keys.waitForExistence(timeout: 5))
        // An external keyboard leaves an accessibility frame below the screen. Check the visible viewport
        // after the editor settles, including when the software keyboard actually covers the bottom.
        // The first accessibility read can itself take several seconds after a keyboard switch.
        // Always take a second measurement before deciding whether the layout has settled.
        var previous = [field.frame, scope.frame, save.frame]
        XCTAssertTrue(waitUntil(8) {
            let viewport = app.frame
            let top = min(keys.frame.minY, viewport.maxY)
            let frames = [field.frame, scope.frame, save.frame]
            defer { previous = frames }
            return previous == frames && field.isHittable && scope.isHittable &&
                frames.allSatisfy { !$0.isEmpty && viewport.contains($0) && $0.maxY <= top }
        }, "Text, project and save must remain visible above the keyboard")
    }

    private func tapMemoryScope(_ app: XCUIApplication, named label: String) {
        let item = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.tap()
    }

    /// 问问's one sheet: the allowance and a pack at once, the model pushed inside it, the notes opened in place; the
    /// same sheet from the chat and from 设置.
    func testAskSettingsFromHomeChatAndSettings() throws {
        let session = try startFreeStoreKitSession()
        defer { session.clearTransactions() }
        let app = launch(["-askConsented", "-askImageFixture", "-askQuotaFixture", "low", "-askServer", "http://127.0.0.1:1"])
        app.buttons["tab-ask"].tap()
        app.buttons["askQuota"].tap()
        XCTAssertTrue(app.buttons["settingsAskModel"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["askBuyPack"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["memoryAdd"].exists)
        attach(app, name: "ask-panel")
        app.buttons["settingsAskModel"].tap()
        XCTAssertTrue(app.buttons["askProvider-official"].waitForExistence(timeout: 5))
        for provider in ["openai", "anthropic", "gemini", "deepseek", "openrouter", "custom"] {
            XCTAssertTrue(app.buttons["askProvider-" + provider].exists)
        }
        attach(app, name: "ask-providers")
        app.buttons["返回"].tap()
        app.buttons["settingsAskMemory"].tap()
        XCTAssertTrue(app.buttons["memoryAdd"].waitForExistence(timeout: 5))
        attach(app, name: "ask-panel-memory")
        app.buttons["settingsAskMemory"].tap()
        XCTAssertTrue(app.buttons["memoryAdd"].waitForNonExistence(timeout: 5))
        app.buttons["askSettingsClose"].tap()
        app.buttons["askAll"].tap()
        app.buttons["askRecent-0"].tap()
        XCTAssertTrue(app.buttons["askNew"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["askQuota"].exists, "A demo question must not hide the top-up entry")
        app.buttons["askBack"].tap()
        XCTAssertTrue(app.buttons["askQuota"].waitForExistence(timeout: 5))
        app.buttons["tab-today"].tap()
        homeMenu(app, "settings")
        app.buttons["settingsAsk"].tap()
        XCTAssertTrue(app.buttons["settingsAskModel"].waitForExistence(timeout: 5))
        app.buttons["askSettingsClose"].tap()
        XCTAssertTrue(app.buttons["settingsAsk"].waitForExistence(timeout: 5))
    }

    /// Every conversation is in the drawer at the top left, not on the home: each opens in place, and back, the left
    /// edge or 问问's tab again return to the home. The drawer comes out by its button or a swipe to the right, goes by
    /// a swipe back or a tap beside it, searches answers too, comes back out to the whole list and deletes by holding.
    func testAskConversationsFromTheDrawer() {
        let app = launch(["-askConsented", "-askHistoryFixture", "-askServer", "http://127.0.0.1:1"])
        app.buttons["tab-ask"].tap()
        let all = app.buttons["askAll"]
        let recent = app.buttons["askRecent-0"]
        let home = app.buttons["askTasks"]
        XCTAssertTrue(all.waitForExistence(timeout: 5))
        XCTAssertFalse(recent.exists, "the home lists none")
        assertInputCentered(in: app)
        attach(app, name: "ask-home")
        all.tap()
        XCTAssertTrue(recent.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["askRecent-4"].exists)
        attach(app, name: "ask-all")
        recent.tap()
        let back = app.buttons["askBack"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        XCTAssertTrue(recent.waitForNonExistence(timeout: 5), "the drawer goes as the conversation opens")
        attach(app, name: "ask-conversation")
        back.tap()
        XCTAssertTrue(home.waitForExistence(timeout: 5))
        assertInputCentered(in: app)
        attach(app, name: "ask-home-back")
        // The left edge, as on any pushed page.
        all.tap()
        recent.tap()
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        // UIKit enables the interactive pop after the pushed page has finished appearing.
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 1, dy: 0))
        edge.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        XCTAssertTrue(home.waitForExistence(timeout: 5))
        assertInputCentered(in: app)
        // 问问's tab again goes home.
        all.tap()
        recent.tap()
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        app.buttons["tab-ask"].tap()
        XCTAssertTrue(home.waitForExistence(timeout: 5))
        // Pulled out to the right from the home, pushed back to the left.
        let low = app.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.72))
        low.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.72)))
        XCTAssertTrue(recent.waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.72))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.72)))
        XCTAssertTrue(recent.waitForNonExistence(timeout: 5))
        // Found by its answer.
        all.tap()
        let search = app.textFields["askSearch"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("日本")
        XCTAssertTrue(recent.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["askRecent-1"].exists)
        attach(app, name: "ask-search")
        recent.tap()
        XCTAssertTrue(app.staticTexts["收入是从哪些国家来的？"].waitForExistence(timeout: 5))
        back.tap()
        XCTAssertTrue(home.waitForExistence(timeout: 5))
        // Out again, the whole list; a tap beside it puts it away.
        all.tap()
        let last = app.buttons["askRecent-4"]
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.6)).tap()
        XCTAssertTrue(last.waitForNonExistence(timeout: 5))
        // Held, deleted.
        all.tap()
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        last.press(forDuration: 1)
        app.buttons["删除"].tap()
        XCTAssertTrue(last.waitForNonExistence(timeout: 5))
    }

    /// Right to left, the history button and the drawer are on the right, and the drawer goes back that way.
    func testAskDrawerRightToLeft() {
        let app = makeApp(["-resetState", "-demo", "-askConsented", "-askHistoryFixture", "-askServer", "http://127.0.0.1:1"], language: "ar")
        app.launch()
        app.buttons["tab-ask"].tap()
        let all = app.buttons["askAll"]
        XCTAssertTrue(all.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(all.frame.midX, app.frame.midX)
        assertInputCentered(in: app)
        all.tap()
        let recent = app.buttons["askRecent-0"]
        XCTAssertTrue(recent.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(recent.frame.maxX, app.frame.maxX - 30, "the drawer comes in from the right")
        attach(app, name: "ar-ask-drawer")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.72))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.72)))
        XCTAssertTrue(recent.waitForNonExistence(timeout: 5))
    }

    /// 问问's home offers @ chart attachment and project scoping right under the centered input, above the suggested
    /// questions.
    func testAskHomeQuickActions() {
        let app = launch(["-askConsented", "-askHistoryFixture"])
        refresh(app)
        app.buttons["tab-ask"].tap()
        assertInputCentered(in: app)
        XCTAssertTrue(app.staticTexts["askSuggestionsHeader"].waitForExistence(timeout: 5))
        let quickAttach = app.buttons["askQuickAttach"]
        XCTAssertTrue(quickAttach.waitForExistence(timeout: 5))
        let quickScope = app.buttons["askQuickScope"]
        XCTAssertTrue(quickScope.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["askBriefOffer"].exists)
        attach(app, name: "ask-home-a2")

        // @ charts & dashboards opens the attachment picker.
        quickAttach.tap()
        XCTAssertTrue(app.staticTexts["askAttachTitle"].waitForExistence(timeout: 5))
        app.buttons["askAttachClose"].tap()
        XCTAssertTrue(quickScope.waitForExistence(timeout: 5))

        // Picking a project adds its scope chip to the composer.
        quickScope.tap()
        let lumen = app.buttons["Lumen Notes"].firstMatch
        XCTAssertTrue(lumen.waitForExistence(timeout: 5))
        attach(app, name: "ask-project-menu")
        lumen.tap()
        XCTAssertTrue(app.descendants(matching: .any)["askInputChip"].waitForExistence(timeout: 5))
        quickScope.tap()
        XCTAssertTrue(app.buttons["全部项目"].waitForExistence(timeout: 5))
        attach(app, name: "ask-project-menu-selected")
        app.buttons["全部项目"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["askInputChip"].waitForNonExistence(timeout: 5))
    }

    func testAskScopeFromColdStart() {
        let app = makeApp(["-resetState", "-sampleWorkspace", "-tab", "ask"])
        app.launch()
        let scope = app.buttons["askQuickScope"]
        XCTAssertTrue(scope.waitForExistence(timeout: 8))
        let suggestion = app.buttons["askSuggestion-0"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        XCTAssertTrue(suggestion.isEnabled)
        attach(app, name: "ask-before-refresh")
        scope.tap()
        let project = app.buttons["Pocket Ferry"].firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 5))
        attach(app, name: "ask-cold-projects")
        project.tap()
        XCTAssertTrue(app.descendants(matching: .any)["askInputChip"].waitForExistence(timeout: 5))
    }

    func testAskLockedProjectPaywallPreservesSelectionAndDraft() throws {
        let session = try startFreeStoreKitSession()
        defer { session.clearTransactions() }
        for language in ["zh-Hans", "de", "ar"] {
            let app = makeApp(["-resetState", "-sampleWorkspace", "-tab", "ask"], language: language)
            app.launch()
            let menu = app.buttons["askQuickScope"]
            menu.tap()
            tapMenuItem(app, "Pocket Ferry")
            let field = askField(in: app)
            field.tap()
            field.typeText("Draft")
            menu.tap()
            tapMenuItem(app, "Quiet Atlas")
            let perk = app.descendants(matching: .any)["perk-projects"]
            XCTAssertTrue(perk.waitForExistence(timeout: 5), language)
            XCTAssertTrue(perk.isSelected, language)
            app.buttons["closePaywall"].tap()
            XCTAssertTrue(app.staticTexts["Pocket Ferry"].waitForExistence(timeout: 5), language)
            XCTAssertEqual(field.value as? String, "Draft", language)
            XCTAssertFalse(app.buttons["askBack"].exists)
            app.terminate()
        }
    }

    func testAskLockedProjectCanBePickedAfterPurchaseEvenWithNoCredits() throws {
        let session = try startFreeStoreKitSession()
        defer { session.clearTransactions() }
        let app = launchLive(["-tab", "ask", "-askConsented", "-askQuotaFixture", "out", "-askServer", "http://127.0.0.1:1"])
        let field = askField(in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertFalse(field.isEnabled)
        app.buttons["askQuickScope"].tap()
        tapMenuItem(app, "Quiet Atlas")
        let purchase = app.buttons["purchase"]
        XCTAssertTrue(purchase.waitForExistence(timeout: 5))
        app.buttons["plan-ai.snuffle.pro.monthly"].tap()
        XCTAssertTrue(waitUntil(10) { purchase.isEnabled })
        purchase.tap()
        XCTAssertTrue(app.buttons["closePaywall"].waitForNonExistence(timeout: 15))
        XCTAssertTrue(waitUntil(5) { field.isEnabled })
        XCTAssertEqual(session.allTransactions().filter { $0.productIdentifier == "ai.snuffle.pro.monthly" }.count, 1)
        XCTAssertFalse(app.descendants(matching: .any)["askInputChip"].exists, "the purchase leaves the scope unchanged")
        // The native menu can report no accessibility hit point even when visible.
        // Tap the on-screen center and require the real menu, selection and composer to work.
        let scope = app.buttons["askQuickScope"]
        XCTAssertTrue(scope.waitForExistence(timeout: 5))
        let frame = scope.frame
        XCTAssertTrue(app.frame.contains(frame) && !frame.isEmpty)
        attach(app, name: "paywall-return")
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
        tapMenuItem(app, "Quiet Atlas")
        XCTAssertTrue(app.staticTexts["Quiet Atlas"].waitForExistence(timeout: 5))
        attach(app, name: "paywall-unlocked")
        XCTAssertTrue(field.isEnabled)
        XCTAssertFalse(app.buttons["askBack"].exists)
    }

    func testAskKeepsDraftWhenSelectedProjectLosesPro() async throws {
        let session = try SKTestSession(configurationFileNamed: "Products")
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
        defer { session.clearTransactions() }
        _ = try await session.buyProduct(identifier: "ai.snuffle.pro.lifetime", options: [])
        let app = launchLive(["-tab", "ask", "-askServer", "http://127.0.0.1:1"])
        app.buttons["askQuickScope"].tap()
        tapMenuItem(app, "Quiet Atlas")
        let suggestions = app.staticTexts["askSuggestionsHeader"]
        XCTAssertTrue(suggestions.waitForExistence(timeout: 5))
        let purchase = try XCTUnwrap(session.allTransactions().first { $0.productIdentifier == "ai.snuffle.pro.lifetime" })
        try session.refundTransaction(identifier: purchase.identifier)
        XCTAssertTrue(suggestions.waitForNonExistence(timeout: 15), "the selected project just became locked")

        let input = askField(in: app)
        input.tap()
        input.typeText("Keep this question")
        app.buttons["askSend"].tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.staticTexts["开通 Pro 后才能用"].waitForExistence(timeout: 5))
        alert.buttons["好"].tap()
        XCTAssertEqual(input.value as? String, "Keep this question")
        XCTAssertFalse(app.buttons["askConsent"].exists)
        app.buttons["移除"].tap()
        app.buttons["askSend"].tap()
        XCTAssertTrue(app.buttons["askConsent"].waitForExistence(timeout: 5), "the same draft can be sent for all projects")
        app.buttons["askConsent"].tap()
        XCTAssertTrue(app.textViews["Keep this question"].waitForExistence(timeout: 8))
    }

    /// Focusing the keyboard on 问问's home keeps the quick-action pills and suggested questions visible below the
    /// composer instead of hiding them, and keeps the slot aligned when the composer grows while focused.
    func testAskHomeKeepsBelowComposerWhenFocused() { checkAskHomeFocusedLayout(language: "zh-Hans") }
    func testAskHomeFocusedGermanLayout() { checkAskHomeFocusedLayout(language: "de") }
    func testAskHomeFocusedArabicLayout() { checkAskHomeFocusedLayout(language: "ar") }

    private func checkAskHomeFocusedLayout(language: String) {
        let app = makeApp(["-resetState", "-demo", "-askConsented", "-askHistoryFixture", "-tab", "ask"], language: language)
        app.launch()
        let field = askField(in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 5), language)
        tapOnceSettled(field)

        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5), language)
        _ = composerGapAboveKeyboard(in: app)

        let quickAttach = app.buttons["askQuickAttach"]
        let quickScope = app.buttons["askQuickScope"]
        let header = app.staticTexts["askSuggestionsHeader"]
        let suggestion = app.buttons["askSuggestion-0"]
        XCTAssertTrue(quickAttach.waitForExistence(timeout: 5), language)
        XCTAssertTrue(quickScope.exists, language)
        XCTAssertTrue(header.exists, language)
        XCTAssertTrue(suggestion.exists, language)
        XCTAssertGreaterThan(quickAttach.frame.minY, field.frame.maxY, "quick actions must stay below the focused composer (\(language))")
        XCTAssertLessThanOrEqual(quickAttach.frame.maxY, keyboard.frame.minY, "quick actions must remain visible above the keyboard (\(language))")
        attach(app, name: "ask-home-focused-\(language)")

        // Adding a project scope chip while focused grows the composer without overlapping the quick actions.
        quickScope.tap()
        let lumen = app.buttons["Lumen Notes"].firstMatch
        XCTAssertTrue(lumen.waitForExistence(timeout: 5), language)
        lumen.tap()
        XCTAssertTrue(app.descendants(matching: .any)["askInputChip"].waitForExistence(timeout: 5), language)
        let deadline = Date.now.addingTimeInterval(5)
        var gap = CGFloat.greatestFiniteMagnitude
        while Date.now < deadline {
            gap = quickAttach.frame.minY - field.frame.maxY
            if gap > 0, gap < 40 { break }
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.2))
        }
        XCTAssertGreaterThan(gap, 0, "growing focused composer overlapped quick actions (\(language)): \(gap)")
        XCTAssertLessThan(gap, 40, "unexpected gap below focused composer with chip (\(language)): \(gap)")
    }

    /// Returning home after sending a tall attached composer shrinks the home's slot back to the resting input height
    /// instead of leaving a wide gap between the input and the quick actions.
    func testAskHomeSlotRecoversAfterAttachedQuestionSent() {
        let app = launch(["-askConsented", "-askAttachFixture", "-askServer", "http://127.0.0.1:1"])
        app.buttons["tab-ask"].tap()
        let suggestion = app.buttons["askAttachedSuggestion-0"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))

        // Dismiss the keyboard so the home slot adopts the tall attached composer's height at rest.
        if app.keyboards.firstMatch.exists {
            app.buttons["askQuota"].tap()
            app.buttons["askSettingsClose"].tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        }
        let quickAttach = app.buttons["askQuickAttach"]
        XCTAssertTrue(quickAttach.waitForExistence(timeout: 5))

        // Sending clears the attachment while the conversation is open, then going back returns to the empty home.
        suggestion.tap()
        let back = app.buttons["askBack"]
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.tap()

        assertInputCentered(in: app)
        XCTAssertTrue(quickAttach.waitForExistence(timeout: 5))
        let field = askField(in: app)
        let deadline = Date.now.addingTimeInterval(5)
        var gap = CGFloat.greatestFiniteMagnitude
        while Date.now < deadline {
            gap = quickAttach.frame.minY - field.frame.maxY
            if gap > 0, gap < 40 { break }
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.2))
        }
        XCTAssertGreaterThan(gap, 0, "quick actions must sit below the composer")
        XCTAssertLessThan(gap, 40, "stale slot height left a wide gap below the resting composer: \(gap)")
    }

    func testNewChatLiftsComposerAboveKeyboard() {
        let app = launch(["-askConsented", "-askHistoryFixture", "-askServer", "http://127.0.0.1:1"])
        app.buttons["tab-ask"].tap()
        app.buttons["askAll"].tap()
        app.buttons["askRecent-0"].tap()
        app.buttons["askNew"].tap()
        XCTAssertTrue(app.buttons["askTasks"].waitForExistence(timeout: 5))
        let automaticGap = composerGapAboveKeyboard(in: app)
        app.typeText("42")
        let field = askField(in: app)
        XCTAssertEqual(field.value as? String, "42")

        // Dismiss the keyboard, then measure the same home after a direct tap.
        app.buttons["askQuota"].tap()
        app.buttons["askSettingsClose"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        field.tap()
        XCTAssertEqual(composerGapAboveKeyboard(in: app), automaticGap, accuracy: 2)
    }

    func testNewChatFromListWithKeyboardAlreadyOpen() {
        let app = launch(["-askConsented", "-askHistoryFixture", "-askServer", "http://127.0.0.1:1"])
        app.buttons["tab-ask"].tap()
        app.buttons["askAll"].tap()
        app.buttons["askRecent-0"].tap()
        tapOnceSettled(askField(in: app))
        _ = composerGapAboveKeyboard(in: app)

        app.buttons["askNew"].tap()
        XCTAssertTrue(app.buttons["askTasks"].waitForExistence(timeout: 5))
        _ = composerGapAboveKeyboard(in: app)
        app.typeText("42")
        XCTAssertEqual(askField(in: app).value as? String, "42")
    }

    func testAskKeyboardDismissesBySwipingDown() {
        let app = launch(["-askConsented", "-askHistoryFixture", "-askServer", "http://127.0.0.1:1"])
        app.buttons["tab-ask"].tap()
        app.buttons["askAll"].tap()
        app.buttons["askRecent-0"].tap()

        let field = askField(in: app)
        let keyboard = app.keyboards.firstMatch

        // Check the bottom bar separately from the side rail, which stays mounted while typing.
        let today = app.buttons["tab-today"]
        let refresh = app.descendants(matching: .any)["refreshButton"].firstMatch
        let bottomBar = abs(today.frame.midY - app.buttons["tab-ask"].frame.midY) < 1
        // 1. Swiping down directly from the composer dismisses the keyboard.
        tapOnceSettled(field)
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        if bottomBar {
            XCTAssertTrue(today.waitForNonExistence(timeout: 5))
            XCTAssertFalse(refresh.exists)
        }
        let onComposer = field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        onComposer.press(forDuration: 0.05, thenDragTo: onComposer.withOffset(CGVector(dx: 0, dy: 90)))
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5), "swiping down on the composer should dismiss the keyboard")

        XCTAssertTrue(today.waitForExistence(timeout: 5))
        XCTAssertTrue(refresh.waitForExistence(timeout: 5))

        // 2. Swiping up in the transcript keeps the keyboard open; a short downward swipe in the transcript dismisses it.
        tapOnceSettled(field)
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        let midTranscript = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.28))
        midTranscript.press(forDuration: 0.05, thenDragTo: midTranscript.withOffset(CGVector(dx: 0, dy: -60)))
        XCTAssertTrue(keyboard.exists, "swiping up in the transcript should keep the keyboard open")
        midTranscript.press(forDuration: 0.05, thenDragTo: midTranscript.withOffset(CGVector(dx: 0, dy: 70)))
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5), "swiping down in the transcript should dismiss the keyboard")

        // 3. Tapping blank space in the conversation dismisses the keyboard.
        tapOnceSettled(field)
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        // Aim above the cat, in the conversation column, clear of either side rail.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
            .withOffset(CGVector(dx: 0, dy: -72)).tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5), "tapping blank space in the conversation should dismiss the keyboard")
        if !bottomBar {
            let mic = app.buttons["askMic"]
            XCTAssertTrue(waitUntil(3) { mic.frame.maxY >= refresh.frame.midY }, "the composer settles beside the rail's refresh button")
        }

        // 4. On 问问 home, swiping down on the composer dismisses the keyboard too.
        app.buttons["askNew"].tap()
        XCTAssertTrue(app.buttons["askTasks"].waitForExistence(timeout: 5))
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        let onHomeComposer = field.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        onHomeComposer.press(forDuration: 0.05, thenDragTo: onHomeComposer.withOffset(CGVector(dx: 0, dy: 90)))
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5), "swiping down on the home composer should dismiss the keyboard")
    }

    /// A long question shows its first lines in its bubble and opens to the rest in place; a short one has nothing to
    /// open.
    func testAskLongQuestionFolds() {
        let app = launch(["-askConsented", "-askServer", "http://127.0.0.1:1"])
        app.buttons["tab-ask"].tap()
        let input = app.textFields["askInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("今天哪个产品新增最多？")
        app.buttons["askSend"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["askAnswer"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["askQuestionFold"].exists)
        input.tap()
        input.typeText(String(repeating: "新增用户为什么下降了？是商店排名掉了，还是投放停了？", count: 8))
        app.buttons["askSend"].tap()
        app.buttons["askConsent"].tap()
        let fold = app.buttons["askQuestionFold"]
        XCTAssertTrue(fold.waitForExistence(timeout: 10))
        XCTAssertEqual(fold.label, "展开")
        let folded = fold.frame.minY
        attach(app, name: "ask-question-folded")
        fold.tap()
        XCTAssertTrue(app.buttons["askQuestionFold"].wait(for: \.label, toEqual: "收起", timeout: 3))
        XCTAssertGreaterThan(fold.frame.minY, folded + 40, "the whole question shows")
        attach(app, name: "ask-question-open")
        fold.tap()
        XCTAssertTrue(app.buttons["askQuestionFold"].wait(for: \.label, toEqual: "展开", timeout: 3))
    }

    /// Both agent replies and user questions support long-press text selection, and tapping empty space or switching
    /// tabs dismisses the selection cleanly.
    func testAskTextSelectionAndDismissal() { checkAskTextSelection(language: "zh-Hans", copyLabel: "拷贝") }
    func testAskTextSelectionGermanLayout() { checkAskTextSelection(language: "de", copyLabel: "Kopieren") }
    func testAskTextSelectionArabicLayout() { checkAskTextSelection(language: "ar", copyLabel: "نسخ") }

    private func checkAskTextSelection(language: String, copyLabel: String) {
        let app = makeApp(["-resetState", "-demo", "-askConsented", "-tab", "ask", "-askServer", "http://127.0.0.1:1"], language: language)
        app.launch()
        let suggestion = app.buttons["askSuggestion-0"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5), language)
        suggestion.tap()

        let answer = app.descendants(matching: .any)["askAnswer"].firstMatch
        let question = app.descendants(matching: .any)["askQuestion"].firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 10), language)
        XCTAssertTrue(question.waitForExistence(timeout: 5), language)

        let copy = app.menuItems[copyLabel]
        let blankSpace = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))

        // 1. Long-pressing the agent reply selects text and opens the native edit menu.
        answer.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).press(forDuration: 0.9)
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "agent reply should offer \(copyLabel) on long press (\(language))")
        attach(app, name: "ask-answer-selected-\(language)")

        // Tapping blank space dismisses the agent reply selection.
        blankSpace.tap()
        XCTAssertTrue(copy.waitForNonExistence(timeout: 5), "tapping blank space should dismiss agent selection (\(language))")

        // 2. Long-pressing the user bubble selects text tightly inside the bubble.
        question.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.9)
        XCTAssertTrue(copy.waitForExistence(timeout: 5), "user bubble should offer \(copyLabel) on long press (\(language))")
        attach(app, name: "ask-question-selected-\(language)")

        // Tapping blank space dismisses the user bubble selection.
        blankSpace.tap()
        XCTAssertTrue(copy.waitForNonExistence(timeout: 5), "tapping blank space should dismiss question selection (\(language))")

        // 3. Switching to another tab and back clears any active selection.
        question.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.9)
        XCTAssertTrue(copy.waitForExistence(timeout: 5), language)
        app.buttons["tab-today"].tap()
        app.buttons["tab-ask"].tap()
        XCTAssertTrue(answer.waitForExistence(timeout: 5), language)
        XCTAssertFalse(copy.exists, "switching tabs should clear text selection (\(language))")
        attach(app, name: "ask-selection-cleared-\(language)")
    }

    /// The first send opens consent; dismissing stays put, accepting resumes once and persists.
    /// A project's 问一问 leads each question with which way it points, and 问点别的 with 问问's bubble.
    func testProjectAskSection() {
        let app = launch()
        let card = app.buttons["card-Pocket Ferry"]
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        if card.frame.midY >= app.buttons["refreshButton"].frame.minY { app.swipeUp() }
        card.tap()
        let other = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '问点别的'")).firstMatch
        for _ in 0..<6 where !(other.exists && other.frame.maxY < app.buttons["refreshButton"].frame.minY) { app.swipeUp() }
        XCTAssertTrue(other.waitForExistence(timeout: 5))
        attach(app, name: "project-ask-section")
        other.tap()
        XCTAssertTrue(app.buttons["tab-ask"].isSelected)
    }

    /// A clean install follows the review instructions. Only the billing endpoint is available.
    func testDemoTopUpBeforeAIConsent() async throws {
        let session = try startFreeStoreKitSession()
        defer { session.clearTransactions() }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "demo-billing-test")
        let ready = expectation(description: "Billing listener ready")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            Self.respondToBilling(connection)
        }
        listener.start(queue: queue)
        defer { listener.cancel() }
        await fulfillment(of: [ready], timeout: 5)
        let port = try XCTUnwrap(listener.port)
        let app = makeApp(["-resetState", "-askServer", "http://127.0.0.1:\(port.rawValue)"])
        app.launch()
        app.buttons["tryDemo"].tap()
        app.buttons["tab-ask"].tap()
        let bolt = app.buttons["askQuota"]
        XCTAssertTrue(bolt.waitForExistence(timeout: 5))
        attach(app, name: "demo-ask-entry")
        app.buttons["askSuggestion-0"].tap()
        XCTAssertTrue(app.buttons["askNew"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["askConsent"].exists)
        bolt.tap()
        let pack = app.buttons["askBuyPack"]
        XCTAssertTrue(pack.waitForExistence(timeout: 15))
        XCTAssertTrue(pack.isEnabled && pack.isHittable)
        XCTAssertFalse(app.buttons["askRevokeConsent"].exists)
        attach(app, name: "demo-top-up")
        pack.tap()
        XCTAssertTrue(app.staticTexts["已加上"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["加油包（不过期）"].exists)
        XCTAssertEqual(session.allTransactions().filter { $0.productIdentifier == "ai.snuffle.ask.pack" }.count, 1)
        attach(app, name: "demo-credited")
    }

    /// Echo the local StoreKit test transaction ID in the account response, like the relay after verification.
    nonisolated private static func respondToBilling(_ connection: NWConnection, sample: Bool = false, buffer: Data = Data()) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { chunk, _, done, error in
            guard let chunk, error == nil, buffer.count < 1048576 else { connection.cancel(); return }
            let data = buffer + chunk
            guard let split = data.range(of: Data("\r\n\r\n".utf8)),
                  let body = try? JSONSerialization.jsonObject(with: data[split.upperBound...]) as? [String: Any] else {
                if done { connection.cancel() } else { respondToBilling(connection, sample: sample, buffer: data) }
                return
            }
            if sample, data.starts(with: "POST /api/v1/ask/model ".utf8) {
                XCTAssertEqual(body["feature"] as? String, "sample_ask")
                let request = String(decoding: data[split.upperBound...], as: UTF8.self)
                XCTAssertTrue(request.contains("Custom sample question") && request.contains("Lumen Notes"))
                let event = #"{"type":"response.completed","response":{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"{\"answer\":\"Sample relay answer\"}"}]}]}}"#
                let payload = "event: response.completed\ndata: \(event)\n\nevent: snuffle.done\ndata: {}\n\n"
                let header = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nContent-Length: \(payload.utf8.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data((header + payload).utf8), completion: .contentProcessed { _ in connection.cancel() })
                return
            }
            guard let packs = body["packs"] as? [String] else { connection.cancel(); XCTFail("Unexpected endpoint"); return }
            XCTAssertTrue(data.starts(with: "POST /api/v1/ask/account ".utf8))
            XCTAssertTrue(Set(body.keys).isSubset(of: ["appTransaction", "dayStart", "entitlement", "packs"]))
            let ids = packs.compactMap { jws -> String? in
                let parts = jws.split(separator: ".")
                guard parts.count >= 2 else { return nil }
                var encoded = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
                while !encoded.count.isMultiple(of: 4) { encoded += "=" }
                guard let bytes = Data(base64Encoded: encoded),
                      let payload = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                      let id = payload["transactionId"] else { return nil }
                return String(describing: id)
            }
            let reply: [String: Any] = [
                "plan": "free", "state": "ok", "proMultiple": 10, "features": [String: String](),
                "tasks": 0, "byok": false, "resetsAt": "2099-01-01T00:00:00Z", "redeemed": ids,
                "credits": ["left": 200, "allowance": 200, "today": 0, "bonus": ids.count * 500, "pack": 500]
            ]
            guard let json = try? JSONSerialization.data(withJSONObject: reply) else { connection.cancel(); return }
            let header = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(json.count)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(header.utf8) + json, completion: .contentProcessed { _ in connection.cancel() })
        }
    }

    func testDemoTopUpLayouts() throws {
        let session = try startFreeStoreKitSession()
        defer { session.clearTransactions() }
        for language in ["en", "de", "ar"] {
            let app = makeApp(["-resetState", "-demo", "-askQuotaFixture", "ok", "-tab", "ask",
                               "-askServer", "http://127.0.0.1:1"], language: language)
            app.launch()
            app.buttons["askQuota"].tap()
            let pack = app.buttons["askBuyPack"]
            XCTAssertTrue(pack.waitForExistence(timeout: 10))
            if !pack.isHittable { app.swipeUp() }
            XCTAssertTrue(pack.isHittable, language)
            attach(app, name: "demo-top-up-" + language)
            app.terminate()
        }
    }

    func testDemoAskAnswersLocallyAndKeepsLiveConsentSeparate() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let ready = expectation(description: "Ask listener ready")
        let calledRelay = expectation(description: "Demo contacted the Ask relay")
        calledRelay.isInverted = true
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.newConnectionHandler = { connection in
            calledRelay.fulfill()
            connection.cancel()
        }
        listener.start(queue: DispatchQueue(label: "demo-ask-test"))
        defer { listener.cancel() }
        await fulfillment(of: [ready], timeout: 5)
        let port = try XCTUnwrap(listener.port)
        let app = launch(["-sampleWorkspace", "-askServer", "http://127.0.0.1:\(port.rawValue)"])
        app.buttons["tab-ask"].tap()
        app.buttons["askSuggestion-0"].tap()
        let answer = app.staticTexts["sampleAnalysis"].firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["askConsent"].exists)
        XCTAssertFalse(app.buttons["askRateDown"].exists)
        attach(app, name: "ask-demo-local")
        let more = app.buttons["订单量也变了吗？"]
        if !more.isHittable { app.swipeUp() }
        more.tap()
        XCTAssertTrue(app.textViews["订单量也变了吗？"].waitForExistence(timeout: 5))
        let input = askField(in: app)
        tapOnceSettled(input)
        input.typeText("Follow-up question")
        app.buttons["askSend"].tap()
        XCTAssertTrue(app.buttons["askConsentDecline"].waitForExistence(timeout: 5))
        attach(app, name: "ask-demo-consent")
        app.buttons["askConsentDecline"].tap()
        XCTAssertTrue(app.buttons["askConsent"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, "Follow-up question")
        app.buttons["askBack"].tap()
        app.buttons["tab-today"].tap()
        app.buttons["leaveDemo"].tap()
        app.buttons["tab-ask"].tap()
        XCTAssertFalse(app.buttons["askAll"].exists, "demo history belongs to demo mode")
        XCTAssertFalse(answer.exists)
        app.buttons["askSuggestion-0"].tap()
        XCTAssertTrue(app.buttons["askConsent"].waitForExistence(timeout: 5), "live questions still need consent")
        await fulfillment(of: [calledRelay], timeout: 1)
    }

    func testDemoAskReplyInGermanAndArabic() {
        for language in ["de", "ar"] {
            let app = makeApp(["-resetState", "-demo", "-askConsented", "-askQuotaFixture", "out",
                               "-tab", "ask", "-askServer", "http://127.0.0.1:1"], language: language)
            app.launch()
            app.buttons["askSuggestion-0"].tap()
            XCTAssertTrue(app.staticTexts["sampleAnalysis"].waitForExistence(timeout: 8), language)
            XCTAssertFalse(app.buttons["askConsent"].exists)
            attach(app, name: "ask-demo-" + language)
            app.terminate()
        }
    }

    func testSampleReviewAndComparison() {
        let app = launch(["-tab", "ask", "-askServer", "http://127.0.0.1:1"])
        XCTAssertTrue(app.buttons["askSuggestion-1"].waitForExistence(timeout: 8))
        attach(app, name: "sample-questions")
        app.buttons["askSuggestion-1"].tap()
        let reply = app.buttons["reply-d1"]
        XCTAssertTrue(reply.waitForExistence(timeout: 8))
        attach(app, name: "sample-review")
        if !reply.isHittable { app.swipeUp() }
        reply.tap()
        let editor = app.textViews["replyText"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        XCTAssertTrue((editor.value as? String)?.contains("notebooks") == true)
        editor.typeText(" Thanks!")
        let publish = app.buttons["publishReply"]
        XCTAssertEqual(publish.label, "模拟发送")
        attach(app, name: "sample-editor")
        publish.tap()
        XCTAssertTrue(publish.waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Thanks!'")).firstMatch.waitForExistence(timeout: 5))
        app.buttons["askBack"].tap()
        let compare = app.buttons["askSuggestion-2"]
        XCTAssertTrue(compare.waitForExistence(timeout: 8))
        tapOnceSettled(compare)
        let connect = app.buttons["sampleConnect"]
        XCTAssertTrue(connect.waitForExistence(timeout: 8))
        attach(app, name: "sample-comparison")
        if !connect.isHittable { app.swipeUp() }
        connect.tap()
        XCTAssertTrue(app.buttons["posthogSignIn"].waitForExistence(timeout: 8))
        attach(app, name: "sample-connect")
    }

    func testApprovedSampleQuestionUsesIsolatedRelay() async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "sample-model-test")
        let ready = expectation(description: "Sample listener ready")
        listener.stateUpdateHandler = { if case .ready = $0 { ready.fulfill() } }
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            Self.respondToBilling(connection, sample: true)
        }
        listener.start(queue: queue)
        defer { listener.cancel() }
        await fulfillment(of: [ready], timeout: 5)
        let port = try XCTUnwrap(listener.port)
        let app = launch(["-tab", "ask", "-askServer", "http://127.0.0.1:\(port.rawValue)"])
        let input = askField(in: app)
        tapOnceSettled(input)
        input.typeText("Custom sample question")
        app.buttons["askSend"].tap()
        app.buttons["askConsent"].tap()
        XCTAssertTrue(app.textViews["Sample relay answer"].waitForExistence(timeout: 15))
        tapOnceSettled(input)
        input.typeText("Next question")
        app.buttons["askSend"].tap()
        XCTAssertTrue(app.buttons["askConsent"].waitForExistence(timeout: 6))
    }

    func testSampleApprovalRequiredAgainOnRetry() {
        let app = launch(["-askConsented", "-tab", "ask", "-askServer", "http://127.0.0.1:1"])
        let field = askField(in: app)
        tapOnceSettled(field)
        field.typeText("Which day?")
        app.buttons["askSend"].tap()
        app.buttons["askConsent"].tap()
        let retry = app.buttons["askRetry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 12))
        retry.tap()
        XCTAssertTrue(app.buttons["askConsent"].waitForExistence(timeout: 5))
    }

    func testAskConsentProviderLayouts() {
        for language in ["en", "de", "ar"] {
            let app = makeApp(["-resetState", "-sampleWorkspace", "-tab", "ask",
                               "-askServer", "http://127.0.0.1:1"], language: language)
            app.launch()
            app.buttons["askSuggestion-0"].tap()
            let text = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'OpenAI' AND label CONTAINS 'Anthropic'")).firstMatch
            XCTAssertTrue(text.waitForExistence(timeout: 8), language)
            XCTAssertTrue(app.buttons["askConsent"].isHittable, language)
            XCTAssertTrue(app.buttons["askConsentDecline"].isHittable, language)
            attach(app, name: "ask-ai-consent-" + language)
            app.terminate()
        }
    }

    func testAskWaitsForConsent() {
        let app = launchLive(["-askServer", "http://127.0.0.1:1"])
        app.buttons["tab-ask"].tap()
        let allow = app.buttons["askConsent"]
        let suggestion = app.buttons["askSuggestion-0"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        XCTAssertFalse(allow.exists)
        suggestion.tap()
        XCTAssertTrue(allow.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["问问使用 OpenAI 或 Anthropic 的模型。提问时，我们会将回答所需的内容（你的问题、相关数据和所选图片）发送给相应服务商。"].exists)
        attach(app, name: "ask-ai-consent")
        app.buttons["数据与服务商"].tap()
        XCTAssertTrue(app.buttons["收起详情"].waitForExistence(timeout: 5))
        attach(app, name: "ask-ai-details")
        app.buttons["askConsentDecline"].tap()
        XCTAssertTrue(allow.waitForNonExistence(timeout: 5))
        suggestion.tap()
        allow.tap()
        XCTAssertTrue(app.buttons["askNew"].waitForExistence(timeout: 8))
        app.buttons["askBack"].tap()
        suggestion.tap()
        XCTAssertTrue(app.buttons["askNew"].waitForExistence(timeout: 8))
        XCTAssertFalse(allow.exists)
    }

    func testAskConsentWithdrawalPersistsAndGatesRetry() {
        let app = launchLive(["-askConsented", "-askServer", "http://127.0.0.1:1", "-tab", "ask"])
        app.buttons["askSuggestion-0"].tap()
        XCTAssertTrue(app.buttons["askRetry"].waitForExistence(timeout: 15))
        app.buttons["askBack"].tap()
        app.buttons["askQuota"].tap()
        let revoke = app.buttons["askRevokeConsent"]
        revoke.tap()
        app.alerts.buttons["取消"].tap()
        XCTAssertTrue(revoke.isHittable)
        revoke.tap()
        app.alerts.buttons["askConfirmRevoke"].firstMatch.tap()
        XCTAssertTrue(revoke.waitForNonExistence(timeout: 5))

        app.terminate()
        let reopened = makeApp(["-sampleWorkspace", "-askServer", "http://127.0.0.1:1", "-tab", "ask"])
        reopened.launch()
        reopened.buttons["askAll"].tap()
        reopened.buttons["askRecent-0"].tap()
        reopened.buttons["askRetry"].tap()
        let allow = reopened.buttons["askConsent"]
        XCTAssertTrue(allow.waitForExistence(timeout: 5))
        reopened.buttons["askConsentDecline"].tap()
        reopened.buttons["askRetry"].tap()
        allow.tap()
        XCTAssertTrue(reopened.buttons["askRetry"].waitForExistence(timeout: 15))
        reopened.buttons["askBack"].tap()
        reopened.buttons["askQuota"].tap()
        XCTAssertTrue(reopened.buttons["askRevokeConsent"].waitForExistence(timeout: 5))
    }

    func testAskWithdrawalInGermanAndArabic() {
        for language in ["de", "ar"] {
            let app = makeApp(["-resetState", "-demo", "-askConsented", "-askServer", "http://127.0.0.1:1", "-tab", "ask"], language: language)
            app.launch()
            app.buttons["askQuota"].tap()
            let revoke = app.buttons["askRevokeConsent"]
            XCTAssertTrue(revoke.isHittable)
            revoke.tap()
            let confirm = app.alerts.buttons["askConfirmRevoke"].firstMatch
            XCTAssertTrue(confirm.waitForExistence(timeout: 5))
            attach(app, name: "ask-withdrawal-" + language)
            confirm.tap()
            XCTAssertTrue(revoke.waitForNonExistence(timeout: 5))
            app.terminate()
        }
    }

    func testAskPhotoMenuCameraAndPickerCancellation() {
        let app = makeApp(["-resetState", "-demo"])
        app.resetAuthorizationStatus(for: .camera)
        app.launch()
        app.buttons["tab-ask"].tap()
        let add = app.buttons["askAddAttachment"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        attach(app, name: "ask-attachment-composer")
        add.tap()
        XCTAssertTrue(app.buttons["从相册选"].exists)
        attach(app, name: "ask-attachment-menu")
        app.buttons["拍照"].tap()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let permission = springboard.alerts.firstMatch
        XCTAssertTrue(permission.waitForExistence(timeout: 3))
        let deny = permission.buttons.element(boundBy: 0)
        deny.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(permission.waitForNonExistence(timeout: 3))

        func dismissDenial(_ name: String) {
            let alert = app.alerts.firstMatch
            XCTAssertTrue(alert.waitForExistence(timeout: 5))
            XCTAssertTrue(alert.buttons["设置"].isHittable)
            attach(app, name: name)
            alert.buttons["好"].tap()
            XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
        }
        dismissDenial("ask-camera-first-denial")
        add.tap()
        app.buttons["拍照"].tap()
        dismissDenial("ask-camera-already-denied")
        add.tap()
        app.buttons["从相册选"].tap()
        let picker = app.otherElements["PHPickerViewController"]
        let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["取消", "Cancel", "关闭", "Close"])).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 10), picker.debugDescription)
        cancel.tap()
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["askSend"].exists)
    }

    /// Runs with a seeded simulator library. The photo is held at the consent gate, so no account is needed.
    func testAskSelectRemoveAndSendPhotoWithoutText() throws {
        let app = launchLive(["-askServer", "http://127.0.0.1:1"])
        app.buttons["tab-ask"].tap()
        let add = app.buttons["askAddAttachment"]
        func selectPhotos(_ count: Int) throws {
            add.tap()
            app.buttons["从相册选"].tap()
            let assets = app.images.matching(identifier: "PXGGridLayout-Info")
            let first = assets.firstMatch
            XCTAssertTrue(first.waitForExistence(timeout: 45), app.debugDescription)
            try XCTSkipUnless(assets.count >= count, "This check needs ten photos in the simulator library")
            // The out-of-process picker reports its tile frames even on runtimes where XCTest
            // cannot derive a hittable point for the image accessibility element.
            for i in 0..<count {
                let frame = assets.element(boundBy: i).frame
                app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
            }
            let done = app.buttons.matching(NSPredicate(
                format: "identifier != %@ AND label MATCHES[c] %@",
                "homeAddProject", "(添加|Add|完成|Done|确定|好)([ (（].*)?"
            )).firstMatch
            XCTAssertTrue(done.waitForExistence(timeout: 5), app.debugDescription)
            done.tap()
        }
        try selectPhotos(1)
        let remove = app.buttons.matching(identifier: "askRemovePhoto").firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["askSend"].isEnabled)
        attach(app, name: "ask-photo-draft")
        app.buttons["askImage-1"].tap()
        XCTAssertTrue(app.buttons["askImageClose"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["askPictureCopy"].exists)
        attach(app, name: "ask-single-preview")
        app.pinch(withScale: 2, velocity: 1)
        attach(app, name: "ask-single-pinch")
        app.buttons["askImageClose"].tap()
        remove.tap()
        XCTAssertFalse(app.buttons["askSend"].exists)
        try selectPhotos(5)
        let send = app.buttons["askSend"]
        func waitForCount(_ count: Int) {
            let loaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == %d", count),
                                                   object: app.buttons.matching(identifier: "askRemovePhoto"))
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: send)
            XCTAssertEqual(XCTWaiter.wait(for: [loaded, ready], timeout: 30), .completed)
        }
        waitForCount(5)
        try selectPhotos(5)
        waitForCount(10)
        add.tap()
        XCTAssertFalse(app.buttons["拍照"].isEnabled)
        XCTAssertFalse(app.buttons["从相册选"].isEnabled)
        app.buttons["askAttach"].tap()
        let closePicker = app.buttons["askAttachClose"]
        XCTAssertTrue(closePicker.waitForExistence(timeout: 5))
        closePicker.tap()
        XCTAssertTrue(closePicker.waitForNonExistence(timeout: 5))
        attach(app, name: "ask-multiple-photos")
        app.buttons["askSend"].tap()
        XCTAssertTrue(app.buttons["askConsent"].waitForExistence(timeout: 5))
        app.buttons["askConsentDecline"].tap()
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        app.buttons["askSend"].tap()
        app.buttons["askConsent"].tap()
        XCTAssertTrue(app.buttons.matching(identifier: "askSentPhoto").firstMatch.waitForExistence(timeout: 12))
        XCTAssertFalse(remove.exists)
        attach(app, name: "ask-sent-deck")
        app.buttons["askSentPhoto"].firstMatch.tap()
        XCTAssertTrue(app.buttons["askImageClose"].waitForExistence(timeout: 5))
        app.swipeLeft()
        XCTAssertEqual(app.staticTexts["askImagePosition"].label, "2 / 10")
        attach(app, name: "ask-sent-gallery")
    }

    func testAskComparisonTilesAndBarsInGermanAndArabic() throws {
        for (language, baseline, flat) in [("de", "Gleicher Wochentag in der Vorwoche", "Unverändert"),
                                           ("ar", "اليوم نفسه من الأسبوع السابق", "دون تغيير")] {
            let replay = #"""
            [{"question":"A / B","draft":"3268[1] · 6[2]","steps":[{
              "id":"counts","title":"A / B","source":"posthog","searching":false,"done":true,
              "visual":{"kind":"bars","money":false,"partialLast":false,"points":[
                {"label":"Oak","value":10001,"previous":10000},{"label":"Pine","value":4,"previous":8}]}
            }],"answer":{"answer":"3268[1] · 6[2]","charts":["counts"],"cards":[
              {"label":"A","value":3268,"previous":2897,"previousLabel":"\#(baseline)","format":"count","source":"context"},
              {"label":"B","value":6,"previous":6,"previousLabel":"\#(baseline)","format":"count","source":"context"}
            ]}}]
            """#
            let file = FileManager.default.temporaryDirectory.appending(path: "ask-comparison-\(UUID().uuidString).json")
            try Data(replay.utf8).write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            let app = makeApp(["-resetState", "-demo", "-askConsented", "-tab", "ask", "-askReplay", file.path,
                               "-askServer", "http://127.0.0.1:1"], language: language)
            app.launch()
            let first = app.buttons["askCard-1"].firstMatch
            let second = app.buttons["askCard-2"].firstMatch
            XCTAssertTrue(first.waitForExistence(timeout: 22) && second.exists)
            XCTAssertTrue(first.label.contains("▲") && first.label.contains(baseline), first.label)
            XCTAssertTrue(second.label.contains(flat), second.label)
            let (left, right) = language == "ar" ? (second.frame, first.frame) : (first.frame, second.frame)
            XCTAssertGreaterThanOrEqual(left.minX, app.frame.minX)
            XCTAssertLessThanOrEqual(left.maxX, right.minX)
            XCTAssertLessThanOrEqual(right.maxX, app.frame.maxX)
            for (name, change) in [("Oak", flat), ("Pine", "▼")] {
                let row = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", name, change))
                XCTAssertTrue(row.firstMatch.waitForExistence(timeout: 5))
            }
            attach(app, name: "ask-comparisons-\(language)")
        }
    }

    func testAskRevenueBaseline() throws { try checkRevenueBaseline(language: "zh-Hans") }
    func testAskRevenueBaselineGerman() throws { try checkRevenueBaseline(language: "de") }
    func testAskRevenueBaselineArabic() throws { try checkRevenueBaseline(language: "ar") }

    /// One offline snapshot of the demo project. Changing the comparison must update
    /// both the displayed values and the removable condition for the next message.
    private func checkRevenueBaseline(language: String) throws {
        let replay = #"""
        [{"question":"Dec 1","draft":"$144","steps":[{
          "id":"sales","title":"USD","source":"posthog","searching":false,"done":true,
          "projectId":"6B2B6E8A-0B4E-4F7A-9C1D-5E0B6B5D1A01","name":"r1",
          "visual":{"kind":"bars","money":true,"currency":"USD","partialLast":false,"split":"plan",
            "points":[{"label":"Pro","previous":210,"value":124},{"label":"Plus","previous":13,"value":20}],
            "alternateRevenue":{"current":"2026-12-01","compared":"2026-11-24","sameWeekday":true,
              "currency":"USD","source":"posthog","amount":144,"baseline":110,
              "points":[{"label":"Pro","previous":80,"value":124},{"label":"Plus","previous":30,"value":20}]}
          }
        }],"answer":{"answer":"$144\n[[chart1]]","charts":["sales"],
          "exploration":{"callId":"sales","panel":{"style":"change","labels":["11/30","12/1"],"money":true,
            "currency":"USD","partialLast":false,"rows":[{"label":"Pro","values":[210,124],"delta":-86},
            {"label":"Plus","values":[13,20],"delta":7}]}}}}]
        """#
        let file = FileManager.default.temporaryDirectory.appending(path: "ask-revenue-\(UUID().uuidString).json")
        try Data(replay.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let app = makeApp(["-resetState", "-demo", "-askConsented", "-tab", "ask", "-askReplay", file.path,
                           "-askServer", "http://127.0.0.1:1"], language: language)
        app.launch()
        let choose = app.buttons["askOtherBaseline"].firstMatch
        XCTAssertTrue(choose.waitForExistence(timeout: 22))
        if !choose.isHittable { app.swipeUp() }
        choose.tap()
        let restore = app.buttons["askRestoreBaseline"].firstMatch
        XCTAssertTrue(restore.waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["askRemoveSelection"].exists)
        attach(app, name: "ask-alternative-\(language)")
        if language == "zh-Hans" {
            let row = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "Pro,", "44"))
            XCTAssertEqual(row.count, 1, "Each comparison row is one accessibility element")
            let share = app.buttons["askShare"].firstMatch
            if !share.isHittable { app.swipeUp() }
            share.tap()
            XCTAssertTrue(app.buttons["shareSave"].waitForExistence(timeout: 8))
            attach(app, name: "ask-alternative-share")
            app.buttons["shareClose"].tap()
            XCTAssertTrue(restore.waitForExistence(timeout: 6))
            let add = app.buttons["askAttachChart"].firstMatch
            if !add.isHittable { app.swipeDown() }
            add.tap()
            let filter = app.buttons["askRemoveSelection"].firstMatch
            XCTAssertTrue(filter.waitForExistence(timeout: 4))
            XCTAssertTrue(filter.label.contains("24"), filter.label)
            attach(app, name: "ask-selected-baseline")
            filter.tap()
            XCTAssertFalse(filter.exists)
        }
        if !restore.isHittable { app.swipeUp() }
        restore.tap()
        XCTAssertTrue(choose.waitForExistence(timeout: 4))
        XCTAssertFalse(restore.exists)
    }

    func testAskExplorationDays() { checkAskPanelDays(language: "zh-Hans") }
    func testAskExplorationGermanLayout() { checkAskPanelDays(language: "de") }
    func testAskExplorationArabicLayout() { checkAskPanelDays(language: "ar") }

    private func panel(_ style: String, language: String = "zh-Hans") -> XCUIApplication {
        let question: String
        let answer: String
        switch (style, language) {
        case ("days", "de"):
            question = "Woher kamen die neuen Nutzer am 6. März?"
            answer = "An jedem vollen Tag gab es auf iOS mehr neue Nutzer als auf Android."
        case ("days", "ar"), ("fortnight", "ar"):
            question = "من أين أتى المستخدمون الجدد في 6 مارس؟"
            answer = "كان عدد المستخدمين الجدد على iOS أكبر من عددهم على Android في كل يوم مكتمل."
        case ("days", _), ("history", _):
            question = "3 月 6 日的新增用户从哪来？"
            answer = "前六个完整日里，iOS 的新增都高于 Android。"
        case ("change", _):
            question = ""
            answer = "iOS 收入在涨，Android 下降了一些。"
        case ("rates", "de"):
            question = ""
            answer = "Nach sieben Tagen kommen auf iOS mehr neue Nutzer zurück als auf Android."
        case ("rates", "ar"):
            question = ""
            answer = "بعد سبعة أيام يعود على iOS عدد أكبر من المستخدمين الجدد مقارنة بـ Android."
        case ("rates", _):
            question = ""
            answer = "第 7 天 iOS 留得更好，第 1 天两端差不多。"
        case ("versus", _):
            question = ""
            answer = "两端都是打开最多，Android 登录的人更多。"
        case ("split", _):
            question = ""
            answer = "直接访问带来的新用户最多。"
        default:
            question = ""
            answer = "863 人首次打开，112 人开始试用。"
        }
        let app = makeApp(["-resetState", "-demo", "-askConsented", "-tab", "ask",
                           "-askPanelFixture", style, "-askPanelQuestion", question, "-askPanelAnswer", answer], language: language)
        app.launch()
        return app
    }

    private func checkAskPanelDays(language: String) {
        let app = panel("days", language: language)
        let reading = app.descendants(matching: .any)["askDayReading"].firstMatch
        XCTAssertTrue(reading.waitForExistence(timeout: 7))
        XCTAssertTrue(reading.label.contains("394") && reading.label.contains("271"), reading.label)
        attach(app, name: "ask-days-\(language)")
        let day = app.buttons["askDayColumn-2"].firstMatch
        if !day.isHittable { app.swipeUp() }
        day.tap()
        XCTAssertTrue(reading.label.contains("239") && reading.label.contains("148"), reading.label)
        let detail = app.buttons["askPanelDetail"].firstMatch
        if !detail.isHittable { app.swipeUp() }
        detail.tap()
        XCTAssertTrue(app.staticTexts["askPanelDetailText"].firstMatch.waitForExistence(timeout: 4))
        let parts = app.descendants(matching: .any)["askPartsPanel"].firstMatch
        XCTAssertTrue(parts.waitForExistence(timeout: 5))
        if parts.frame.maxY > app.frame.maxY * 0.75 { app.swipeUp() }
        attach(app, name: "ask-more-\(language)")
        if !detail.isHittable { app.swipeDown() }
        detail.tap()
        let source = app.buttons["askChartSource"].firstMatch
        if !source.isHittable { app.swipeDown() }
        source.tap()
        let ios = app.buttons.matching(NSPredicate(format: "label CONTAINS 'PostHog' AND label CONTAINS 'iOS'")).firstMatch
        let android = app.buttons.matching(NSPredicate(format: "label CONTAINS 'PostHog' AND label CONTAINS 'Android'")).firstMatch
        XCTAssertTrue(ios.waitForExistence(timeout: 5))
        XCTAssertTrue(android.exists)
        attach(app, name: "ask-pair-sources-\(language)")
    }

    func testAskExplorationFortnight() {
        let app = panel("fortnight", language: "ar")
        let reading = app.descendants(matching: .any)["askDayReading"].firstMatch
        XCTAssertTrue(reading.waitForExistence(timeout: 7))
        XCTAssertTrue(reading.label.contains("394"), reading.label)
        let first = app.buttons["askDayColumn-0"].firstMatch
        if first.frame.midY > app.frame.height * 0.73 { app.swipeUp() }
        first.tap()
        XCTAssertTrue(reading.label.contains("210") && reading.label.contains("167"), reading.label)
        app.buttons["askDayColumn-13"].firstMatch.tap()
        XCTAssertTrue(reading.label.contains("147") && reading.label.contains("98"), reading.label)
        attach(app, name: "ask-fortnight-ar")
    }

    func testAskExplorationScrollStartsOnADay() {
        let app = panel("history")
        let column = app.buttons["askDayColumn-3"].firstMatch
        XCTAssertTrue(column.waitForExistence(timeout: 7))
        // The selectable transcript can report a non-hittable accessibility container.
        // Check the actual hit point with a tap before dragging from that same point.
        let frame = column.frame
        let start = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX, dy: frame.midY))
        start.tap()
        let reading = app.descendants(matching: .any)["askDayReading"].firstMatch
        XCTAssertTrue(reading.label.contains("356") && reading.label.contains("201"), reading.label)
        // A saved answer opens at its end. Scroll back toward the preceding paragraphs.
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 140)))
        XCTAssertTrue(app.buttons["askJump"].waitForExistence(timeout: 4), "a vertical gesture inside the chart scrolls back through earlier turns")
    }

    func testAskExplorationPickerKeepsSelectionsAcrossPages() {
        let app = panel("history")
        let add = app.buttons["askAddAttachment"]
        XCTAssertTrue(add.waitForExistence(timeout: 7))
        add.tap()
        app.buttons["askAttach"].tap()
        let earlier = app.buttons["askEarlierCharts"]
        XCTAssertTrue(earlier.waitForExistence(timeout: 7))
        let charts = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'askAttachRow-step-'"))
        let first = charts.firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 4))
        let id = first.identifier
        first.tap()
        earlier.tap()
        let newer = app.buttons["askNewerCharts"]
        XCTAssertTrue(newer.waitForExistence(timeout: 4))
        let second = charts.firstMatch.identifier
        XCTAssertNotEqual(second, id)
        charts.firstMatch.tap()
        newer.tap()
        XCTAssertTrue(app.buttons[id].isSelected)
        attach(app, name: "ask-picker-history")
        app.buttons["askAttachDone"].tap()
        for row in [id, second] {
            let chip = row.replacingOccurrences(of: "askAttachRow-", with: "askAttachment-")
            XCTAssertTrue(app.descendants(matching: .any)[chip].firstMatch.waitForExistence(timeout: 4))
        }
    }

    func testAskExplorationPairAttachment() {
        let app = panel("days")
        let attachCharts = app.buttons["askAttachChart"].firstMatch
        XCTAssertTrue(attachCharts.waitForExistence(timeout: 7))
        app.buttons["askDayColumn-5"].firstMatch.tap()
        attachCharts.tap()
        let picked = app.buttons["askRemoveSelection"].firstMatch
        XCTAssertTrue(picked.waitForExistence(timeout: 5))
        XCTAssertTrue(picked.label.contains("3/6"), picked.label)
        for (suffix, expected) in [("-a", "394"), ("-b", "271")] {
            let match = NSPredicate(format: "identifier BEGINSWITH 'askAttachment-step-' AND identifier ENDSWITH %@", suffix)
            let chip = app.descendants(matching: .any).matching(match).firstMatch
            XCTAssertTrue(chip.waitForExistence(timeout: 5))
            XCTAssertEqual(chip.staticTexts["askAttachmentValue"].firstMatch.label, expected)
        }
        attach(app, name: "ask-pair-attached")
    }

    func testAskExplorationSelectedShare() throws {
        let app = panel("history")
        let day = app.buttons["askDayColumn-2"].firstMatch
        XCTAssertTrue(day.waitForExistence(timeout: 7))
        if !day.isHittable { app.swipeUp() }
        day.tap()
        let question = app.buttons["askPanelDetail"].firstMatch
        if !question.isHittable { app.swipeUp() }
        question.tap()
        let details = app.staticTexts["askPanelDetailText"].firstMatch
        XCTAssertTrue(details.waitForExistence(timeout: 4))
        app.swipeDown()
        if day.exists && day.isHittable { app.swipeDown() }
        XCTAssertTrue(!day.exists || !day.isHittable)
        let jump = app.buttons["askJump"].firstMatch
        XCTAssertTrue(jump.waitForExistence(timeout: 4))
        jump.tap()
        XCTAssertTrue(day.waitForExistence(timeout: 4) && day.isSelected)
        XCTAssertTrue(details.exists)
        let share = try XCTUnwrap(app.buttons.matching(identifier: "askShare").allElementsBoundByIndex.last)
        if !share.isHittable { app.swipeUp() }
        share.tap()
        XCTAssertTrue(app.buttons["shareSave"].waitForExistence(timeout: 5))
        attach(app, name: "ask-pair-share")
        app.descendants(matching: .any)["sharePreview"].firstMatch.swipeUp()
        attach(app, name: "ask-pair-share-detail")
    }

    func testAskExplorationRetentionPair() { checkAskRates(language: "zh-Hans") }
    func testAskExplorationRetentionPairGerman() { checkAskRates(language: "de") }
    func testAskExplorationRetentionPairArabic() { checkAskRates(language: "ar") }

    private func checkAskRates(language: String) {
        let app = panel("rates", language: language)
        let reading = app.descendants(matching: .any)["askDayReading"].firstMatch
        XCTAssertTrue(reading.waitForExistence(timeout: 7))
        XCTAssertTrue(reading.label.contains("iOS") && reading.label.contains("Android"), reading.label)
        let day = app.buttons["askDayColumn-2"].firstMatch
        if !day.isHittable { app.swipeUp() }
        day.tap()
        XCTAssertTrue(day.isSelected)
        XCTAssertTrue(reading.label.contains("177") && reading.label.contains("470"), reading.label)
        attach(app, name: "ask-rates-\(language)")
    }

    func testAskExplorationVersus() { checkAskPanel("versus", id: "askVersusPanel") }
    func testAskExplorationComparison() { checkAskPanel("change", id: "askChangePanel") }
    func testAskExplorationSplit() { checkAskPanel("split", id: "askPartsPanel") }
    func testAskExplorationStages() { checkAskPanel("stages", id: "askStagesPanel") }
    func testAskExplorationIncompleteStages() { checkAskPanel("partial", id: "askStagesPanel") }

    private func checkAskPanel(_ style: String, id: String) {
        let app = panel(style)
        let content = app.descendants(matching: .any)[id].firstMatch
        XCTAssertTrue(content.waitForExistence(timeout: 7))
        attach(app, name: "ask-panel-\(style)")
        if style == "split" {
            let source = app.buttons["askCard-1"].firstMatch
            XCTAssertTrue(source.exists)
            XCTAssertLessThan(source.frame.height, 85)
            if source.frame.midY > app.frame.height * 0.73 { app.swipeUp() }
            source.tap()
            XCTAssertTrue(app.buttons["askCardFollowUp"].waitForExistence(timeout: 5))
        }
    }

    func testAskInlineNumberOpensEvidence() {
        let app = launch(["-askConsented", "-tab", "ask", "-askInlineNumberFixture"])
        let answer = app.descendants(matching: .any)["askAnswer"].firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["askCard-1"].exists)
        attach(app, name: "ask-inline-number")
        answer.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 20, dy: 0)).tap()
        XCTAssertTrue(app.buttons["askCardFollowUp"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["PostHog"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '新增' AND label CONTAINS '3月4日' AND label CONTAINS '3月6日'")).firstMatch.exists)
        attach(app, name: "ask-inline-evidence")
    }

    func testAskReusedChartAndComparisonSources() { checkAskEvidence(language: "zh-Hans") }
    func testAskEvidenceGermanLayout() { checkAskEvidence(language: "de") }
    func testAskEvidenceArabicLayout() { checkAskEvidence(language: "ar") }

    private func checkAskEvidence(language: String) {
        let app = makeApp(["-resetState", "-demo", "-askConsented", "-askEvidenceFixture", "-tab", "ask"], language: language)
        app.launch()
        let reading = app.descendants(matching: .any)["askRetentionReading"].firstMatch
        XCTAssertTrue(reading.waitForExistence(timeout: 6))
        XCTAssertTrue(reading.label.contains("60"), reading.label)
        let card = app.buttons["askCard-1"].firstMatch
        // A localized percent marker belongs to the text above the chart, never a loose card below it.
        XCTAssertLessThan(card.frame.maxY, reading.frame.minY)
        let first = app.buttons["askRetentionDay-1"].firstMatch
        let last = app.buttons["askRetentionDay-30"].firstMatch
        XCTAssertTrue(first.exists && last.exists)
        if first.frame.midY > app.frame.height * 0.73 { app.swipeUp() }
        attach(app, name: "ask-retention-\(language)")
        first.tap()
        XCTAssertTrue(reading.label.contains("512"), reading.label)
        last.tap()
        XCTAssertTrue(reading.label.contains("60"), reading.label)
        let weeks = app.buttons["askRetentionWeeks"].firstMatch
        XCTAssertTrue(weeks.exists)
        if weeks.frame.midY > app.frame.height * 0.73 { app.swipeUp() }
        weeks.tap()
        XCTAssertTrue(app.descendants(matching: .any)["askRetentionCohorts"].firstMatch.waitForExistence(timeout: 4))
        if weeks.frame.maxY > app.frame.height * 0.55 { app.swipeUp() }
        attach(app, name: "ask-retention-weeks-\(language)")
        if card.frame.midY < app.frame.height * 0.19 { app.swipeDown() }
        card.tap()
        XCTAssertTrue(app.buttons["askCardFollowUp"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Nov 23'")).firstMatch.exists)
        let prior = app.buttons.matching(NSPredicate(format: "label CONTAINS 'PostHog' AND label CONTAINS 'Nov 16'")).firstMatch
        XCTAssertTrue(prior.exists)
        XCTAssertLessThan(prior.frame.midY, app.buttons["askCardFollowUp"].frame.minY)
        attach(app, name: "ask-evidence-\(language)")
    }

    func testAskRetentionFollowUpKeepsItsChosenDayWhenReopened() {
        let app = launch(["-askConsented", "-askServer", "http://127.0.0.1:1", "-askEvidenceFixture", "-tab", "ask"])
        let first = app.buttons["askRetentionDay-1"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 7))
        if first.frame.midY > app.frame.height * 0.73 { app.swipeUp() }
        first.tap()
        let plot = app.descendants(matching: .any)["askRetentionReading"].firstMatch
        XCTAssertTrue(plot.label.contains("512"), plot.label)
        let follow = app.buttons["askAttachChart"].firstMatch
        if !follow.isHittable { app.swipeDown() }
        follow.tap()
        let choice = app.buttons["askRemoveSelection"].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 4))
        XCTAssertTrue(choice.label.contains("1"), choice.label)
        let value = app.staticTexts["askAttachmentValue"].firstMatch
        XCTAssertTrue(value.waitForExistence(timeout: 4))
        XCTAssertTrue(value.label.contains("32"), value.label)
        attach(app, name: "follow-up-retention")
        app.buttons["askSend"].tap()
        let match = NSPredicate(format: "identifier BEGINSWITH 'askAttached-step-' AND identifier ENDSWITH '-ret'")
        let sent = app.buttons.matching(match).firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 7))
        XCTAssertTrue(choice.waitForNonExistence(timeout: 5))
        attach(app, name: "follow-up-retention-sent")
        sent.tap()
        XCTAssertTrue(app.buttons["完成"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(plot.waitForExistence(timeout: 6))
        XCTAssertTrue(plot.label.contains("512"), plot.label)
        attach(app, name: "follow-up-retention-reopened")
    }

    func testAskDateRequiresAnExplicitFollowUpAndCanBeRemoved() {
        let app = launch(["-askConsented", "-askServer", "http://127.0.0.1:1", "-askTrendFixture", "-tab", "ask"])
        app.buttons["askAll"].tap()
        let recent = app.buttons["askRecent-0"]
        XCTAssertTrue(recent.waitForExistence(timeout: 5))
        recent.tap()
        let plot = app.descendants(matching: .any)["askTrendPlot"].firstMatch
        XCTAssertTrue(plot.waitForExistence(timeout: 6))
        func pick(_ index: Int) {
            plot.coordinate(withNormalizedOffset: CGVector(dx: (Double(index) + 0.5) / 15, dy: 0.4)).tap()
        }
        let choice = app.buttons["askRemoveSelection"]
        let follow = app.buttons["askAttachChart"]
        pick(3)
        XCTAssertFalse(choice.exists)
        follow.tap()
        XCTAssertTrue(choice.waitForExistence(timeout: 6))
        XCTAssertTrue(choice.label.contains("11/24"), choice.label)
        XCTAssertFalse(follow.isEnabled)
        attach(app, name: "follow-up-selected-date")
        choice.tap()
        XCTAssertTrue(choice.waitForNonExistence(timeout: 5))
        XCTAssertTrue(follow.isEnabled)
        let charts = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'askAttachment-step-'"))
        XCTAssertTrue(charts.firstMatch.exists)
        attach(app, name: "follow-up-removed-date")
    }

    func testAskFollowUpSelectionGermanAndArabic() {
        for language in ["de", "ar"] {
            let app = panel("days", language: language)
            let followUp = app.buttons["askAttachChart"].firstMatch
            XCTAssertTrue(followUp.waitForExistence(timeout: 7))
            let day = app.buttons["askDayColumn-2"].firstMatch
            if !day.isHittable { app.swipeUp() }
            day.tap()
            if !followUp.isHittable { app.swipeDown() }
            followUp.tap()
            let choice = app.buttons["askRemoveSelection"].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 5))
            XCTAssertTrue(waitUntil(5) { choice.isHittable && app.frame.contains(choice.frame) })
            attach(app, name: "follow-up-selection-" + language)
            choice.tap()
            XCTAssertTrue(choice.waitForNonExistence(timeout: 5))
            XCTAssertTrue(followUp.isEnabled)
            app.terminate()
        }
    }

    func testAskDenseTrendSelectionAndScrolling() {
        let app = launch(["-askConsented", "-askTrendFixture"])
        app.buttons["tab-ask"].tap()
        app.buttons["askAll"].tap()
        let recent = app.buttons["askRecent-0"]
        XCTAssertTrue(recent.waitForExistence(timeout: 5))
        recent.tap()
        let plot = app.descendants(matching: .any)["askTrendPlot"].firstMatch
        let reading = app.descendants(matching: .any)["askTrendReading"].firstMatch
        XCTAssertTrue(plot.waitForExistence(timeout: 6))
        // On short displays the jump button can sit exactly over the middle bar. Start with the
        // whole plot in view, then drag vertically from the same bar whose tap just changed the date.
        let jump = app.buttons["askJump"].firstMatch
        if jump.exists && jump.isHittable { jump.tap() }
        XCTAssertTrue(jump.waitForNonExistence(timeout: 5))
        XCTAssertTrue(reading.label.contains("1,540"), reading.label)
        XCTAssertTrue(reading.label.contains("今天"), reading.label)
        attach(app, name: "dense-trend")
        func point(_ index: Int) -> XCUICoordinate {
            plot.coordinate(withNormalizedOffset: CGVector(dx: (Double(index) + 0.5) / 15, dy: 0.4))
        }
        point(3).tap()
        XCTAssertTrue(reading.label.contains("11/24"), reading.label)
        point(3).tap()
        XCTAssertTrue(reading.label.contains("1,540"), reading.label)
        point(3).press(forDuration: 0.1, thenDragTo: point(8))
        XCTAssertTrue(reading.label.contains("408"), reading.label)
        attach(app, name: "dense-trend-selected")
        let y = plot.frame.midY
        let start = point(3)
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 140)))
        XCTAssertTrue(!plot.exists || plot.frame.midY > y + 50)
        app.swipeUp()
        let followUp = app.buttons["askAttachChart"]
        XCTAssertTrue(followUp.isEnabled)
        followUp.tap()
        XCTAssertFalse(followUp.isEnabled)
    }

    func testLongChartHeaderGerman() {
        checkLongChartHeader("de", title: "Lumen Notes · Entwicklung der täglich wiederkehrenden Einnahmen nach dem Ende des Einführungsangebots im Vergleich zur Vorwoche")
    }

    func testLongChartHeaderArabic() {
        checkLongChartHeader("ar", title: "Lumen Notes · تطوّر الإيرادات اليومية المتكررة بعد انتهاء العرض الترويجي مقارنة بالأسبوع الذي سبق انتهاء العرض")
    }

    private func checkLongChartHeader(_ language: String, title: String) {
        let app = makeApp(["-resetState", "-demo", "-askConsented", "-askTrendFixture", "-askTrendTitle", title], language: language)
        app.launch()
        app.buttons["tab-ask"].tap()
        app.buttons["askAll"].tap()
        let recent = app.buttons["askRecent-0"]
        XCTAssertTrue(recent.waitForExistence(timeout: 5))
        recent.tap()
        let heading = app.staticTexts[title].firstMatch
        let source = app.staticTexts["PostHog"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 6))
        XCTAssertTrue(source.exists)
        XCTAssertGreaterThan(heading.frame.height, 32, "a long chart title fits across more than two lines")
        XCTAssertGreaterThanOrEqual(source.frame.minY, heading.frame.maxY - 1)
        XCTAssertTrue(app.buttons["askAttachChart"].exists)
        // The transcript initially lands near the end of the answer. Bring the whole heading into view.
        let visibleTop = app.frame.minY + app.frame.height * 0.17
        if heading.frame.minY < visibleTop {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.29))
            let end = start.withOffset(CGVector(dx: 0, dy: visibleTop - heading.frame.minY + 20))
            start.press(forDuration: 0.08, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTAssertGreaterThanOrEqual(heading.frame.minY, visibleTop - 8)
        attach(app, name: "\(language)-long-chart-header")
    }

    /// The deck and viewer keep the same order, including unavailable pictures.
    func testAskAnswerShowsPictures() {
        let app = launchLive(["-askConsented", "-askImageFixture", "-askServer", "http://127.0.0.1:1"])
        app.buttons["tab-ask"].tap()
        app.buttons["askAll"].tap()
        let recent = app.buttons["askRecent-0"]
        XCTAssertTrue(recent.waitForExistence(timeout: 5))
        recent.tap()
        let first = app.buttons["askImage-1"]
        let second = app.buttons["askImage-2"]
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        let wide = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            MainActor.assumeIsolated { first.frame.width > first.frame.height }
        }, object: first)
        XCTAssertEqual(XCTWaiter.wait(for: [wide], timeout: 20), .completed)
        first.swipeRight()
        let third = app.buttons["askImage-3"]
        XCTAssertTrue(third.waitForExistence(timeout: 4), app.debugDescription)
        let failed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == '读不出这张图片'"), object: third)
        XCTAssertEqual(XCTWaiter.wait(for: [failed], timeout: 30), .completed)
        third.swipeLeft()
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        attach(app, name: "ask-pictures")
        first.tap()
        let close = app.buttons["askImageClose"]
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        attach(app, name: "ask-picture-open")
        app.swipeLeft()
        XCTAssertEqual(app.staticTexts["askImagePosition"].label, "2 / 3")
        attach(app, name: "ask-picture-next")
        app.buttons["askThumbnail-3"].tap()
        XCTAssertTrue(app.buttons["重试"].waitForExistence(timeout: 15))
        app.buttons["askThumbnail-2"].tap()
        app.buttons["askImageMore"].tap()
        attach(app, name: "ask-picture-actions")
        app.buttons["askPictureCopy"].tap()
        let copied = app.staticTexts["已复制"]
        XCTAssertTrue(copied.exists || copied.waitForExistence(timeout: 4))
        let center = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.doubleTap()
        attach(app, name: "ask-picture-zoom")
        app.swipeDown()
        XCTAssertTrue(close.exists)
        center.doubleTap()
        app.swipeDown()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        attach(app, name: "ask-pictures-return")
        second.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["askImagePosition"].label, "2 / 3")
        close.tap()
    }

    /// The morning brief, offered on 问问's home on a first visit: it opens on its page, a test run writes the brief on
    /// the phone (no server, no consent needed) into the task's conversation, which then sits in 全部对话 under the
    /// task's name.
    func testMorningBriefFromAsk() {
        let app = launch()
        refresh(app)
        app.buttons["tab-ask"].tap()
        let offer = app.buttons["askBriefOffer"]
        XCTAssertTrue(offer.waitForExistence(timeout: 5))
        offer.tap()
        // Making a task asks for notifications; the alert is the system's, in the simulator's language.
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if alert.waitForExistence(timeout: 5) { alert.buttons.element(boundBy: 1).tap() }
        let runNow = app.buttons["taskRunNow"]
        XCTAssertTrue(runNow.waitForExistence(timeout: 5))
        attach(app, name: "task-page")
        runNow.tap()
        // Opens its conversation once written: the brief's cards cite the steps it read.
        let header = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '早报 ·'")).firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["askRateUp"].exists, "a brief written by rules has nothing to rate")
        attach(app, name: "brief")
        app.buttons["askBack"].tap()
        app.buttons["askAll"].tap()
        let recent = app.buttons["askRecent-0"]
        XCTAssertTrue(recent.waitForExistence(timeout: 5))
        attach(app, name: "recent")
        recent.tap()
        XCTAssertTrue(header.waitForExistence(timeout: 5))
        app.buttons["askBack"].tap()
        XCTAssertTrue(app.buttons["askTasks"].waitForExistence(timeout: 5))
        XCTAssertFalse(offer.exists, "offered only until there is a task")
        app.buttons["askTasks"].tap()
        let task = app.buttons["task-0"]
        XCTAssertTrue(task.waitForExistence(timeout: 5))
        attach(app, name: "tasks")
        task.tap()
        let delete = app.buttons["taskDelete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
        attach(app, name: "deleted")
        XCTAssertTrue(app.buttons["taskTemplate-brief"].waitForExistence(timeout: 5))
    }

    /// A number held down on 总览 goes to 问问, on the input, to be asked about. Nothing is sent.
    func testAskAboutANumber() {
        let app = launch()
        refresh(app)
        projectHeader(app).press(forDuration: 1.2)
        let menu = app.buttons["问问这个数"]
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
        menu.tap()
        let number = app.buttons.matching(NSPredicate(format: "label BEGINSWITH '累计用户'")).firstMatch
        XCTAssertTrue(number.waitForExistence(timeout: 5))
        attach(app, name: "numbers")
        number.tap()
        let chip = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'askAttachment-metric-'")).firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '累计用户'")).firstMatch.exists)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the quoted number opens the input ready to type")
        attach(app, name: "ask-number")
    }

    /// The ⋯ on a project's numbers and charts and on 收入 takes each to 问问, in the input; 问问讲讲 on a number's sheet
    /// asks at once.
    func testAskFromEveryChart() {
        let app = launch(["-askConsented", "-askServer", "http://127.0.0.1:1"])
        refresh(app)
        projectHeader(app).tap()
        func chip(_ prefix: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "askAttachment-\(prefix)")).firstMatch
        }

        // A number's corner ask pill opens 问问 directly.
        let tileMenu = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tileMenu-'")).firstMatch
        XCTAssertTrue(tileMenu.waitForExistence(timeout: 10))
        attach(app, name: "project-menus")
        tileMenu.tap()
        XCTAssertTrue(chip("metric-").waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["askAttachedSuggestion-0"].exists, "ways in to the number wait in the input")
        attach(app, name: "number-attached")

        // A chart's corner ask pill on the same page.
        leaveAsk(app, to: "tab-today")
        let chartMenu = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'chartMenu-new-'")).firstMatch
        XCTAssertTrue(chartMenu.waitForExistence(timeout: 10))
        // Slow drags in the page margin, until the pill is in the upper half, clear of the floating tab bar: a swipe
        // can stop with it just under the bar, where it counts as hittable but a tap lands on the bar.
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.76))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.44))
        for _ in 0..<12 where !(chartMenu.isHittable && chartMenu.frame.midY < app.frame.midY) {
            start.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        chartMenu.tap()
        XCTAssertTrue(chip("screen-new-").waitForExistence(timeout: 5))
        attach(app, name: "chart-attached")

        // 收入's order sheet bottom 问问这单 button dismisses the sheet and attaches a non-Stripe order.
        leaveAsk(app, to: "tab-money")
        let order = app.buttons.matching(NSPredicate(format: "identifier == 'order' AND NOT (label CONTAINS 'Stripe')")).firstMatch
        XCTAssertTrue(order.waitForExistence(timeout: 15))
        for _ in 0..<8 where !(order.isHittable && order.frame.midY > app.frame.height * 0.2 && order.frame.midY < app.frame.height * 0.75) {
            app.swipeUp()
        }
        order.tap()
        let askOrder = app.buttons["askOrder"]
        XCTAssertTrue(askOrder.waitForExistence(timeout: 5))
        attach(app, name: "order-sheet-ask")
        askOrder.tap()
        XCTAssertTrue(chip("order-").waitForExistence(timeout: 5))
        attach(app, name: "order-attached")

        // 问问讲讲 asks right away.
        leaveAsk(app, to: "tab-today")
        let tile = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'tile-'")).firstMatch
        tapMetricTile(tile, in: app)
        let explain = app.buttons["metricSheetExplain"]
        XCTAssertTrue(explain.waitForExistence(timeout: 5))
        explain.tap()
        XCTAssertTrue(app.staticTexts["讲讲这个数是怎么算的"].waitForExistence(timeout: 5))
        attach(app, name: "explain-asked")
    }

    /// A dashboard chart's menu takes it to 问问, in the input, ready to type. Sent, it sits above the question and
    /// opens to what it showed then.
    func testAskAboutADashboardChart() {
        let app = makeApp(["-resetState", "-sampleWorkspace", "-askConsented", "-askServer", "http://127.0.0.1:1"])
        app.launch()
        projectHeader(app).tap()
        let board = app.buttons["boardChip-101"]
        XCTAssertTrue(board.waitForExistence(timeout: 10))
        board.tap()
        let askChart = app.buttons["chartAsk-1011"]
        XCTAssertTrue(askChart.waitForExistence(timeout: 10))
        askChart.tap()

        let chip = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'askAttachment-chart-1011-'")).firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5), "the chart opens the input ready to type")
        XCTAssertTrue(app.buttons["askAttachedSuggestion-0"].exists, "ways in to the chart wait in the input")
        attach(app, name: "chart-attached")
        askField(in: app).typeText("这张图是怎么算的？")
        app.buttons["askSend"].tap()

        let sent = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'askAttached-chart-1011-'")).firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 5))
        XCTAssertFalse(chip.exists, "the input starts empty again")
        attach(app, name: "chart-sent")
        sent.tap()
        let done = app.buttons["完成"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        attach(app, name: "chart-as-it-was")
        done.tap()
    }

    func testAskPickerSeparatesProjectsWithTheSameName() {
        let app = launch(["-askConsented", "-askDuplicateProjects", "-askServer", "http://127.0.0.1:1"])
        refresh(app)
        app.buttons["tab-ask"].tap()
        app.buttons["askQuickAttach"].tap()
        let names = ["1 · Twin", "2 · Twin"]
        for name in names {
            let chip = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "askAttachProject-" + name)).firstMatch
            XCTAssertTrue(chip.waitForExistence(timeout: 5))
        }
        attach(app, name: "twin-projects")
        app.buttons["askAttachSearch"].tap()
        let search = app.textFields["askAttachSearchField"]
        search.typeText("累计用户")
        let done = app.buttons["askAttachDone"]
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'askAttachRow-metric-total_users-'"))
        var ids = Set<String>()
        for (index, name) in names.enumerated() {
            let heading = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
            XCTAssertTrue(heading.waitForExistence(timeout: 5))
            let row = rows.element(boundBy: index)
            XCTAssertTrue(row.waitForExistence(timeout: 5))
            XCTAssertTrue(ids.insert(row.identifier).inserted)
            // On the outer display XCTest can report a hit through the selection tray above
            // the keyboard. Scroll from the first visible row to reveal the entire next one.
            if index > 0 {
                XCTAssertTrue(done.waitForExistence(timeout: 5))
                if !row.isHittable || row.frame.maxY > done.frame.minY - 8 {
                    attach(app, name: "twin-before-scroll")
                    rows.element(boundBy: 0).swipeUp(velocity: .slow)
                }
                XCTAssertTrue(waitUntil(5) {
                    row.isHittable && row.frame.minY >= search.frame.maxY && row.frame.maxY <= done.frame.minY - 8
                })
            }
            row.tap()
            XCTAssertTrue(row.isSelected)
        }
        attach(app, name: "twin-results")
        // Quiet Atlas is the last result. It must also remain reachable while two items are picked.
        let last = rows.element(boundBy: 2)
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        if !last.isHittable || last.frame.maxY > done.frame.minY - 8 {
            rows.element(boundBy: 1).swipeUp(velocity: .slow)
        }
        XCTAssertTrue(waitUntil(5) {
            last.isHittable && last.frame.minY >= search.frame.maxY && last.frame.maxY <= done.frame.minY - 8
        })
        last.tap()
        XCTAssertTrue(last.isSelected)
        attach(app, name: "twin-last-picked")
        last.tap()
        XCTAssertFalse(last.isSelected)
        done.tap()
        for name in names {
            let match = NSPredicate(format: "identifier BEGINSWITH 'askAttachmentProject-metric-total_users-' AND label BEGINSWITH %@", name)
            XCTAssertTrue(app.staticTexts.matching(match).firstMatch.waitForExistence(timeout: 5))
        }
        attach(app, name: "twin-metrics")
    }

    /// Equal metric ids must stay distinct and removable in a cross-project comparison.
    func testAskPickerKeepsMatchingMetricsForTwoProjects() {
        let arguments = ["-askConsented", "-askServer", "http://127.0.0.1:1"]
        let app = launch(arguments)
        refresh(app)
        app.buttons["tab-ask"].tap()
        checkMatchingMetrics(in: app, language: "zh-Hans")
        app.terminate()
        // Reuse the same local demo refresh for the long-label and right-to-left layouts.
        for language in ["de", "ar"] {
            let localized = makeApp(["-demo", "-tab", "ask"] + arguments, language: language)
            localized.launch()
            checkMatchingMetrics(in: localized, language: language)
            localized.terminate()
        }
    }

    private func checkMatchingMetrics(in app: XCUIApplication, language: String) {
        let open = app.buttons["askQuickAttach"]
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.tap()
        let matching = NSPredicate(format: "identifier BEGINSWITH 'askAttachRow-metric-total_users-'")
        var keys: [String] = []
        for project in ["Lumen Notes", "Pocket Ferry"] {
            let chip = app.buttons["askAttachProject-" + project]
            XCTAssertTrue(chip.waitForExistence(timeout: 5))
            chip.tap()
            let tile = app.buttons.matching(matching).firstMatch
            XCTAssertTrue(waitUntil(5) { tile.exists && !keys.contains(tile.identifier) && tile.isHittable })
            keys.append(tile.identifier)
            tile.tap()
            XCTAssertTrue(tile.isSelected)
        }
        XCTAssertEqual(keys.count, 2)
        app.buttons["askAttachDone"].tap()
        // The plus and send controls mark the two inside edges, also with a side rail and in RTL.
        let plus = app.buttons["askAddAttachment"]
        let send = app.buttons["askSend"]
        XCTAssertTrue(plus.waitForExistence(timeout: 5) && send.waitForExistence(timeout: 5), language)
        let bounds = plus.frame.union(send.frame)
        let metric = ["de": "Nutzer gesamt", "ar": "إجمالي المستخدمين"][language] ?? "累计用户"
        for (index, key) in keys.enumerated() {
            let id = key.replacingOccurrences(of: "askAttachRow-", with: "askAttachment-")
            let chip = app.descendants(matching: .any)[id].firstMatch
            XCTAssertTrue(chip.waitForExistence(timeout: 5))
            let value = chip.staticTexts["askAttachmentValue"].firstMatch
            XCTAssertTrue(value.exists && !value.label.isEmpty, language)
            XCTAssertTrue(value.frame.minX >= bounds.minX && value.frame.maxX <= bounds.maxX,
                          "\(language) value \(value.frame) clipped in \(bounds)")
            let remove = chip.buttons.firstMatch
            XCTAssertTrue(remove.isHittable, language)
            XCTAssertTrue(remove.label.contains(metric) && remove.label.contains(index == 0 ? "Lumen Notes" : "Pocket Ferry"),
                          "The accessible name must include both the full project and metric: \(remove.label)")
            XCTAssertTrue(remove.frame.midX - 7 >= bounds.minX && remove.frame.midX + 7 <= bounds.maxX,
                          "\(language) remove icon \(remove.frame) clipped in \(bounds)")
        }
        for name in ["Lumen Notes", "Pocket Ferry"] {
            let named = NSPredicate(format: "identifier BEGINSWITH 'askAttachmentProject-metric-total_users-' AND label CONTAINS %@", name)
            XCTAssertTrue(app.descendants(matching: .any).matching(named).firstMatch.waitForExistence(timeout: 5))
        }
        attach(app, name: "two-project-metrics-\(language)")
        guard language == "zh-Hans" else { return }
        let removeFirst = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Lumen Notes' AND label CONTAINS '移除'")).firstMatch
        XCTAssertTrue(removeFirst.waitForExistence(timeout: 3))
        removeFirst.tap()
        for (index, key) in keys.enumerated() {
            let id = key.replacingOccurrences(of: "askAttachRow-", with: "askAttachment-")
            let item = app.descendants(matching: .any)[id].firstMatch
            XCTAssertTrue(index == 0 ? item.waitForNonExistence(timeout: 3) : item.exists)
        }
    }

    /// The plus menu opens what can go with the question: a card's number and a dashboard's chart picked together go
    /// in as chips, and "@" typed at the end opens the list in its place.
    func testAtAttachesFromTheList() {
        let app = launch(["-askConsented", "-askServer", "http://127.0.0.1:1"])
        refresh(app)
        app.buttons["tab-ask"].tap()
        let at = app.buttons["askAttach"]
        XCTAssertFalse(at.exists)
        app.buttons["askAddAttachment"].tap()
        XCTAssertTrue(at.waitForExistence(timeout: 5))
        at.tap()
        let project = app.buttons["askAttachProject-Lumen Notes"]
        XCTAssertTrue(project.waitForExistence(timeout: 5))
        attach(app, name: "at-projects")
        project.tap()
        let done = app.buttons["askAttachDone"]
        XCTAssertFalse(done.exists, "nothing picked, nothing at the bottom")
        let number = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'askAttachRow-metric-'")).firstMatch
        XCTAssertTrue(number.waitForExistence(timeout: 5))
        number.tap()
        XCTAssertTrue(number.isSelected, "picking keeps the list open")
        XCTAssertTrue(done.waitForExistence(timeout: 2), "the first pick brings the tray up")
        let chart = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'askAttachRow-chart-'")).firstMatch
        if !chart.waitForExistence(timeout: 10) || !chart.isHittable { app.swipeUp() }
        XCTAssertTrue(chart.waitForExistence(timeout: 10))
        attach(app, name: "at-board")
        chart.tap()
        XCTAssertTrue(done.isEnabled)
        attach(app, name: "at-picked")
        done.tap()
        let chip = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'askAttachment-metric-'")).firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'askAttachment-chart-'")).firstMatch.exists,
                      "both go, in the order picked")
        XCTAssertTrue(app.buttons["askSend"].isEnabled, "what is attached can be asked about alone")
        attach(app, name: "at-chip")

        let field = askField(in: app)
        field.tap()
        field.typeText("对比 @")
        XCTAssertTrue(app.staticTexts["askAttachTitle"].waitForExistence(timeout: 5))
        app.buttons["关闭"].tap()
        XCTAssertEqual(field.value as? String, "对比 ", "the @ that opened the list is not kept")
        field.typeText("1")
        XCTAssertEqual(field.value as? String, "对比 1")
    }

    /// A dashboard off the project's shelf opens as a tab from "全部" and from a search by its name.
    func testAttachFromAnyDashboard() {
        let app = launch(["-askConsented", "-askServer", "http://127.0.0.1:1"])
        refresh(app)
        app.buttons["tab-ask"].tap()
        app.buttons["askAddAttachment"].tap()
        let at = app.buttons["askAttach"]
        XCTAssertTrue(at.waitForExistence(timeout: 5))
        at.tap()
        app.buttons["askAttachProject-Lumen Notes"].tap()
        let all = app.buttons["askAttachAllBoards"]
        if !all.waitForExistence(timeout: 10) || !all.isHittable { app.swipeUp() }
        XCTAssertTrue(all.isHittable, "every dashboard stays in reach beside the tabs")
        all.tap()
        let growth = app.buttons["board-102"]
        XCTAssertTrue(growth.waitForExistence(timeout: 5))
        attach(app, name: "all-boards")
        growth.tap()
        let tab = app.buttons.matching(NSPredicate(format: "identifier == 'askAttachTab' AND label == 'Growth'")).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 5))
        XCTAssertTrue(tab.isSelected, "the dashboard opened shows its charts")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'askAttachRow-chart-'")).firstMatch.waitForExistence(timeout: 10))
        attach(app, name: "all-boards-opened")

        app.buttons["askAttachSearch"].tap()
        app.textFields["askAttachSearchField"].typeText("Onboard")
        let found = app.buttons["askAttachBoard-104"]
        XCTAssertTrue(found.waitForExistence(timeout: 5), "dashboards are found by name, read or not")
        attach(app, name: "all-boards-search")
        found.tap()
        let onboarding = app.buttons.matching(NSPredicate(format: "identifier == 'askAttachTab' AND label == 'Onboarding'")).firstMatch
        XCTAssertTrue(onboarding.waitForExistence(timeout: 5))
        XCTAssertTrue(onboarding.isSelected)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier == 'askAttachTab' AND label == 'Growth'")).firstMatch.exists,
                      "dashboards opened stay as tabs while the list is open")
    }

    /// Table and multi-shape tiles in the attach picker stay readable and clear of the selection ring in Chinese, German and Arabic.
    func testAttachPickerTablePreviewLayouts() {
        for language in ["zh-Hans", "de", "ar"] {
            let app = makeApp(["-resetState", "-demo", "-askConsented", "-askServer", "http://127.0.0.1:1"], language: language)
            app.launch()
            app.buttons["tab-ask"].tap()
            let quickAttach = app.buttons["askQuickAttach"]
            XCTAssertTrue(quickAttach.waitForExistence(timeout: 5))
            quickAttach.tap()
            let project = app.buttons["askAttachProject-Lumen Notes"]
            XCTAssertTrue(project.waitForExistence(timeout: 5))
            project.tap()
            let table = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'askAttachRow-chart-10111-'")).firstMatch
            for _ in 0..<5 where !table.exists || !table.isHittable { app.swipeUp() }
            XCTAssertTrue(table.waitForExistence(timeout: 10), "table tile should load in \(language)")
            attach(app, name: "at-table-\(language)")
            table.tap()
            XCTAssertTrue(table.isSelected)
            app.buttons["askAttachClose"].tap()
            app.terminate()
        }
    }

    /// A question with a chart attached shows the chart above it, and the chart opens as it was.
    func testAnAttachedChartOpensAsItWas() {
        let app = launch(["-askConsented", "-askAttachedFixture", "-askServer", "http://127.0.0.1:1"])
        app.buttons["tab-ask"].tap()
        let attached = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'askAttached-chart-4242-'")).firstMatch
        XCTAssertTrue(attached.waitForExistence(timeout: 5))
        attach(app, name: "attached-question")
        attached.tap()
        XCTAssertTrue(app.buttons["完成"].waitForExistence(timeout: 5))
        attach(app, name: "attached-opened")
    }

    func testAskLegacyAttachmentNeedsReselection() {
        let app = launch(["-askConsented", "-askAttachedFixture", "-askFailedAttachment", "-askServer", "http://127.0.0.1:1"])
        app.buttons["tab-ask"].tap()
        let retry = app.buttons["askRetry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5), "A regular invalid request still offers retry.")
        retry.tap()
        let reason = app.staticTexts["原来的数据已无法访问，请重新选择。"]
        XCTAssertTrue(reason.waitForExistence(timeout: 5))
        XCTAssertTrue(retry.waitForNonExistence(timeout: 3))
        attach(app, name: "attachment-needs-selection")
        let old = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'askAttached-chart-4242-'")).firstMatch
        old.tap()
        XCTAssertTrue(app.buttons["完成"].waitForExistence(timeout: 5), "The original chart is still readable on this phone.")
    }

    /// Every tab scrolls its last row clear of the tab bar and the refresh button.
    func testEveryTabScrollsClearOfTheTabBar() {
        let app = launch()
        refresh(app)
        for tab in ["today", "money", "store", "ask"] {
            app.buttons["tab-\(tab)"].tap()
            for _ in 0..<6 { app.swipeUp(velocity: .fast) }
            sleep(1)
            attach(app, name: "bottom-\(tab)")
        }
        // The last card of 总览 must fit above the bar and open the project.
        app.buttons["tab-today"].tap()
        for _ in 0..<6 { app.swipeUp(velocity: .fast) }
        sleep(1)
        attach(app, name: "bottom-today-after-return")
        let last = app.buttons["card-Quiet Atlas"]
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        let tabToday = app.buttons["tab-today"].frame
        let tabAsk = app.buttons["tab-ask"].frame
        if abs(tabToday.minX - tabAsk.minX) < 1 {
            // Side rail (iPhone Duo): the card sits beside the rail and inside the viewport height.
            XCTAssertFalse(last.frame.intersects(tabToday))
            XCTAssertLessThanOrEqual(last.frame.maxY, app.frame.maxY)
        } else {
            XCTAssertLessThan(last.frame.maxY, tabToday.minY)
        }
        last.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.1)).tap()
        XCTAssertTrue(app.buttons["boardChip-overview"].waitForExistence(timeout: 5))
    }

    // Every shipped language: the tabs and settings show no leftover Chinese, and right-to-left Arabic mirrors the
    // layout. Screenshots of each language are attached for a look at long words and wrapping. One test per
    // language, so a slow or stuck launch only fails its own language.
    func testLanguage_en() { checkLanguage("en") }
    func testLanguage_zhHant() { checkLanguage("zh-Hant") }
    func testLanguage_ja() { checkLanguage("ja") }
    func testLanguage_ko() { checkLanguage("ko") }
    func testLanguage_de() { checkLanguage("de") }
    func testLanguage_es() { checkLanguage("es") }
    func testLanguage_es419() { checkLanguage("es-419") }
    func testLanguage_fr() { checkLanguage("fr") }
    func testLanguage_it() { checkLanguage("it") }
    func testLanguage_ptBR() { checkLanguage("pt-BR") }
    func testLanguage_ptPT() { checkLanguage("pt-PT") }
    func testLanguage_ru() { checkLanguage("ru") }
    func testLanguage_uk() { checkLanguage("uk") }
    func testLanguage_tr() { checkLanguage("tr") }
    func testLanguage_vi() { checkLanguage("vi") }
    func testLanguage_th() { checkLanguage("th") }
    func testLanguage_hi() { checkLanguage("hi") }
    func testLanguage_ar() { checkLanguage("ar") }

    private func checkLanguage(_ language: String) {
        // Han characters belong only in Traditional Chinese and Japanese. Lines with kana are the demo's Japanese
        // review, which is user content and stays as written.
        let han = try! NSRegularExpression(pattern: "^[^\\u3040-\\u30ff]*[\\u4e00-\\u9fff][^\\u3040-\\u30ff]*$")
        let app = makeApp(["-resetState", "-demo"], language: language)
        app.launch()
        XCTAssertTrue(app.buttons["tab-today"].waitForExistence(timeout: 10))
        // One accessibility snapshot per screen; reading elements one by one takes minutes.
        var screens: [String] = []
        for tab in ["today", "money", "ask"] {
            app.buttons["tab-\(tab)"].tap()
            screens.append(app.debugDescription)
            attach(app, name: "\(language)-\(tab)")
        }
        if language == "ar" {
            let today = app.buttons["tab-today"].frame
            let ask = app.buttons["tab-ask"].frame
            if abs(today.minX - ask.minX) < 1 {
                // Vertical side rail (iPhone Duo): tabs stack top-to-bottom; verify RTL via the top header controls.
                XCTAssertLessThan(today.minY, ask.minY)
                app.buttons["tab-today"].tap()
                XCTAssertTrue(app.buttons["homeMore"].waitForExistence(timeout: 5))
                XCTAssertLessThan(app.buttons["homeMore"].frame.minX, app.buttons["leaveDemo"].frame.minX)
            } else {
                // Right to left: the first tab sits on the right.
                XCTAssertGreaterThan(today.minX, ask.minX)
            }
        }
        app.buttons["tab-today"].tap()
        homeMenu(app, "settings")
        XCTAssertTrue(app.buttons["settingsLeaveDemo"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["settingsLanguage"].exists, "language row shows in \(language)")
        screens.append(app.debugDescription)
        attach(app, name: "\(language)-settings")
        app.buttons["settingsAsk"].tap()
        XCTAssertTrue(app.buttons["settingsAskMemory"].waitForExistence(timeout: 5))
        screens.append(app.debugDescription)
        attach(app, name: "\(language)-ask-settings")
        if !["zh-Hant", "ja"].contains(language) {
            let leftovers = screens.flatMap { $0.split(separator: "\n") }.map(String.init)
                .filter { han.firstMatch(in: $0, range: NSRange($0.startIndex..., in: $0)) != nil }
            XCTAssertEqual(leftovers, [], "Chinese left in \(language)")
        }
    }

    /// One cat in the whole app: at home behind the button, on 问问's consent card and on its input while typing, and
    /// on the paywall's panel or an award's certificate instead of at home. `-catProbe` makes each cat drawn findable.
    func testOnlyOneCat() {
        var app = launch(["-catProbe"])
        let cats = app.descendants(matching: .any).matching(identifier: "snuffle")
        func one(_ place: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(cats.firstMatch.waitForExistence(timeout: 5), "no cat \(place)", file: file, line: line)
            XCTAssertEqual(cats.count, 1, "cats \(place)", file: file, line: line)
        }
        /// Where the cat is once it has settled: it jumps between seats in under a second.
        func settled() -> CGRect {
            var last = CGRect.null
            for _ in 0..<20 {
                let frame = cats.firstMatch.frame
                if frame == last { return frame }
                last = frame
                Thread.sleep(forTimeInterval: 0.25)
            }
            return last
        }
        one("at home")
        let button = app.buttons["refreshButton"]
        XCTAssertGreaterThan(settled().maxY, button.frame.minY, "home is behind the button")

        button.tap()
        for _ in 0..<6 {
            XCTAssertLessThanOrEqual(cats.count, 1, "while refreshing")
            Thread.sleep(forTimeInterval: 0.4)
        }

        app = launch(["-catProbe", "-askConsented"])
        app.buttons["tab-ask"].tap()
        let input = app.textFields["askInput"].exists ? app.textFields["askInput"] : app.textViews["askInput"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        one("while typing")
        let seat = settled()
        XCTAssertLessThan(abs(seat.maxY - input.frame.minY), 40, "on the input: \(seat) over \(input.frame)")
        attach(app, name: "cat-composer")

        app = launch(["-catProbe", "-paywall", "history"])
        XCTAssertTrue(app.buttons["closePaywall"].waitForExistence(timeout: 5))
        // The panel's cat comes out a moment after the sheet is up.
        Thread.sleep(forTimeInterval: 1)
        one("with the paywall up")
        attach(app, name: "cat-paywall")

        app = launch(["-catProbe", "-catAward"])
        app.buttons["refreshButton"].tap()
        let award = app.buttons["catAward"]
        XCTAssertTrue(award.waitForExistence(timeout: 25))
        one("with the award's card up")
        award.tap()
        XCTAssertTrue(app.buttons["awardTake"].waitForExistence(timeout: 3))
        one("on the certificate")
    }

    /// Empty 商店 and 收入 tabs for a PostHog-only multi-project workspace: every direct-connect row stays above the
    /// fold, App Store opens its compact connect sheet directly, and PostHog 付费事件 turns on revenue in one tap.
    func testEmptyTabsOnboarding() {
        let app = makeApp(["-resetState", "-sampleWorkspace", "-posthogOnly"])
        app.launch()

        // 商店 tab: multi-project picker + both App Store and Google Play visible above the tab bar on first screen.
        let storeTab = app.buttons["tab-store"]
        XCTAssertTrue(storeTab.waitForExistence(timeout: 10))
        storeTab.tap()

        let appStoreRow = app.buttons["storeEmpty-appStore"]
        let googlePlayRow = app.buttons["storeEmpty-googlePlay"]
        XCTAssertTrue(appStoreRow.waitForExistence(timeout: 5))
        XCTAssertTrue(googlePlayRow.exists)
        XCTAssertTrue(app.buttons["storeEmptyTarget-Lumen Notes"].exists)
        XCTAssertTrue(app.buttons["storeEmptyTarget-Pocket Ferry"].exists)
        let tabBarTop = storeTab.frame.minY
        attach(app, name: "empty-store-multi")
        XCTAssertTrue(app.frame.contains(appStoreRow.frame), "App Store row must be visible on screen: \(appStoreRow.frame)")
        XCTAssertTrue(app.frame.contains(googlePlayRow.frame), "Google Play row must be visible on screen: \(googlePlayRow.frame)")
        XCTAssertLessThan(googlePlayRow.frame.maxY, tabBarTop, "Google Play row must fit above the tab bar without scrolling: \(googlePlayRow.frame) vs tabBar \(tabBarTop)")

        // Tapping App Store opens the compact App Store connect sheet straight away.
        appStoreRow.tap()
        XCTAssertTrue(app.buttons["ascFindApp"].waitForExistence(timeout: 5))
        app.buttons["connectionBack"].tap()
        XCTAssertTrue(appStoreRow.waitForExistence(timeout: 5))

        // 收入 tab: PostHog → RevenueCat → Stripe in exact order, all visible above the tab bar.
        app.buttons["tab-money"].tap()
        let posthogRow = app.buttons["moneyEmpty-posthog"]
        let revenueCatRow = app.buttons["moneyEmpty-revenueCat"]
        let stripeRow = app.buttons["moneyEmpty-stripe"]
        XCTAssertTrue(posthogRow.waitForExistence(timeout: 5))
        XCTAssertTrue(revenueCatRow.exists)
        XCTAssertTrue(stripeRow.exists)
        XCTAssertLessThan(posthogRow.frame.minY, revenueCatRow.frame.minY, "PostHog comes before RevenueCat")
        XCTAssertLessThan(revenueCatRow.frame.minY, stripeRow.frame.minY, "RevenueCat comes before Stripe")
        XCTAssertLessThan(stripeRow.frame.maxY, tabBarTop, "All 3 revenue rows must fit above the tab bar without scrolling: \(stripeRow.frame) vs tabBar \(tabBarTop)")
        attach(app, name: "empty-money-multi")

        // Tapping PostHog 付费事件 on PostHog-linked Lumen Notes turns on revenue immediately with no sheet.
        posthogRow.tap()
        XCTAssertTrue(app.descendants(matching: .any)["revenuePeriod"].waitForExistence(timeout: 8))
        XCTAssertFalse(posthogRow.exists)
        attach(app, name: "money-enabled-posthog")
    }

    /// Global search expands from 总览's header button, finds charts by Chinese synonyms and descriptions across
    /// projects, combines GitHub PRs and Linear issues with on-demand code search, and collapses cleanly on 取消.
    func testGlobalSearch() {
        let app = launch()

        homeMenu(app, "homeSearch")

        let field = app.textFields["globalSearchField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["globalSearchCancel"].exists)
        attach(app, name: "search-empty")

        // Search "留存" via quick suggestion: matches English PostHog retention charts across projects.
        let retentionSuggestion = app.buttons["searchSuggestion-留存"]
        XCTAssertTrue(retentionSuggestion.waitForExistence(timeout: 5))
        retentionSuggestion.tap()

        let weeklyRetention = app.staticTexts["Weekly retention"].firstMatch
        XCTAssertTrue(weeklyRetention.waitForExistence(timeout: 8), "Retention synonym search should find Weekly retention")
        attach(app, name: "search-retention")

        // Open chart detail sheet and verify "打开所在看板" / "问问这张图" are available.
        weeklyRetention.tap()
        XCTAssertTrue(app.buttons["searchAskTile"].waitForExistence(timeout: 5))
        app.buttons["关闭"].firstMatch.tap()

        // Switch to "sync" to verify GitHub PRs, Linear issues, and explicit on-demand code search.
        let clear = app.buttons["globalSearchClear"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        clear.tap()
        let syncSuggestion = app.buttons["searchSuggestion-sync"]
        XCTAssertTrue(syncSuggestion.waitForExistence(timeout: 5))
        syncSuggestion.tap()

        let linearIssue = app.staticTexts["LUM-212"].firstMatch
        XCTAssertTrue(linearIssue.waitForExistence(timeout: 8), "Expected Linear issue LUM-212")
        attach(app, name: "search-sync")

        // Tap Linear issue to open WorkDetailSheet.
        linearIssue.tap()
        XCTAssertTrue(app.buttons["workDetailAsk"].waitForExistence(timeout: 5))
        attach(app, name: "search-work-detail")
        app.buttons["workDetailClose"].tap()

        // Collapse back to 总览.
        let cancel = app.buttons["globalSearchCancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.tap()
        XCTAssertTrue(app.buttons["homeMore"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["tab-today"].waitForExistence(timeout: 5))
    }

    func testProactiveCatNudgeAndSettings() {
        let app = makeApp(["-resetState", "-demo", "-catNudgeNow"])
        app.launch()

        let action = app.buttons["catNudgeAction"]
        let dismiss = app.buttons["catNudgeDismiss"]
        XCTAssertTrue(action.waitForExistence(timeout: 8), "Proactive cat nudge bubble should appear on demo launch with -catNudgeNow")
        XCTAssertTrue(dismiss.exists)
        attach(app, name: "cat-nudge-bubble")

        // Tap the proactive bubble CTA: jumps into 问问 and sends the question (or refreshes on morning nudge).
        action.tap()
        XCTAssertTrue(dismiss.waitForNonExistence(timeout: 5), "Bubble should close after tapping its CTA")
        attach(app, name: "cat-nudge-after-tap")

        // Open Settings and verify the frequency control is reachable and switchable.
        app.buttons["tab-today"].tap()
        homeMenu(app, "settings")

        let frequencyControl = app.descendants(matching: .any)["settingsCatNudges"].firstMatch
        for _ in 0..<4 where !frequencyControl.exists {
            app.swipeUp()
        }
        XCTAssertTrue(frequencyControl.waitForExistence(timeout: 5), "Settings should expose cat nudge frequency control")
        attach(app, name: "cat-nudge-settings")
    }

    func testProactiveCatNudgeGermanAndArabicLayouts() {
        for language in ["de", "ar"] {
            let app = makeApp(["-resetState", "-demo", "-catNudgeNow"], language: language)
            app.launch()

            let action = app.buttons["catNudgeAction"]
            let dismiss = app.buttons["catNudgeDismiss"]
            XCTAssertTrue(action.waitForExistence(timeout: 8), "Proactive cat nudge bubble should appear in \(language)")
            XCTAssertTrue(dismiss.exists)
            XCTAssertLessThanOrEqual(action.frame.maxX, app.frame.maxX + 1, "Bubble action should stay inside screen in \(language)")
            XCTAssertGreaterThanOrEqual(action.frame.minX, -1, "Bubble action should stay inside screen in \(language)")
            attach(app, name: "cat-nudge-\(language)")

            dismiss.tap()
            XCTAssertTrue(dismiss.waitForNonExistence(timeout: 5))
        }
    }

    /// Scrubbing across the 收入 bar chart commits the landed day on release without jumpy layout, and clearing returns to the period.
    func testRevenueBarsScrubCommitsDay() {
        for language in ["zh-Hans", "de", "ar"] {
            let app = makeApp(["-resetState", "-demo"], language: language)
            app.launch()
            app.buttons["tab-money"].tap()

            let bars = app.descendants(matching: .any)["revenueBars"].firstMatch
            XCTAssertTrue(bars.waitForExistence(timeout: 8), "Revenue bars should appear in \(language)")
            XCTAssertTrue(app.buttons.matching(identifier: "order").firstMatch.waitForExistence(timeout: 8), "Orders should finish loading in \(language)")

            let chip = app.buttons["moneyDayChip"]
            XCTAssertFalse(chip.exists, "No day chip should be shown before scrubbing in \(language)")

            let start = bars.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5))
            let end = bars.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.05)

            XCTAssertTrue(chip.waitForExistence(timeout: 5), "Releasing a scrub should commit the landed day in \(language)")
            XCTAssertTrue(app.frame.contains(chip.frame), "Day chip should stay within screen bounds in \(language)")
            attach(app, name: "money-scrub-committed-\(language)")

            // Scrubbing again while a day is already selected updates the day cleanly.
            let secondEnd = bars.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.5))
            end.press(forDuration: 0.05, thenDragTo: secondEnd, withVelocity: .slow, thenHoldForDuration: 0.05)
            XCTAssertTrue(chip.exists, "Day chip should remain visible after scrubbing to another day in \(language)")

            chip.tap()
            XCTAssertTrue(chip.waitForNonExistence(timeout: 5), "Tapping the day chip should return to the period in \(language)")
            app.terminate()
        }
    }

    /// 12 个月 and 全部 count by the month: the bars become months, the order list goes, a month can be picked and let
    /// go, and the five periods fit on the bar in long and right-to-left languages.
    func testRevenueYearAndAllTime() {
        for language in ["zh-Hans", "de", "ar"] {
            let app = makeApp(["-resetState", "-demo"], language: language)
            app.launch()
            app.buttons["tab-money"].tap()
            let options = app.buttons.matching(identifier: "revenuePeriod")
            XCTAssertTrue(options.firstMatch.waitForExistence(timeout: 8), "Periods should appear in \(language)")
            XCTAssertEqual(options.count, 5, "Five periods in \(language)")
            for index in 0..<options.count {
                XCTAssertTrue(app.frame.contains(options.element(boundBy: index).frame), "Period \(index) stays on screen in \(language)")
            }
            XCTAssertTrue(app.buttons.matching(identifier: "order").firstMatch.waitForExistence(timeout: 8), "Days list orders in \(language)")

            options.element(boundBy: 3).tap()
            let bars = app.descendants(matching: .any)["revenueBars"].firstMatch
            XCTAssertTrue(bars.waitForExistence(timeout: 8))
            XCTAssertTrue(app.buttons.matching(identifier: "order").firstMatch.waitForNonExistence(timeout: 5), "Months list no orders in \(language)")
            attach(app, name: "money-year-\(language)")

            let chip = app.buttons["moneyDayChip"]
            bars.coordinate(withNormalizedOffset: CGVector(dx: language == "ar" ? 0.1 : 0.9, dy: 0.5)).tap()
            XCTAssertTrue(chip.waitForExistence(timeout: 5), "Tapping a bar picks a month in \(language)")
            XCTAssertTrue(app.frame.contains(chip.frame))
            chip.tap()
            XCTAssertTrue(chip.waitForNonExistence(timeout: 5))

            options.element(boundBy: 4).tap()
            XCTAssertTrue(options.element(boundBy: 4).isSelected, "全部 is chosen in \(language)")
            attach(app, name: "money-all-\(language)")
            app.terminate()
        }
    }

    /// Whether `condition` came true within `seconds`, for what no element's existence shows.
    private func waitUntil(_ seconds: Double, _ condition: () -> Bool) -> Bool {
        let deadline = Date.now.addingTimeInterval(seconds)
        while !condition() {
            guard Date.now < deadline else { return false }
            usleep(250_000)
        }
        return true
    }

    private func attach(_ app: XCUIApplication, name: String) {
        guard ProcessInfo.processInfo.environment["SNUFFLE_SKIP_UI_ATTACHMENTS"] != "1" else { return }
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
