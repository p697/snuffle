import SnuffleKit
import SwiftUI

struct RecapRequest: Identifiable {
    let id = UUID()
    /// Opens on last week's barcodes, just finished.
    var lastWeek = false
}

/// Looking back at the refreshes: a day's as a till receipt, a week's as barcodes. Opened from the overview's status
/// line, never by itself.
struct RecapSheet: View {
    var request: RecapRequest

    enum Page: Hashable { case day, week }

    @Environment(AppModel.self) private var model
    @Environment(CatDirector.self) private var director: CatDirector?
    @Environment(\.accent) private var accent
    @Environment(\.adaptive) private var adaptive
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page = Page.day
    @State private var day = Calendar.recap.startOfDay(for: .now)
    /// The start of the week shown.
    @State private var week = RefreshHistory.weekStart(.now, calendar: .recap)
    @State private var history: RefreshHistory?
    /// Records were read back to here.
    @State private var readFrom = Date.distantFuture
    /// When the first refresh kept was: nothing to look back at before it.
    @State private var first: Date?
    @State private var share: ShareRequest?
    @State private var paywall: PaywallReason?

    private var calendar: Calendar { .recap }
    private var today: Date { calendar.startOfDay(for: .now) }
    private var thisWeek: Date { RefreshHistory.weekStart(.now, calendar: calendar) }
    /// The receipt is on the app's colour by day; the barcodes are on ink always.
    private var onAccent: Bool { page == .day && scheme == .light }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let history {
                switch page {
                case .day:
                    RecapReceipt(recap: history.day(day), today: day == today, replay: replay)
                        .id(day)
                        .transition(.opacity)
                case .week:
                    RecapWeek(recap: history.week(week), today: today) { picked in
                        model.feedback.select()
                        show(.day) { day = picked.date }
                    }
                    .id(week)
                    .transition(.opacity)
                }
            } else {
                Spacer(minLength: 0)
            }
        }
        .readableWidth(540, active: adaptive.isRegularWidth)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background((onAccent ? accent : Palette.paper).ignoresSafeArea())
        .environment(\.colorScheme, page == .week ? .dark : scheme)
        .disableVerticalToolbarIfAvailable()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("recapSheet")
        // Outside the ink page: these follow the phone's appearance.
        .sheet(item: $share) { ShareSheet(request: $0) }
        .sheet(item: $paywall) { PaywallView(reason: $0) }
        .onAppear {
            director?.panelOpened()
            if request.lastWeek {
                page = .week
                week = calendar.date(byAdding: .day, value: -7, to: thisWeek)!
            }
            Analytics.recapViewed(week: request.lastWeek, earlier: request.lastWeek, entry: request.lastWeek ? .weekReady : .status)
        }
        .onDisappear { director?.panelClosed() }
        .task(id: page == .day ? day : week) { await read() }
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 14) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: title)
                        .font(Typeface.title(26))
                        .foregroundStyle(Palette.ink)
                    Text(verbatim: subtitle)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(onAccent ? Palette.ink.opacity(0.72) : Palette.ink2)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                if canGoBack || canGoForward {
                    HStack(spacing: 0) {
                        step("chevron.backward", page == .day ? String(localized: "前一天") : String(localized: "前一周"), by: -1)
                            .disabled(!canGoBack)
                            .accessibilityIdentifier("recapBack")
                        step("chevron.forward", page == .day ? String(localized: "后一天") : String(localized: "后一周"), by: 1)
                            .disabled(!canGoForward)
                            .accessibilityIdentifier("recapForward")
                    }
                }
                RoundIconButton(systemName: "square.and.arrow.up", label: String(localized: "分享"), action: openShare)
                    .disabled(moment == nil)
                    .opacity(moment == nil ? 0.4 : 1)
                    .accessibilityIdentifier("recapShare")
                RoundIconButton(systemName: "xmark", label: String(localized: "关闭")) { dismiss() }
                    .accessibilityIdentifier("recapClose")
            }
            ChoiceBar(
                options: [(.day, "按天"), (.week, "按周")],
                selection: Binding(get: { page }, set: { next in show(next) {} }),
                track: onAccent ? Palette.ink.opacity(0.12) : Palette.track
            )
            .accessibilityIdentifier("recapPage")
        }
        .padding(.horizontal, 20)
        .padding(.top, adaptive.isShortHeight ? 14 : 18)
    }

    private func step(_ icon: String, _ label: String, by count: Int) -> some View {
        Button {
            model.feedback.select()
            move(count)
        } label: {
            Image(systemName: icon)
                .font(.navIcon)
                .foregroundStyle(Palette.ink)
                .frame(width: 36, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(DimWhenDisabled())
        .accessibilityLabel(Text(verbatim: label))
    }

    private struct DimWhenDisabled: ButtonStyle {
        @Environment(\.isEnabled) private var enabled
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(!enabled ? 0.25 : configuration.isPressed ? 0.5 : 1)
        }
    }

    private var title: String {
        switch page {
        case .day:
            if day == today { return String(localized: "今天") }
            if day == calendar.date(byAdding: .day, value: -1, to: today) { return String(localized: "昨天") }
            return Format.weekdayName(day)
        case .week:
            if week == thisWeek { return String(localized: "本周") }
            if week == calendar.date(byAdding: .day, value: -7, to: thisWeek) { return String(localized: "上周") }
            return Format.month(week)
        }
    }

    private var subtitle: String {
        switch page {
        case .day: Format.dayAndWeekday(day)
        case .week: Format.days(from: week, to: calendar.date(byAdding: .day, value: 6, to: week)!)
        }
    }

    // MARK: Moving

    private var canGoBack: Bool { first.map { $0 < (page == .day ? day : week) } ?? false }
    private var canGoForward: Bool { page == .day ? day < today : week < thisWeek }

    private func show(_ next: Page, _ change: () -> Void) {
        withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.3)) {
            change()
            page = next
        }
        Analytics.recapViewed(week: next == .week, earlier: next == .week ? week != thisWeek : day != today, entry: .inside)
    }

    private func move(_ count: Int) {
        let from = page == .day ? day : week
        let to = calendar.date(byAdding: .day, value: page == .day ? count : count * 7, to: from)!
        guard !isLocked(to) else { return paywall = .history }
        withAnimation(.easeOut(duration: 0.18)) { if page == .day { day = to } else { week = to } }
        Analytics.recapViewed(week: page == .week, earlier: to != (page == .day ? today : thisWeek), entry: .inside)
    }

    /// The free version looks back 7 days, as in the charts: today and the six before, this week and the last.
    private func isLocked(_ date: Date) -> Bool {
        guard !model.pro.isPro, !model.settings.demoMode else { return false }
        return page == .day ? date < calendar.date(byAdding: .day, value: -6, to: today)! : date < calendar.date(byAdding: .day, value: -7, to: thisWeek)!
    }

    /// Two days before what is shown at least, since a day starts from what the one before left. The first read takes
    /// in this week and the last.
    private func read() async {
        let shown = page == .day ? day : week
        guard shown.addingTimeInterval(-2 * 86_400) < readFrom else { return }
        let start = min(shown, thisWeek).addingTimeInterval(-16 * 86_400)
        let log = model.refreshLog, demo = model.settings.demoMode, calendar = calendar
        let utcSales = Set(model.projects.filter { [.revenueCat, .stripe].contains($0.revenueConnector) }.map(\.id))
        let found = await Task.detached(priority: .userInitiated) {
            // The refresh that just ended may still be on its way to the file.
            SharedContainer.flushWrites()
            var records = log.records(from: start, to: .distantFuture)
            var first = log.first
            if demo {
                // Earlier days are made up, whether or not the demo was tried then.
                let today = calendar.startOfDay(for: .now)
                records = DemoRefreshes.records(today: Self.sampleToday, calendar: calendar) + records.filter { $0.at >= today }
                first = records.first?.at
            }
            return (RefreshHistory(records, utcSales: utcSales, calendar: calendar), first)
        }.value
        guard !Task.isCancelled else { return }
        (history, first) = found
        readFrom = start
    }

    /// UI tests fill the demo's today too (`-sampleRefreshes`).
    private nonisolated static var sampleToday: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-sampleRefreshes")
        #else
        false
        #endif
    }

    // MARK: Out

    private var moment: ShareMoment? {
        guard let history else { return nil }
        switch page {
        case .day:
            let recap = history.day(day)
            return recap.looks.isEmpty ? nil : .refreshDay(recap)
        case .week:
            let recap = history.week(week)
            return recap.count == 0 ? nil : .refreshWeek(recap)
        }
    }

    private func openShare() {
        guard let moment else { return }
        share = ShareRequest(moment: moment, entry: .recap)
    }

    /// The last refresh's marks, shown again on the cards behind.
    private var replay: (() -> Void)? {
        guard day == today, model.canReplayOverview else { return nil }
        let model = model
        return {
            dismiss()
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                model.replayOverview()
            }
        }
    }
}

extension Calendar {
    /// The person's calendar, with weeks from Monday in Chinese, whatever the region's data says.
    static var recap: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = .current
        calendar.firstWeekday = Locale.current.language.languageCode == .chinese ? 2 : Calendar.current.firstWeekday
        return calendar
    }
}

/// Whether last week's barcodes are done and not looked at yet: a dot on the overview's status line.
@MainActor
@Observable
final class RecapWeekNews {
    static let key = "recapWeekSeen"
    /// Fewer refreshes than this make no picture.
    private static let enough = 5
    private(set) var ready = false

    private var thisWeek: Date { RefreshHistory.weekStart(.now, calendar: .recap) }

    func look(in model: AppModel) async {
        let end = thisWeek
        guard !model.settings.demoMode, UserDefaults.standard.double(forKey: Self.key) < end.timeIntervalSince1970 else { return ready = false }
        let start = Calendar.recap.date(byAdding: .day, value: -7, to: end)!
        let log = model.refreshLog
        let count = await Task.detached(priority: .utility) { log.records(from: start, to: end).count }.value
        guard !Task.isCancelled else { return }
        ready = count >= Self.enough
    }

    func seen() {
        guard ready else { return }
        UserDefaults.standard.set(thisWeek.timeIntervalSince1970, forKey: Self.key)
        ready = false
    }
}
