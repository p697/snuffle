import Photos
import SnuffleKit
import SwiftUI

/// The share panel: the card as it will be saved, swiped sideways for another style, with the day or the week, the
/// project, 只露涨幅 and the paper to choose. 存到相册 is the main way out, as most people post a picture from their
/// photos; 复制 and 更多 (the system's share sheet) are beside it. The last choices are kept for next time.
struct ShareSheet: View {
    var request: ShareRequest

    @Environment(AppModel.self) private var model
    @Environment(\.accent) private var accent
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.layoutDirection) private var direction
    @Environment(\.adaptive) private var adaptive
    @AppStorage(Keys.background) private var usualBackground = ShareBackground.accent
    /// A week's barcodes are drawn for ink, so they keep a paper of their own.
    @AppStorage(Keys.weekBackground) private var weekBackground = ShareBackground.ink
    @AppStorage(Keys.masked) private var masked = false
    @AppStorage(Keys.style) private var lastStyle = ShareStyle.big
    @State private var period = SharePeriod.today
    /// Nil is every project.
    @State private var project: UUID?
    @State private var style = ShareStyle.big
    @State private var busy = false
    @State private var saved: Saved?
    @State private var message: String?
    @State private var permissionDenied = false
    /// A growing card's height before it is scaled to fit.
    @State private var tallHeight = ShareCardView.size.height

    /// The choices kept for next time.
    enum Keys {
        static let background = "shareBackground", weekBackground = "shareWeekBackground", masked = "shareMasked", style = "shareStyle"
        static let all = [background, weekBackground, masked, style]
    }

    private var isWeek: Bool { if case .refreshWeek = request.moment { true } else { false } }
    private var background: ShareBackground { isWeek ? weekBackground : usualBackground }

    struct Saved: Equatable {
        let id = UUID()
        var wechat: Bool
    }

    var body: some View {
        // A sheet can be shorter than the scene, particularly when the vertical rail moves away.
        GeometryReader { proxy in
            let compact = adaptive.isShortHeight || proxy.size.height < 680
            VStack(spacing: compact ? 10 : 14) {
                header(compact: compact)
                cards
                options
                    .padding(.horizontal, 20)
                    .readableWidth(540, active: adaptive.isRegularWidth)
                actions
                    .padding(.horizontal, 20)
                    .readableWidth(540, active: adaptive.isRegularWidth)
            }
            .padding(.top, compact ? 8 : 12)
            .padding(.bottom, 8)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sharePanel")
        .background(Palette.paper.ignoresSafeArea())
        .disableVerticalToolbarIfAvailable()
        .overlay(alignment: .bottom) { toast }
        .alert("无法保存照片", isPresented: $permissionDenied) {
            Button("设置") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
            Button("取消", role: .cancel) {}
        }
        .onAppear(perform: start)
        .onChange(of: style) { _, value in if request.moment.isNumbers { lastStyle = value } }
        .onChange(of: project) { fitStyle() }
        .onChange(of: period) { fitStyle() }
    }

    private func start() {
        switch request.moment {
        case .today(let id): period = .today; project = id ?? (projects.count == 1 ? projects.first?.id : nil)
        case .week(let id): period = .week; project = id ?? (projects.count == 1 ? projects.first?.id : nil)
        default: break
        }
        style = lastStyle
        fitStyle()
        Analytics.shareOpened(entry: request.entry, moment: request.moment)
        ScreenshotOffer.Patience.reset()
    }

    /// The remembered style if this selection has it, else its first.
    private func fitStyle() {
        let styles = self.styles
        guard let first = styles.first else { return }
        if !styles.contains(style) { style = styles.contains(lastStyle) ? lastStyle : first }
    }

    // MARK: What is on the card

    private var projects: [Project] { ShareComposer(model: model).projects() }

    private var styles: [ShareStyle] {
        request.moment.isNumbers ? ShareFigures.styles(several: project == nil && projects.count > 1) : []
    }

    private func content(_ style: ShareStyle) -> ShareContent {
        ShareComposer(model: model).content(request.moment, period: period, project: project, style: style, masked: masked && request.moment.hasMoney)
    }

    // MARK: Choices

    private func header(compact: Bool) -> some View {
        let numbers = request.moment.isNumbers
        let hasWeek = numbers && ShareFigures.hasWeek(projects, snapshots: model.cache.snapshots)
        let periods = ChoiceBar(options: [(SharePeriod.today, "今天"), (SharePeriod.week, "近 7 天")], selection: $period)
        return VStack(spacing: 10) {
            HStack(spacing: 12) {
                if compact && hasWeek { periods } else { Spacer() }
                RoundIconButton(systemName: "xmark", label: String(localized: "关闭")) { dismiss() }
                    .accessibilityIdentifier("shareClose")
            }
            .padding(.horizontal, 16)
            if hasWeek && !compact {
                periods
                    .padding(.horizontal, 20)
                    .readableWidth(540, active: adaptive.isRegularWidth)
            }
            if numbers && projects.count > 1 {
                ProjectPicker(projects: projects, picked: project, identifier: "shareProject") { project = $0 }
                    .frame(height: 48)
                    .padding(.horizontal, 20)
                    .readableWidth(540, active: adaptive.isRegularWidth)
            }
        }
    }

    @ViewBuilder
    private var cards: some View {
        let single = content(.big)
        if single.grows { tall(single) } else { pages }
    }

    /// During presentation the container can be narrower than the preview's two margins.
    /// Tall answers scroll, while fixed cards must fit the available height too.
    static func previewScale(_ size: CGSize, scrolling: Bool) -> CGFloat {
        let width = max(0, size.width - 48) / ShareCardView.size.width
        let height = scrolling ? 1 : max(0, size.height) / ShareCardView.size.height
        return min(width, height, 1)
    }

    /// A card as tall as an answer, scrolled through at the width it fits.
    private func tall(_ content: ShareContent) -> some View {
        GeometryReader { proxy in
            let scale = Self.previewScale(proxy.size, scrolling: true)
            ScrollView {
                card(content, scale: scale, height: tallHeight)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .scrollIndicators(.visible)
        }
        .frame(minHeight: 300)
    }

    private var pages: some View {
        GeometryReader { proxy in
            let scale = Self.previewScale(proxy.size, scrolling: false)
            Group {
                if styles.isEmpty {
                    card(content(.big), scale: scale)
                } else {
                    TabView(selection: $style) {
                        ForEach(styles, id: \.self) { style in
                            card(content(style), scale: scale).tag(style)
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: .never))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .overlay(alignment: .bottom) { if styles.count > 1 { dots.offset(y: 16) } }
        .padding(.bottom, styles.count > 1 ? 14 : 0)
    }

    /// Which style is showing, under the card rather than over its foot.
    private var dots: some View {
        HStack(spacing: 7) {
            ForEach(styles, id: \.self) { each in
                Circle().fill(each == style ? Palette.ink : Palette.faint).frame(width: 7, height: 7)
            }
        }
        .accessibilityHidden(true)
    }

    /// `height` is the card's own when it grows (`tallHeight`).
    private func card(_ content: ShareContent, scale: CGFloat, height: CGFloat = ShareCardView.size.height) -> some View {
        ShareCardView(content: content, background: background)
            .environment(\.colorScheme, background == .ink ? .dark : .light)
            .environment(\.stillFigures, true)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if content.grows { tallHeight = $0 } }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .scaleEffect(scale)
            .frame(width: ShareCardView.size.width * scale, height: height * scale)
            .shadow(color: Palette.shadow.opacity(0.14), radius: 18, y: 8)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("sharePreview")
    }

    private var options: some View {
        HStack(spacing: 16) {
            if request.moment.hasMoney {
                // Takes what the swatches leave; a long label wraps.
                Toggle(isOn: $masked) { Text("只露涨幅").lineLimit(2).minimumScaleFactor(0.8) }
                    .toggleStyle(InkToggleStyle())
                    .accessibilityIdentifier("shareMasked")
            } else {
                Spacer(minLength: 0)
            }
            HStack(spacing: 10) {
                ForEach(ShareBackground.allCases, id: \.self) { paper in
                    swatch(paper)
                }
            }
        }
    }

    private func swatch(_ paper: ShareBackground) -> some View {
        let chosen = background == paper
        let fill: Color = switch paper {
        case .accent: accent
        case .ink: Color(hex: 0x121210)
        case .paper: .white
        }
        return Button {
            if background != paper {
                model.feedback.select()
                withAnimation(.snappy(duration: 0.22)) {
                    if isWeek { weekBackground = paper } else { usualBackground = paper }
                }
            }
        } label: {
            Circle()
                .fill(fill)
                .overlay(Circle().strokeBorder(Palette.line))
                .frame(width: 28, height: 28)
                .padding(3)
                .overlay(Circle().strokeBorder(chosen ? Palette.ink : .clear, lineWidth: 2))
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(TactilePressStyle(scale: 0.92))
        .accessibilityLabel(Text(label(of: paper)))
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private func label(of paper: ShareBackground) -> String {
        switch paper {
        case .accent: String(localized: "主题色底")
        case .ink: String(localized: "黑底")
        case .paper: String(localized: "白底")
        }
    }

    // MARK: Out

    private var actions: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button { send(.copy) } label: { Label("复制", systemImage: "doc.on.doc") }
                    .buttonStyle(WideButtonStyle(role: .secondary))
                    .accessibilityIdentifier("shareCopy")
                Button { send(.system) } label: { Label("更多", systemImage: "square.and.arrow.up") }
                    .buttonStyle(WideButtonStyle(role: .secondary))
                    .accessibilityIdentifier("shareMore")
            }
            Button { send(.photos) } label: { Label("存到相册", systemImage: "square.and.arrow.down") }
                .buttonStyle(PrimaryButtonStyle())
                .accessibilityIdentifier("shareSave")
        }
        .disabled(busy)
    }

    private func send(_ way: Analytics.ShareWay) {
        guard !busy else { return }
        busy = true
        let content = content(style)
        let masked = masked && request.moment.hasMoney
        Task {
            defer { busy = false }
            for project in content.projects {
                if let version = project.iconVersion { _ = await ProjectIcons.load(ProjectIcons.Key(projectId: project.id, version: version)) }
            }
            guard let image = ShareCardView.image(content, background: background, accent: accent, model: model, direction: direction) else {
                message = String(localized: "无法生成图片")
                return
            }
            let sent = {
                Analytics.shareSent(moment: request.moment, style: request.moment.isNumbers ? style : nil, way: way, masked: masked, background: background)
                model.reviews.moment(.share)
            }
            switch way {
            case .copy:
                UIPasteboard.general.image = image
                model.feedback.success()
                message = String(localized: "已复制")
                sent()
            case .photos:
                let permission = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
                guard permission == .authorized || permission == .limited else {
                    permissionDenied = true
                    return
                }
                guard let png = await Task.detached(priority: .userInitiated, operation: { image.pngData() }).value else {
                    message = String(localized: "无法生成图片")
                    return
                }
                do {
                    try await Self.savePhoto(png)
                    saved = Saved(wechat: Self.wechatOffered)
                    model.feedback.cheer()
                    sent()
                } catch {
                    message = String(localized: "无法保存照片")
                }
            case .system:
                let sheet = UIActivityViewController(activityItems: [image], applicationActivities: nil)
                sheet.completionWithItemsHandler = { _, completed, _, _ in if completed { sent() } }
                UIApplication.presentOnTop(sheet)
            }
        }
    }

    /// PhotoKit invokes the change block on its own background queue, so it must stay off `@MainActor`.
    nonisolated static func savePhoto(_ data: Data) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: nil)
        }
    }

    /// 打开微信 after saving: for people reading Chinese with WeChat on the phone, where the picture usually goes.
    static var wechatOffered: Bool {
        guard Locale.current.language.languageCode == .chinese, let url = URL(string: "weixin://") else { return false }
        return UIApplication.shared.canOpenURL(url)
    }

    // MARK: Toast

    @ViewBuilder
    private var toast: some View {
        Group {
            if let saved {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill").font(.rowIcon).foregroundStyle(Palette.up)
                    Text("已存到相册").font(.system(size: 15, weight: .bold)).foregroundStyle(Palette.ink).lineLimit(1)
                    Spacer(minLength: 4)
                    if saved.wechat {
                        Button("打开微信") {
                            if let url = URL(string: "weixin://") { openURL(url) }
                            self.saved = nil
                        }
                        .buttonStyle(SmallButtonStyle())
                        .accessibilityIdentifier("shareWechat")
                    }
                    CloseButton { self.saved = nil }
                }
                .padding(.leading, 16)
                .padding(.trailing, 4)
                .frame(minHeight: 56)
                .background(Palette.card, in: Capsule())
                .shadow(color: Palette.shadow.opacity(0.16), radius: 16, y: 8)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .accessibilityIdentifier("shareSaved")
                .task(id: saved.id) {
                    AccessibilityNotification.Announcement(String(localized: "已存到相册")).post()
                    try? await Task.sleep(for: .seconds(5))
                    if !Task.isCancelled { self.saved = nil }
                }
            } else if let message {
                Text(message)
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 24)
                    .allowsHitTesting(false)
                    .transition(.opacity)
                    .task(id: message) {
                        AccessibilityNotification.Announcement(message).post()
                        try? await Task.sleep(for: .seconds(2))
                        if !Task.isCancelled { self.message = nil }
                    }
            }
        }
        .animation(.snappy(duration: 0.25), value: saved)
        .animation(.easeOut(duration: 0.2), value: message)
    }
}

/// × on something that came up by itself: closes it at once.
struct CloseButton: View {
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.metaIcon)
                .foregroundStyle(Palette.mute)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "关闭"))
    }
}

/// Gathers a card's content from what the phone already read.
@MainActor
struct ShareComposer {
    var model: AppModel

    /// The projects read today, in their order.
    func projects(now: Date = .now) -> [Project] { model.projects.filter { today($0.id, now: now) != nil } }

    /// A project's numbers, if they are today's: a card never passes yesterday's off as today's.
    func today(_ id: UUID, now: Date = .now) -> ProjectSnapshot? {
        model.snapshot(id).flatMap { now.timeIntervalSince($0.dayStart) < 86_400 ? $0 : nil }
    }

    func content(_ moment: ShareMoment, period: SharePeriod = .today, project: UUID? = nil, style: ShareStyle = .big, masked: Bool = false, now: Date = .now) -> ShareContent {
        let refreshes = model.refreshCountToday
        func wrap(_ body: ShareContent.Body) -> ShareContent { ShareContent(body: body, refreshes: refreshes, date: now, wear: model.catWear, look: model.catLook) }
        func empty() -> ShareContent { wrap(.numbers([], style: .big, period: .today)) }
        let projects = model.projects
        switch moment {
        case .today, .week:
            let picked = self.projects(now: now).filter { project == nil || $0.id == project }
            let boards = picked.map {
                ShareFigures.board($0, layout: model.layout($0), snapshot: today($0.id, now: now), period: period, masked: masked)
            }
            .filter { !$0.isEmpty }
            return wrap(.numbers(boards, style: style, period: period))
        case .milestone(let id, let mark):
            guard let found = projects.first(where: { $0.id == id }) else { return empty() }
            return wrap(.milestone(found, mark: mark))
        case .award(let award):
            guard let found = projects.first(where: { $0.id == award.projectId }) else { return empty() }
            let text = AwardText(award)
            // Masked, a money award says only what it counts: 第一笔收入, MRR.
            return wrap(masked ? .award(found, label: nil, value: text.label, words: true) : .award(found, label: text.label, value: text.headline, words: false))
        case .sales(let id):
            guard let found = projects.first(where: { $0.id == id }) else { return empty() }
            let snapshot = today(found.id, now: now)
            let count = Int((snapshot?[.orders] ?? 0).rounded())
            let revenue = masked ? nil : snapshot?[.revenue].map { Format.money($0, currency: found.revenueCurrency) }
            return wrap(.sales(found, count: max(1, count), revenue: revenue))
        case .order(let order):
            guard let found = projects.first(where: { $0.id == order.projectId }) else { return empty() }
            let place = order.country.map { [MoneyText.flag($0), Format.place($0)].compactMap(\.self).joined(separator: " ") }
            return wrap(.order(found, title: place ?? MoneyText.title(of: order), tag: MoneyText.tag(of: order)?.text,
                               amount: masked ? nil : Format.money(order.amount, currency: found.revenueCurrency)))
        case .review(let review):
            guard let found = projects.first(where: { $0.id == review.projectId }) else { return empty() }
            let place = review.territory.map { [MoneyText.flag($0), Format.place($0)].compactMap(\.self).joined(separator: " ") }
            return wrap(.review(found, rating: review.rating, title: review.title, body: review.body, place: place))
        case .answer(let turn, let selections):
            return wrap(.answer(turn, selections: selections))
        case .refreshDay(let recap):
            let text = RecapText(model)
            let today = Calendar.current.isDate(recap.date, inSameDayAs: now)
            var card = wrap(.receipt(recap, title: text.title(recap, today: today), lines: text.lines(recap, masked: masked), total: text.total(recap, masked: masked)))
            card.date = recap.date
            return card
        case .refreshWeek(let recap):
            return wrap(.barcodes(recap))
        }
    }
}

extension UIApplication {
    /// Presents a UIKit controller over whatever is in front, sheets included.
    @MainActor
    static func presentOnTop(_ controller: UIViewController) {
        let scene = shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
        guard var top = scene?.keyWindow?.rootViewController else { return }
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        if let popover = controller.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.maxY, width: 0, height: 0)
        }
        top.present(controller, animated: true)
    }
}
