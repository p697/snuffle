import SnuffleKit
import SwiftUI

/// One store review with its reply, or a button to write one. A review read without an App Store key has the same
/// button: answering is what asks for the key. Under an answer it may carry the reply 问问 drafted, which the button
/// opens to edit and publish.
struct ReviewCard: View {
    var review: Review
    var project: Project?
    /// Off when the list shows one project, whose badge and name would repeat on every card.
    var showsProject = true
    var draft: String?
    /// 问问 is still writing its answer: an unanswered review keeps the place of the reply it drafts after the text.
    var drafting = false
    var onReply: () -> Void
    @Environment(ReviewTranslator.self) private var translator
    @Environment(AppModel.self) private var model
    @Environment(RootSheets.self) private var sheets
    @Environment(\.pageTab) private var pageTab
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The draft in the reader's language, while the review is shown translated; it is published as written.
    @State private var draftShown: (original: String, translation: String)?

    /// Its mark as new is leaving, or gone (`MarkFade`).
    private var fading: Bool { model.markFade.isFaded(.review(review.id)) }

    private var draftToTranslate: String? {
        guard !model.settings.demoMode, case .translated = translator.status(review), !translator.isShowingOriginal(review) else { return nil }
        return draft
    }

    var body: some View {
        let shown = translator.shown(review)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if showsProject, let project { ProjectBadge(project: project, size: 22) }
                Stars(rating: review.rating)
                    // Read by the latest refresh: marked like a number that went up, and gone with those marks.
                    .background(alignment: .bottomLeading) {
                        Highlighter(on: model.newReviews.contains(review.id) && !fading, fading: fading, height: 9)
                    }
                Spacer()
                if showsOff {
                    Button { share() } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.metaIcon)
                            .offset(y: -1)
                            .foregroundStyle(Palette.ink)
                            .frame(width: 30, height: 30)
                            .background(Palette.pill, in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(TactilePressStyle(scale: 0.9))
                    .padding(.vertical, -8)
                    .padding(.horizontal, -7)
                    .accessibilityLabel("晒一晒")
                    .accessibilityIdentifier("shareReview-\(review.storeId)")
                }
                if pageTab != .ask {
                    AskItemButton(
                        title: "问问这条",
                        identifier: "askReview-\(review.storeId)",
                        pullCorner: false,
                        entry: .record,
                        item: { attachment },
                        suggestions: { reviewSuggestions }
                    )
                    .padding(.vertical, -8)
                    .padding(.horizontal, -7)
                }
                PlatformLogo(platform: review.platform, size: 22)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: review.platform.displayName))
            }
            if let title = shown.title, !title.isEmpty {
                Text(verbatim: title).font(.system(size: 16, weight: .bold)).foregroundStyle(Palette.ink)
            }
            Text(verbatim: shown.body)
                .font(.system(size: 15))
                .foregroundStyle(Palette.ink)
                .lineLimit(5)
                .accessibilityIdentifier("reviewBody-\(review.storeId)")
            HStack(spacing: 8) {
                Text(verbatim: meta)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                TranslationButton(review: review)
            }
            if let details = review.details {
                Text(verbatim: details)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink2)
            }
            if let reply = review.reply {
                VStack(alignment: .leading, spacing: 4) {
                    Text(reply.pending && !model.settings.demoMode ? "你的回复 · 审核中" : "你的回复")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(reply.pending ? Palette.ink2 : Palette.up)
                    Text(reply.text).font(.system(size: 14)).foregroundStyle(Palette.ink2).lineLimit(3)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.pill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                if let draft {
                    let translation = draftToTranslate == draft && draftShown?.original == draft ? draftShown?.translation : nil
                    drafted(translation ?? draft)
                } else if drafting {
                    pendingDraft
                }
                Button {
                    model.feedback.tap()
                    onReply()
                } label: {
                    Text(draft != nil && review.canReply ? AskActions.reviewReply.confirm() : String(localized: "回复"))
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(review.canReply ? Palette.paper : Palette.ink)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(review.canReply ? Palette.ink : .clear, in: Capsule())
                        .overlay { if !review.canReply { Capsule().strokeBorder(Palette.ink, lineWidth: 1.5) } }
                        .contentShape(Capsule())
                }
                .buttonStyle(TactilePressStyle(scale: 0.97))
                // Read without a key, a reply starts with importing one.
                .accessibilityIdentifier(review.canReply ? "reply-\(review.storeId)" : "addKey-\(review.storeId)")
            }
        }
        .padding(16)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .contextMenu {
            AskThisButton(title: "问问这条", entry: .record, item: { attachment }, suggestions: { reviewSuggestions })
            if review.reply == nil, review.canReply {
                AskThisButton(title: "让问问起草回复", systemImage: "pencil.line", question: String(localized: "帮我起草一条回复"), entry: .record, item: { attachment })
            }
            setAside
            if showsOff {
                Button("晒一晒", systemImage: "square.and.arrow.up", action: share)
            }
        }
        .marksSeen(.review(review.id), marked: model.newReviews.contains(review.id))
        .task(id: review) { translator.appeared(review) }
        .task(id: draftToTranslate) {
            guard let draft = draftToTranslate, draftShown?.original != draft, let source = translator.language(of: review),
                  let translation = try? await translator.previewDraft(draft, reviewer: source), !Task.isCancelled else { return }
            draftShown = (draft, translation)
        }
    }

    /// Four and five stars are worth showing off, as a share card.
    private var showsOff: Bool { review.rating >= 4 }

    private func share() { sheets.openShare(.review(review), from: .review) }

    /// The review as 问问 reads it, named by its title or the start of what it says.
    private var attachment: AskAttachment {
        let title = review.title.flatMap { $0.isEmpty ? nil : $0 } ?? String(review.body.prefix(40))
        return .review(review, title: title)
    }

    private var reviewSuggestions: [String] {
        [String(localized: "这个问题团队在修吗？"), String(localized: "还有多少人在说这个？"), String(localized: "帮我起草一条回复")]
    }

    /// 不用回: a recent review the person will not answer stops waiting for a reply, on 商店 and in 待你处理; taken back the
    /// same way.
    @ViewBuilder
    private var setAside: some View {
        if review.isRecentlyUnanswered(at: .now) {
            if model.waitsForReply(review) {
                Button("不用回", systemImage: "checkmark.circle") {
                    withAnimation(.snappy) { model.setAside(review) }
                }
            } else {
                Button("放回待回复", systemImage: "arrow.uturn.backward") {
                    withAnimation(.snappy) { model.setAside(review, false) }
                }
            }
        }
    }

    /// The draft's box while 问问 writes it, lines standing in for its words.
    private var pendingDraft: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("问问起草的回复", systemImage: "pencil.line")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Palette.ink2)
            Text(verbatim: String(repeating: "Snuffle ", count: 40))
                .font(.system(size: 14))
                .lineLimit(4)
                .redacted(reason: .placeholder)
                .phaseAnimator(reduceMotion ? [1] : [1, 0.4]) { content, opacity in content.opacity(opacity) } animation: { _ in
                    .easeInOut(duration: 0.9)
                }
                .accessibilityHidden(true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.line, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
        .accessibilityElement(children: .combine)
    }

    /// 问问's draft: dashed, since nothing is published until the person sends it.
    private func drafted(_ draft: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("问问起草的回复", systemImage: "pencil.line")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Palette.ink2)
            Text(verbatim: draft)
                .font(.system(size: 14))
                .foregroundStyle(Palette.ink)
                .lineLimit(6)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.line, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("replyDraft-\(review.storeId)")
    }

    private var meta: String {
        [
            review.author,
            Format.place(review.territory) ?? Format.language(review.language),
            Format.ago(review.createdAt),
            showsProject ? project?.name : nil
        ].compactMap { $0 }.joined(separator: " · ")
    }
}

extension Review {
    /// What a review was written on: "v3.4.1 · Samsung Galaxy S23 · Android 14 · 12 人觉得有用" on Google Play, the
    /// version for an App Store review read without a key.
    var details: String? {
        let parts = [
            appVersion.map { "v" + $0 },
            device,
            system,
            helpful.flatMap { $0 > 0 ? String(localized: "\($0) 人觉得有用") : nil }
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

struct Stars: View {
    var rating: Int
    var size: CGFloat = 11

    var body: some View {
        HStack(spacing: 1) {
            ForEach(1...5, id: \.self) { index in
                Image(systemName: index <= rating ? "star.fill" : "star")
                    .font(.system(size: size, weight: .bold))
            }
        }
        .foregroundStyle(rating <= 2 ? Palette.bad : Palette.ink)
        .accessibilityElement()
        .accessibilityLabel(String(localized: "\(rating) 星"))
    }
}
