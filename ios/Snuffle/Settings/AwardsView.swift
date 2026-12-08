import SnuffleKit
import SwiftUI

/// 设置 › 它叼来的: every award the cat brought, newest first, two to a row. Money ones in the accent. A tap opens the
/// certificate again.
struct AwardsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accent) private var accent
    @State private var awards: [Award] = []
    @State private var open: Award?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                BackButton()
                PageTitle(title: String(localized: "它叼来的"))
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    ForEach(awards) { award in
                        Button { open = award } label: { tile(award) }
                            .buttonStyle(.plain)
                    }
                }
            }
            .padding(16)
        }
        .background(Palette.paper)
        .toolbar(.hidden, for: .navigationBar)
        .swipesBack()
        .accessibilityIdentifier("awards")
        .onAppear { awards = Self.load() }
        .fullScreenCover(item: $open) { award in
            AwardCertificate(award: award, project: project(award), brought: false)
        }
    }

    /// Newest first.
    static func load() -> [Award] {
        (SharedContainer.awards.load()?.awards ?? []).reversed()
    }

    private func project(_ award: Award) -> Project? { model.projects.first { $0.id == award.projectId } }

    private func tile(_ award: Award) -> some View {
        let text = AwardText(award)
        let money = award.kind.isMoney
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                if let project = project(award) { ProjectBadge(project: project, size: 14) }
                Text(verbatim: award.projectName)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(money ? Palette.onAccent.opacity(0.7) : Palette.mute)
            Text(verbatim: text.headline)
                .font(Typeface.number(34))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .foregroundStyle(money ? Palette.onAccent : Palette.ink)
                .padding(.top, 4)
            Text(text.label)
                .font(.system(size: 12, weight: .bold))
                .lineLimit(2)
                .foregroundStyle(money ? Palette.onAccent : Palette.ink)
            Spacer(minLength: 8)
            Text(verbatim: Format.date(award.date))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(money ? Palette.onAccent.opacity(0.7) : Palette.mute)
        }
        .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
        .padding(14)
        .background(money ? accent : Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Palette.ink, lineWidth: 2))
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(text.spoken))
        .accessibilityAddTraits(.isButton)
    }
}
