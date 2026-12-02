import Observation
import SnuffleKit
import SwiftUI

/// One dashboard as its page reads it. Opening it asks PostHog once for every chart and the results it already holds,
/// computing nothing; a chart is run only once it comes into view (its row's task calls `need`), at most three at a
/// time, because PostHog's query allowance is the whole team's. Pulling the page runs charts afresh as they show.
@MainActor @Observable
final class DashboardRun {
    let ref: DashboardRef
    private(set) var detail: DashboardDetail?
    private(set) var results: [Int: InsightResult] = [:]
    /// What each result draws, worked out off the main thread as results land.
    private(set) var shapes: [Int: InsightResult.Shape] = [:]
    /// Charts being computed now, and charts in view waiting for their turn.
    private(set) var running: Set<Int> = []
    private var waiting: Set<Int> = []
    private(set) var failures: [Int: String] = [:]
    private(set) var loadError: String?
    /// Bumped by a pull: charts run again, computed afresh, as they come into view.
    private(set) var generation = 0
    @ObservationIgnored private var ranIn: [Int: Int] = [:]
    @ObservationIgnored private let gate = Gate(limit: 3)

    /// A result PostHog computed this recently is shown without asking again.
    static let freshFor: TimeInterval = 5 * 60

    init(ref: DashboardRef) {
        self.ref = ref
    }

    var tiles: [InsightTile] { detail?.tiles ?? [] }
    private(set) var chartCount = 0
    private var tileNames: [Int: String] = [:]

    func name(of tile: InsightTile) -> String { tileNames[tile.id] ?? tile.name }

    func load(_ project: Project, provider: any DataProvider) async {
        do {
            let detail = try await provider.dashboard(ref, for: project)
            // What PostHog last computed, read and drawn off the main thread; what this page computed since stays.
            let currency = project.posthog?.baseCurrency
            let known = results.mapValues(\.fetchedAt)
            let drawn = await Task.detached(priority: .userInitiated) {
                detail.tiles.compactMap { tile -> (Int, InsightResult, InsightResult.Shape)? in
                    guard let cached = detail.cachedResult(for: tile), (known[tile.id] ?? .distantPast) < cached.fetchedAt else { return nil }
                    return (tile.id, cached, cached.shape(for: tile, currency: currency))
                }
            }.value
            // A visible row may have finished refreshing while the dashboard cache was being decoded.
            for (id, result, shape) in drawn where (results[id]?.fetchedAt ?? .distantPast) < result.fetchedAt {
                results[id] = result
                shapes[id] = shape
            }
            tileNames = DashboardShelf.tileNames(detail.tiles)
            chartCount = detail.tiles.count { $0.kind != .text }
            self.detail = detail
            loadError = nil
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            if detail == nil { loadError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
        }
    }

    /// Reads the dashboard again; the charts in view then compute afresh.
    func reload(_ project: Project, provider: any DataProvider) async {
        generation += 1
        await load(project, provider: provider)
    }

    /// Runs a chart that came into view, unless its result is fresh or it already ran since the last pull. Waits its
    /// turn; scrolling it out of view while it waits gives the turn up.
    func need(_ tile: InsightTile, project: Project, provider: any DataProvider, now: Date = Date()) async {
        guard tile.canDraw, ranIn[tile.id] != generation, !running.contains(tile.id), !waiting.contains(tile.id) else { return }
        if generation == 0, let result = results[tile.id], now.timeIntervalSince(result.fetchedAt) < Self.freshFor { return }
        let round = generation
        ranIn[tile.id] = round
        waiting.insert(tile.id)
        let entered = await gate.enter()
        waiting.remove(tile.id)
        guard entered, !Task.isCancelled else {
            if entered { gate.leave() }
            ranIn[tile.id] = nil
            return
        }
        running.insert(tile.id)
        defer {
            running.remove(tile.id)
            gate.leave()
        }
        do {
            let result = try await provider.run(tile, for: project, fresh: round > 0)
            let currency = project.posthog?.baseCurrency
            let shape = await Task.detached(priority: .userInitiated) { result.shape(for: tile, currency: currency) }.value
            results[tile.id] = result
            shapes[tile.id] = shape
            failures[tile.id] = nil
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                ranIn[tile.id] = nil
            } else {
                failures[tile.id] = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    /// Keep the last drawing on screen while its replacement is queued or running.
    func state(of tile: InsightTile) -> TileState {
        if shapes[tile.id] != nil || !tile.canDraw { return .ready }
        if let failure = failures[tile.id] { return .failed(failure) }
        if running.contains(tile.id) { return .computing }
        return .waiting
    }

    enum TileState: Equatable {
        case ready, computing, waiting
        case failed(String)
    }
}

/// Lets a few callers through at a time; the rest wait in order. A waiting caller that is cancelled leaves the line.
@MainActor
final class Gate {
    private let limit: Int
    private var busy = 0
    private var line: [(id: UUID, resume: CheckedContinuation<Bool, Never>)] = []

    init(limit: Int) {
        self.limit = limit
    }

    /// True once it is the caller's turn, false when the caller was cancelled while waiting.
    func enter() async -> Bool {
        if busy < limit {
            busy += 1
            return true
        }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { resume in
                if Task.isCancelled { resume.resume(returning: false) } else { line.append((id, resume)) }
            }
        } onCancel: {
            Task { @MainActor in self.drop(id) }
        }
    }

    /// Hands the turn to the next in line, or frees it.
    func leave() {
        if line.isEmpty {
            busy = max(0, busy - 1)
        } else {
            line.removeFirst().resume.resume(returning: true)
        }
    }

    private func drop(_ id: UUID) {
        guard let index = line.firstIndex(where: { $0.id == id }) else { return }
        line.remove(at: index).resume.resume(returning: false)
    }
}
