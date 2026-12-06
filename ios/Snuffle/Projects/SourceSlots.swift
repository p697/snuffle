import SnuffleKit
import SwiftUI

/// The sources a project can read, as tiles: the connected ones in colour with a tick, the missing ones faded with a
/// plus. The shape says what words would have to: a project holds them all, and more can be added here.
struct SourceSlots: View {
    var project: Project
    /// Sources that did not answer in the last refresh, marked instead of ticked.
    var failed: Set<ConnectorID> = []
    /// A source just connected, ringed for a moment.
    var highlighted: ConnectorID?
    /// A short line under a tile (what it reads, what went wrong); nil leaves tiles to their names.
    var detail: ((ConnectorID) -> String?)?
    /// A connected tile; nil leaves it as a picture.
    var open: ((ConnectorID) -> Void)?
    /// A missing tile; nil leaves it as a picture (demo projects cannot change).
    var connect: ((ConnectorID) -> Void)?
    @Environment(\.accent) private var accent

    /// Three tiles a row, so the row never squeezes however many connectors there are.
    static let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)

    /// Not lazy: a handful of tiles, often below the fold of a project page, where a lazy grid would leave them unmade.
    var body: some View {
        let ids = Connectors.ids
        let connected = Set(project.links.map(\.connector))
        Grid(horizontalSpacing: 10, verticalSpacing: 10) {
            ForEach(Array(stride(from: 0, to: ids.count, by: 3)), id: \.self) { start in
                GridRow {
                    ForEach(start..<start + 3, id: \.self) { index in
                        if index < ids.count { tile(ids[index], connected: connected.contains(ids[index])) } else { Color.clear.gridCellUnsizedAxes([.horizontal, .vertical]) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func tile(_ platform: ConnectorID, connected: Bool) -> some View {
        // A tile with nothing to do is a picture, not a disabled button, so it keeps its colour.
        if let action = connected ? open.map({ open in { open(platform) } }) : connect.map({ connect in { connect(platform) } }) {
            Button(action: action) { face(platform, connected: connected) }
                .buttonStyle(.plain)
                .accessibilityLabel(connected ? String(localized: "\(platform.displayName) 已连接") : String(localized: "接上 \(platform.displayName)"))
                .accessibilityIdentifier(connected ? "source-\(platform.rawValue)" : "addSource-\(platform.rawValue)")
        } else {
            face(platform, connected: connected)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(connected ? Text("\(platform.displayName) 已连接") : Text(verbatim: platform.displayName))
        }
    }

    private func face(_ platform: ConnectorID, connected: Bool) -> some View {
        VStack(spacing: 8) {
            PlatformLogo(platform: platform, size: 40)
                .saturation(connected ? 1 : 0)
                .opacity(connected ? 1 : 0.4)
                .overlay(alignment: .topTrailing) { badge(platform, connected: connected).offset(x: 7, y: -7) }
            Text(platform.displayName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(connected ? Palette.ink : Palette.ink2)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let detail {
                // Every tile keeps the line, so a row stays even when only some say something.
                Text(verbatim: (connected ? detail(platform) : nil) ?? " ")
                    .font(.system(size: 10, weight: failed.contains(platform) ? .bold : .regular))
                    .foregroundStyle(failed.contains(platform) ? Palette.warn : Palette.ink2)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.horizontal, 6)
                    .padding(.top, -4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            if highlighted == platform {
                RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Palette.up, lineWidth: 2.5)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func badge(_ platform: ConnectorID, connected: Bool) -> some View {
        let symbol = !connected ? "plus" : failed.contains(platform) ? "exclamationmark" : "checkmark"
        let fill = !connected ? accent : failed.contains(platform) ? Palette.warn : Palette.up
        Image(systemName: symbol)
            .font(.system(size: 9, weight: .black))
            .foregroundStyle(connected ? Color.white : Palette.onAccent)
            .frame(width: 18, height: 18)
            .background(fill, in: Circle())
            .overlay(Circle().strokeBorder(Palette.card, lineWidth: 2))
    }
}
