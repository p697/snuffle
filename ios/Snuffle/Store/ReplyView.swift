import SnuffleKit
import SwiftUI
import Translation

/// Writing a public reply to a store review.
struct ReplyView: View {
    var review: Review
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var sending = false
    @State private var confirming = false
    @State private var error: String?
    @Environment(ReviewTranslator.self) private var translator
    /// Sending the reply in the reviewer's language; on when the person read the review translated.
    @State private var translates = false
    @State private var translation: TranslationSession.Configuration?
    /// The reply as typed, and what it became in the reviewer's language.
    @State private var translated: (text: String, result: String)?

    private var project: Project? { model.projects.first { $0.id == review.projectId } }

    private var limit: Int { review.platform == .appStore ? 5970 : 350 }

    private var typed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The reviewer's language, when the reply can be sent in it.
    private var reviewerLanguage: Locale.Language? { translator.language(of: review) }

    private var needsTranslation: Bool { translates && reviewerLanguage != nil && !typed.isEmpty }

    /// What gets published: the translation while it is translating, nil until the translation catches up.
    private var outgoing: String? {
        guard needsTranslation else { return typed }
        return translated?.text == typed ? translated?.result : nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    original
                    editor
                    if reviewerLanguage != nil { translationToggle }
                    if needsTranslation { preview }
                    counter
                    if let error {
                        Text(error).font(.system(size: 14)).foregroundStyle(Palette.bad)
                    }
                    Text(review.platform == .appStore ? "回复会公开显示在 App Store，Apple 审核后才会出现，通常需要一天。" : "回复会公开显示在 Google Play，评论者会收到通知。")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.ink2)
                }
                .padding(16)
            }
            .background(Palette.paper)
            .navigationTitle("回复")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(sending ? "发送中…" : "发布") { confirming = true }
                        .disabled(typed.isEmpty || outgoing == nil || sending)
                        .accessibilityIdentifier("publishReply")
                }
            }
            .confirmationDialog("公开发布这条回复？", isPresented: $confirming, titleVisibility: .visible) {
                Button("发布到 \(review.platform.displayName)") { Task { await send() } }
                Button("再改改", role: .cancel) {}
            } message: {
                Text("发布后所有人都能在商店里看到。")
            }
            .onAppear {
                if case .translated = translator.status(review) { translates = true }
            }
            .task(id: needsTranslation ? typed : nil) {
                guard needsTranslation, translated?.text != typed, let target = reviewerLanguage else { return }
                #if DEBUG
                if ReviewTranslator.fakes { translated = (typed, ReviewTranslator.fake(typed)); return }
                #endif
                // Waits for a pause in typing.
                guard (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
                let source = ReviewLanguage.recognized(typed) ?? translator.reader
                // Typed in the reviewer's language already: it goes as typed.
                if ReviewLanguage.reads(source, as: target) {
                    translated = (typed, typed)
                } else if translation?.source == source, translation?.target == target {
                    translation?.invalidate()
                } else {
                    translation = .init(source: source, target: target)
                }
            }
            .translationTask(translation) { session in
                let typed = typed
                do {
                    translated = (typed, try await translator.translate(typed, with: session))
                } catch {
                    // Turned down the download, or the words would not translate: the reply goes as typed.
                    if !Task.isCancelled { translates = false }
                }
            }
        }
    }

    private var original: some View {
        let shown = translator.shown(review)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Stars(rating: review.rating)
                Spacer()
                Text([review.author, Format.place(review.territory) ?? Format.language(review.language)].compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink2)
            }
            if let title = shown.title, !title.isEmpty {
                Text(verbatim: title).font(.system(size: 16, weight: .bold))
            }
            Text(verbatim: shown.body).font(.system(size: 15))
            HStack(spacing: 8) {
                if let details = review.details {
                    Text(verbatim: details).font(.system(size: 12)).foregroundStyle(Palette.ink2)
                }
                Spacer(minLength: 0)
                TranslationButton(review: review, offersDownload: false)
            }
        }
        .padding(16)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(String(localized: "你的回复"))
            TextEditor(text: $text)
                .font(.system(size: 15))
                .scrollContentBackground(.hidden)
                .padding(10)
                .frame(minHeight: 160)
                .background(Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Palette.line))
                .accessibilityIdentifier("replyText")
        }
    }

    private var translationToggle: some View {
        Toggle(isOn: $translates) {
            Label(String(localized: "译成\(Format.language(reviewerLanguage?.minimalIdentifier) ?? "")"), systemImage: "translate")
                .font(.system(size: 15, weight: .bold))
        }
        .tint(Palette.up)
        .padding(.horizontal, 14)
        .frame(minHeight: 52)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityIdentifier("translateReply")
    }

    /// The reply in the reviewer's language, as it will be published.
    private var preview: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("将发布").font(.system(size: 12, weight: .bold)).foregroundStyle(Palette.stripMuted)
            if let outgoing {
                Text(verbatim: outgoing).font(.system(size: 15)).foregroundStyle(Palette.stripText).textSelection(.enabled)
            } else {
                ProgressView().tint(Palette.stripText)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.strip, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var counter: some View {
        let count = (outgoing ?? typed).count
        return Text(verbatim: "\(count) / \(limit)")
            .font(.system(size: 12).monospacedDigit())
            .foregroundStyle(count > limit ? Palette.bad : Palette.ink2)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private func send() async {
        sending = true
        error = nil
        defer { sending = false }
        let reply = outgoing ?? typed
        do {
            try await model.reply(to: review, text: reply)
            Analytics.reviewReplyResolved(review.platform, translated: reply != typed, error: nil)
            dismiss()
        } catch {
            Analytics.reviewReplyResolved(review.platform, translated: reply != typed, error: error)
            self.error = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
