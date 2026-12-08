import SnuffleKit
import SwiftUI

/// The model 问问 asks: the official one, counted against the person's questions, or a provider of their own with
/// their key (Pro), which counts nothing. The key stays in this iPhone's Keychain.
struct AskModelView: View {
    @Environment(AppModel.self) private var model
    @Environment(AskStore.self) private var ask
    @State private var provider: AskOwnModel.Provider?
    @State private var key = ""
    @State private var modelId = ""
    @State private var base = ""
    @State private var models: [String] = []
    @State private var check = Check.idle
    @State private var paywall = false
    @State private var keySaveTask: Task<Void, Never>?

    enum Check: Equatable { case idle, checking, ok, failed(String) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                BackButton()
                PageTitle(title: String(localized: "问问的模型"), subtitle: nil)
                CardGroup {
                    choice(nil, String(localized: "官方"))
                    ForEach(AskOwnModel.Provider.allCases) { item in
                        RowDivider()
                        choice(item, item.name)
                    }
                }
                if let provider { setup(provider) }
            }
            .padding(16)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Palette.paper)
        .toolbar(.hidden, for: .navigationBar)
        .swipesBack()
        .sheet(isPresented: $paywall) { PaywallView(reason: .ask) }
        .onAppear { load(ask.own.current?.provider) }
        .onDisappear { flushKeySave() }
        .task(id: [provider?.rawValue ?? "", key, base]) { await verify() }
    }

    private func choice(_ item: AskOwnModel.Provider?, _ title: String) -> some View {
        Button {
            guard item == nil || model.pro.isPro else { return paywall = true }
            guard item != provider else { return }
            model.feedback.select()
            flushKeySave()
            load(item)
            save()
            Analytics.askModelSet(item?.rawValue ?? "official")
        } label: {
            HStack(spacing: 12) {
                AskProviderMark(provider: item)
                Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.ink)
                Spacer(minLength: 8)
                if item != nil, !model.pro.isPro {
                    Text(verbatim: "Pro")
                        .font(.system(size: 11, weight: .heavy))
                        .foregroundStyle(Palette.paper)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Palette.ink, in: Capsule())
                } else if item == provider {
                    Image(systemName: "checkmark").font(.rowIcon).foregroundStyle(Palette.ink)
                }
            }
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("askProvider-\(item?.rawValue ?? "official")")
        .accessibilityAddTraits(item == provider ? .isSelected : [])
    }

    private func setup(_ provider: AskOwnModel.Provider) -> some View {
        CardGroup {
            if provider == .custom {
                field {
                    TextField(text: $base, prompt: Text(verbatim: "https://…/v1")) { Text(verbatim: "Base URL") }
                        .keyboardType(.URL)
                }
                .onChange(of: base) { save() }
                RowDivider()
            }
            field {
                SecureField(text: $key, prompt: Text(verbatim: "API Key")) { Text(verbatim: "API Key") }
            }
            .onChange(of: key) {
                save()
                scheduleKeySave(for: provider)
            }
            RowDivider()
            HStack(spacing: 8) {
                TextField(text: $modelId, prompt: Text("模型")) { Text("模型") }
                    .font(.system(size: 16, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onChange(of: modelId) { save() }
                if !models.isEmpty {
                    Menu {
                        ForEach(models, id: \.self) { id in
                            Button(id) { modelId = id }
                        }
                    } label: {
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.metaIcon)
                            .foregroundStyle(Palette.ink)
                            .frame(width: 44, height: 44)
                    }
                    .accessibilityLabel(String(localized: "选模型"))
                }
            }
            .frame(minHeight: 50)
            RowDivider()
            status.frame(minHeight: 44)
        }
    }

    private func field(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .font(.system(size: 16))
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .frame(minHeight: 50)
    }

    @ViewBuilder private var status: some View {
        switch check {
        case .idle:
            EmptyView()
        case .checking:
            HStack(spacing: 8) {
                ProgressView()
                Text("在连接…").font(.system(size: 13)).foregroundStyle(Palette.ink2)
            }
        case .ok:
            Label("连上了", systemImage: "checkmark.circle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.up)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.warn)
        }
    }

    // MARK: State

    private func load(_ item: AskOwnModel.Provider?) {
        provider = item
        models = []
        check = .idle
        guard let item else { return }
        let current = ask.own.current?.provider == item ? ask.own.current : nil
        key = ask.own.key(item) ?? ""
        modelId = current?.model ?? item.suggested ?? ""
        base = current?.base ?? ""
    }

    private func save() {
        ask.own.current = provider.map { AskOwnModel(provider: $0, model: modelId.trimmingCharacters(in: .whitespaces), base: $0 == .custom ? base : nil) }
    }

    private func scheduleKeySave(for provider: AskOwnModel.Provider) {
        keySaveTask?.cancel()
        let pendingKey = key
        keySaveTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            ask.own.setKey(pendingKey, for: provider)
            keySaveTask = nil
        }
    }

    private func flushKeySave() {
        guard keySaveTask != nil, let provider else { return }
        keySaveTask?.cancel()
        keySaveTask = nil
        ask.own.setKey(key, for: provider)
    }

    /// Reads the provider's models with the key, which also proves the key works.
    private func verify() async {
        guard let provider, !key.isEmpty, let url = ask.own.current?.baseURL else {
            check = .idle
            return
        }
        try? await Task.sleep(for: .milliseconds(600))
        guard !Task.isCancelled else { return }
        check = .checking
        do {
            let found = try await ask.own.models(provider, base: url, key: key.trimmingCharacters(in: .whitespacesAndNewlines))
            guard !Task.isCancelled else { return }
            models = found
            check = .ok
        } catch {
            guard !Task.isCancelled else { return }
            models = []
            let message = switch (error as? AskFailure)?.code {
            case "key": String(localized: "这个 Key 不对")
            case "offline": String(localized: "连不上")
            default: String(localized: "没读到模型列表")
            }
            check = .failed(message)
        }
    }
}
