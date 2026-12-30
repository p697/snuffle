import Foundation
@testable import SnuffleKit
import Testing

struct RefreshLogTests {
    let log = RefreshLog(directory: FileManager.default.temporaryDirectory.appending(path: "refresh-log-\(UUID().uuidString)"))
    let project = Project(name: "Pocket Ferry", tint: .ink)
    let shanghai = TimeZone(identifier: "Asia/Shanghai")!

    func date(_ text: String) -> Date { try! Date(text, strategy: .iso8601) }

    func snapshot(_ values: [Metric: Double], failures: [SourceFailure] = []) -> ProjectSnapshot {
        ProjectSnapshot(projectId: project.id, fetchedAt: date("2026-12-30T04:00:00Z"), dayStart: date("2026-12-29T16:00:00Z"), values: values, failures: failures)
    }

    func record(_ at: String, number: Int = 1, place: RefreshRecord.Place = .app, _ projects: [RefreshRecord.ProjectEntry] = []) -> RefreshRecord {
        RefreshRecord(at: date(at), zone: shanghai, place: place, trigger: "manual", number: number, projects: projects)
    }

    @Test func keepsWhatMovedAndLeavesOutWhatDidNot() {
        let before = snapshot([.newUsers: 10, .revenue: 0, .orders: 0])
        let after = snapshot([.newUsers: 24, .revenue: 4.99, .orders: 1])
        let moved = RefreshRecord.ProjectEntry(project, snapshot: after, change: SnapshotChange(from: before, to: after, metrics: [.newUsers, .revenue, .orders]))
        #expect(moved.outcome == .moved)
        #expect(moved.changes[Metric.newUsers.id] == 14)
        #expect(moved.values[Metric.newUsers.id] == 24)
        #expect(moved.values[Metric.revenue.id] == 4.99)

        let quiet = RefreshRecord.ProjectEntry(project, snapshot: after, change: SnapshotChange.none)
        #expect(quiet.outcome == .quiet)
        #expect(quiet.values.isEmpty && quiet.changes.isEmpty)

        // The day's first read has nothing to compare with, but its numbers are where the day starts from.
        let first = RefreshRecord.ProjectEntry(project, snapshot: before, change: nil)
        #expect(first.outcome == .unknown)
        #expect(first.values[Metric.newUsers.id] == 10)
    }

    @Test func aNewReviewIsNotAQuietRefresh() {
        let review = Review(storeId: "r1", platform: .appStore, projectId: project.id, rating: 5, title: "Great", body: "Love it", createdAt: date("2026-12-30T03:00:00Z"))
        let entry = RefreshRecord.ProjectEntry(project, snapshot: snapshot([.newUsers: 3]), change: SnapshotChange.none, newReviews: [review])
        #expect(entry.outcome == .moved)
        #expect(entry.reviews == [RefreshRecord.NewReview(id: review.id, stars: 5)])
        #expect(entry.values[Metric.newUsers.id] == 3)
    }

    @Test func readsBackInOrderAcrossMonths() {
        let entry = RefreshRecord.ProjectEntry(project, snapshot: snapshot([.newUsers: 10]), change: nil)
        let december = record("2026-12-31T23:59:30Z", number: 1, [entry])
        let january = record("2027-01-01T00:00:10Z", number: 2, place: .widget, [entry])
        log.append(january)
        log.append(december)
        #expect(log.records(from: date("2026-12-01T00:00:00Z"), to: date("2027-02-01T00:00:00Z")) == [december, january])
        #expect(log.records(from: date("2027-01-01T00:00:00Z"), to: date("2027-01-02T00:00:00Z")) == [january])
        #expect(log.records(from: date("2026-12-01T00:00:00Z"), to: date("2026-12-31T23:59:30Z")).isEmpty)
        #expect((try? FileManager.default.contentsOfDirectory(atPath: log.directory.path()))?.sorted() == ["2026-12.jsonl", "2027-01.jsonl"])
    }

    @Test func aLineCutShortSpoilsOnlyItself() throws {
        log.append(record("2026-12-30T01:00:00Z", number: 1))
        let file = log.directory.appending(path: "2026-12.jsonl")
        try (Data(contentsOf: file) + Data("\n{\"at\":17".utf8)).write(to: file)
        log.append(record("2026-12-30T02:00:00Z", number: 3))
        #expect(log.records(from: date("2026-12-30T00:00:00Z"), to: date("2026-12-31T00:00:00Z")).map(\.number) == [1, 3])
    }

    @Test func writersNeverMixLines() async {
        await withTaskGroup(of: Void.self) { group in
            for number in 1...200 {
                group.addTask { log.append(record("2026-12-30T01:00:00Z", number: number)) }
            }
        }
        let numbers = log.records(from: date("2026-12-30T00:00:00Z"), to: date("2026-12-31T00:00:00Z")).map(\.number)
        #expect(Set(numbers) == Set(1...200) && numbers.count == 200)
    }

    @Test func aDeletedProjectLeavesTheRefreshes() {
        let other = Project(name: "Other", tint: .ink)
        let numbers = snapshot([.newUsers: 10])
        log.append(record("2026-12-30T01:00:00Z", [RefreshRecord.ProjectEntry(project, snapshot: numbers, change: nil), RefreshRecord.ProjectEntry(other, snapshot: numbers, change: nil)]))
        log.append(record("2026-12-30T02:00:00Z", [RefreshRecord.ProjectEntry(project, snapshot: numbers, change: nil)]))
        log.forget(project: project.id)
        let kept = log.records(from: date("2026-12-30T00:00:00Z"), to: date("2026-12-31T00:00:00Z"))
        #expect(kept.map { $0.projects.map(\.id) } == [[other.id], []])
    }

    /// A year of a heavy user stays small: fifty refreshes a day of four projects, a third of them with something new.
    @Test func aHeavyYearStaysSmall() throws {
        let numbers = snapshot(Dictionary(uniqueKeysWithValues: (Metric.sales + MetricsInUse.board + [.newUsers]).map { ($0, 12_345.67) }))
        let moved = RefreshRecord.ProjectEntry(project, snapshot: numbers, change: SnapshotChange(deltas: [.newUsers: 3, .activeToday: 5]))
        let quiet = RefreshRecord.ProjectEntry(project, snapshot: numbers, change: SnapshotChange.none)
        for index in 0..<30 {
            log.append(record("2026-12-30T01:00:00Z", Array(repeating: index % 3 == 0 ? moved : quiet, count: 4)))
        }
        let size = try Data(contentsOf: log.directory.appending(path: "2026-12.jsonl")).count
        let year = Double(size) / 30 * 50 * 365 / 1_000_000
        #expect(year < 25)
    }
}
