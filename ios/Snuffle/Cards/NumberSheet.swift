import SnuffleKit
import SwiftUI

/// One number on the card being edited (a "数"): its name on the card, the people it counts (the users, or one
/// surface's), what it means and how it is counted, and swapping it for another or taking it off.
struct NumberSheet: View {
    /// The project being edited, with the card as the editor holds it.
    @Binding var project: Project
    @Binding var measured: MeasuredNumbers
    @Binding var source: Analytics.CountingSource
    let editing: CardEditing
    let slot: CardSlot
    /// The card's numbers as the editor shows them, and whether it is reading the missing ones.
    var snapshot: ProjectSnapshot
    var reading = false
    /// Called with each surface whose role changed on the counting page.
    var changed: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var named: Metric?
    @State private var replacing = false
    @State private var counting = false

    private var metric: Metric? { editing.layout[slot] }
    /// The project as the card shows it, with the names given on it.
    private var shown: Project {
        var shown = project
        shown.card = editing.layout
        return shown
    }

    var body: some View {
        ScrollView {
            if let metric { content(metric).padding(16) }
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Palette.paper.ignoresSafeArea())
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        // Each number has its own name: another one in this place starts from its own.
        .task(id: metric) {
            guard let metric, named != metric else { return }
            named = metric
            name = editing.layout.names[metric.id] ?? metric.standardTitle(in: project)
        }
        .onChange(of: name) {
            guard let metric, named == metric else { return }
            editing.name(metric, name, standard: metric.standardTitle(in: project))
        }
        .sheet(isPresented: $replacing) {
            CardMetricPicker(project: $project, measured: $measured, slot: slot, layout: editing.layout) { pick in
                editing.place(pick, at: slot, in: &project)
            }
        }
        .sheet(isPresented: $counting) {
            CountingSheet(project: $project, source: $source, changed: changed, numbers: snapshot.values, reading: reading)
        }
    }

    private func content(_ metric: Metric) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                TextField(text: $name, prompt: Text(verbatim: metric.standardTitle(in: project))) { Text("名字") }
                    .font(.system(size: 22, weight: .heavy))
                    .foregroundStyle(Palette.ink)
                    .submitLabel(.done)
                    .accessibilityIdentifier("numberName")
                Button("完成") { dismiss() }
                    .font(.system(size: 15, weight: .heavy))
                    .foregroundStyle(Palette.paper)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 40)
                    .background(Palette.ink, in: Capsule())
                    .accessibilityIdentifier("numberDone")
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(verbatim: metric.text(snapshot[metric], currency: project.revenueCurrency))
                    .font(Typeface.number(44))
                    .foregroundStyle(Palette.ink)
                    .contentTransition(.numericText())
                if let reference = metric.reference(in: snapshot) {
                    Text(reference.text).font(.system(size: 14, weight: .semibold)).foregroundStyle(reference.tone.color)
                }
            }
            .accessibilityElement(children: .combine)
            scopes(metric)
            Text(verbatim: metric.explanation(in: shown))
                .font(.system(size: 14))
                .foregroundStyle(Palette.ink2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
            CardGroup {
                if metric.followsCounting {
                    Button { counting = true } label: {
                        row(String(localized: "口径"), detail: metric.source == .revenueSetting ? project.revenueLine : project.countingLine, symbol: "chevron.forward")
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("numberCounting")
                    RowDivider()
                }
                Button { replacing = true } label: {
                    row(String(localized: "换一个数"), detail: nil, symbol: "arrow.left.arrow.right")
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("replaceNumber")
                if editing.layout.removing(slot) != editing.layout {
                    RowDivider()
                    Button {
                        editing.remove(slot)
                        dismiss()
                    } label: {
                        row(String(localized: "移除"), detail: nil, symbol: "minus.circle", tone: Palette.bad)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("removeNumber")
                }
            }
        }
    }

    /// The people the number counts: the users, or one surface's, when it can be counted per surface.
    @ViewBuilder
    private func scopes(_ metric: Metric) -> some View {
        let base = metric.base
        if let number = SurfaceNumber(base), case let surfaces = project.scopes(base), !surfaces.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    chip(String(localized: "用户"), metric: base, current: metric, id: "users")
                    ForEach(surfaces) { surface in
                        chip(surface.title, metric: .surface(surface.id, number), current: metric, id: surface.id)
                    }
                }
            }
            .scrollIndicators(.hidden)
        }
    }

    private func chip(_ title: String, metric: Metric, current: Metric, id: String) -> some View {
        let chosen = metric == current
        return Button {
            withAnimation(.snappy) { editing.place(metric, at: slot) }
        } label: {
            Text(verbatim: title)
                .font(.system(size: 14, weight: chosen ? .bold : .semibold))
                .foregroundStyle(chosen ? Palette.paper : Palette.ink)
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .background(chosen ? Palette.ink : Palette.card, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
        .accessibilityIdentifier("scope-\(id)")
    }

    private func row(_ title: String, detail: String?, symbol: String, tone: Color = Palette.ink) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title).font(.system(size: 16, weight: .semibold)).foregroundStyle(tone)
                if let detail {
                    Text(verbatim: detail).font(.system(size: 12)).foregroundStyle(Palette.ink2).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: symbol).font(.metaIcon).foregroundStyle(tone == Palette.ink ? Palette.ink2 : tone)
        }
        .frame(minHeight: 56)
        .contentShape(Rectangle())
    }
}
