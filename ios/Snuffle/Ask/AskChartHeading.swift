import SnuffleKit
import SwiftUI

/// A paired chart keeps both original snapshots and both source queries. An attachment is all-or-nothing.
struct AskChartHeading: View {
    let title: String
    let source: ConnectorID?
    let attachments: [AskAttachment]
    var sources: [AskStep] = []
    var selection = AskChartSelection()
    var panel: AskExploration.Panel?
    @Environment(AskStore.self) private var ask: AskStore?
    @Environment(\.stillFigures) private var still
    @Environment(\.adaptive) private var adaptive
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showSources = false
    @State private var insufficientRoom = false

    var body: some View {
        HStack(spacing: 6) {
            if !still && !sources.isEmpty {
                HStack(spacing: 4) {
                    heading
                    Image(systemName: "info.circle")
                        .font(.footnote).foregroundStyle(Palette.ink2)
                        .accessibilityHidden(true)
                }
                // Keep the source and multiline heading readable as separate accessibility elements.
                .overlay {
                    Button {
                        showSources = true
                        Analytics.askEvidence(.openSource)
                    } label: {
                        Color.clear.frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("看数据来源"))
                    .accessibilityIdentifier("askChartSource")
                }
            } else { heading }
            Spacer(minLength: 8)
            if !attachments.isEmpty && !still {
                let attached = ask?.attached ?? []
                AskAttachButton(attached: attachments.allSatisfy { selection.matches($0, in: attached, panel: panel) }) {
                    guard let ask else { return }
                    if !ask.attachCharts(attachments, selection: selection, panel: panel), ask.projectIssue == nil, attachments.count > 1 {
                        insufficientRoom = true
                    }
                }
                .padding(.vertical, -9)
                .padding(.trailing, -8)
            }
        }
        .frame(minHeight: 26)
        .alert("请先移除部分附件，再附上这两张图。", isPresented: $insufficientRoom) {
            Button("好") {}
        }
        .sheet(isPresented: $showSources) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        SectionLabel(String(localized: "数据来源"))
                        Spacer()
                        RoundIconButton(systemName: "xmark", label: String(localized: "完成")) { showSources = false }
                    }
                    CardGroup {
                        ForEach(sources.indices, id: \.self) { index in
                            if index > 0 { RowDivider() }
                            let step = sources[index]
                            AskSourceDisclosure(source: step.source?.displayName ?? title, platform: step.source, title: step.title,
                                                readAt: step.readAt, query: step.query)
                        }
                    }
                }.padding(16)
            }
            .background(Palette.paper.ignoresSafeArea())
            .presentationDetents(adaptive.isShortHeight || typeSize.isAccessibilitySize ? [.large] : [.medium, .large])
            .disableVerticalToolbarIfAvailable()
        }
    }

    private var heading: some View {
        SourceLine(title: title, caption: source?.displayName, platform: source, bold: true)
    }
}
