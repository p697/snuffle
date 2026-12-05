import SnuffleKit
import SwiftUI

/// Shared by the Ask tab's sheet and the page pushed from general settings.
struct AskSettingsView: View {
    @Environment(AskStore.self) private var ask
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accent) private var accent
    @Environment(\.colorScheme) private var scheme
    @State private var retrying = false
    @State private var details = false
    var pushed = false

    var body: some View {
        let provider = ask.ownModel?.model.provider
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    if pushed { BackButton() }
                    Text("问问设置").font(Typeface.title(32))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if !pushed {
                        RoundIconButton(systemName: "xmark", label: String(localized: "完成")) { dismiss() }
                            .accessibilityIdentifier("askSettingsClose")
                    }
                }
                VStack(alignment: .leading, spacing: 14) {
                    if let provider {
                        Image(systemName: "key.fill").accessibilityHidden(true)
                        Text(provider.name).font(Typeface.title(28))
                        Text("使用自己的模型时，不消耗官方额度。").font(.subheadline)
                    } else if ask.consented, let account = ask.balance {
                        allowance(account)
                    } else {
                        Text("额度").font(Typeface.title(24))
                        if !ask.consented {
                            Text("启用问问后可查看额度。").font(.subheadline)
                        } else if let failure = ask.accountFailure {
                            Text(AskQuota.readError(failure))
                            Button("重试") {
                                retrying = true
                                Task {
                                    await ask.refreshAccount(force: true)
                                    retrying = false
                                }
                            }
                                .disabled(retrying)
                                .buttonStyle(.bordered)
                        } else {
                            ProgressView().tint(Palette.stripText)
                        }
                    }
                    if ask.consented, provider != nil || ask.balance != nil {
                        Divider().overlay(Palette.stripMuted.opacity(0.4))
                        Button {
                            details = true
                        } label: {
                            HStack {
                                Text("额度详情与加油包").font(.subheadline.weight(.semibold))
                                Spacer()
                                Image(systemName: "chevron.forward")
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("askSettingsQuotaDetails")
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(Palette.stripText)
                .background(Palette.strip, in: RoundedRectangle(cornerRadius: 24))
                SectionLabel(String(localized: "偏好设置"))
                CardGroup {
                    NavigationLink { AskModelView() } label: {
                        preference(String(localized: "问问的模型"), value: provider?.name ?? String(localized: "官方")) {
                            AskProviderMark(provider: provider)
                        }
                    }
                    .accessibilityIdentifier("settingsAskModel")
                    RowDivider()
                    NavigationLink { MemoryView(pushed: true) } label: {
                        preference(String(localized: "问问记得的事"), value: Format.number(ask.memory.notes.count)) {
                            Image(systemName: "brain")
                                .font(.rowIcon)
                                .frame(width: 34, height: 34)
                                .background(Palette.pill, in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                    .accessibilityIdentifier("settingsAskMemory")
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.ink)
            .padding(16)
        }
        .sheetPage()
        .sheet(isPresented: $details) { AskQuotaSheet() }
        .task { if ask.consented { await ask.refreshAccount() } }
    }

    private func allowance(_ account: AskAccount) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(account.onBonus ? String(localized: "加油包") : String(localized: "官方额度剩余"))
                    .font(.headline)
                Spacer()
                Text(AskQuota.plan(account.plan)).font(.caption.bold())
                    .padding(.horizontal, 9).padding(.vertical, 4)
                    .overlay(Capsule().strokeBorder(Palette.stripMuted))
            }
            Text(account.gaugeText).font(Typeface.number(64))
                .lineLimit(1).minimumScaleFactor(0.6)
            Canvas { context, size in
                let pitch = size.width / 40
                var segments = Path()
                for index in 0..<40 {
                    segments.addRect(CGRect(x: CGFloat(index) * pitch, y: 0, width: max(0, pitch - 2), height: size.height))
                }
                context.fill(segments, with: .color(Palette.stripMuted.opacity(0.35)))
                context.clip(to: Path(CGRect(x: 0, y: 0, width: size.width * account.gauge, height: size.height)))
                context.fill(segments, with: .color(scheme == .dark ? Palette.stripText : account.state == .ok ? accent : account.gaugeColor))
            }
            .frame(height: 10)
            .flipsForRightToLeftLayoutDirection(true)
            .accessibilityHidden(true)
            HStack(alignment: .top, spacing: 14) {
                metric(String(localized: "今天用了"), value: AskQuota.share(account.today))
                metric(String(localized: "恢复"), value: Format.weekday(account.resetsAt))
            }
        }
    }

    private func metric(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(Palette.stripMuted)
            Text(value).font(.subheadline.bold()).monospacedDigit()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func preference(_ title: String, value: String, @ViewBuilder icon: () -> some View) -> some View {
        HStack(spacing: 10) {
            icon().accessibilityHidden(true)
            Text(title).font(.body.weight(.semibold))
            Spacer(minLength: 4)
            Text(value).font(.subheadline).foregroundStyle(Palette.ink2)
            Image(systemName: "chevron.forward").font(.caption.bold()).foregroundStyle(Palette.mute)
        }
        .frame(minHeight: 60)
        .contentShape(Rectangle())
    }
}

/// The mark follows the provider that actually answers. An incomplete own-key configuration still uses official.
struct AskProviderMark: View {
    var provider: AskOwnModel.Provider?

    var body: some View {
        Group {
            if let provider {
                if provider == .custom {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(.system(size: 15, weight: .semibold))
                } else {
                    Image("model-" + provider.rawValue)
                        .renderingMode(.template).resizable().scaledToFit()
                }
            } else {
                Image("model-official").resizable().scaledToFit()
            }
        }
        .foregroundStyle(Palette.ink)
        .frame(width: 21, height: 21)
        .frame(width: 34, height: 34)
        .background(Palette.pill, in: RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
    }
}
