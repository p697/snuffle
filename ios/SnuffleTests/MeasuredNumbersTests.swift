import SnuffleKit
import XCTest
@testable import Snuffle

/// The metric library's numbers while a person flips counting and scope back and forth.
@MainActor
final class MeasuredNumbersTests: XCTestCase {
    func testNumbersFromAnotherScopeAreNeverShown() {
        let surfaces = [
            ProjectSurface(id: "ios", rule: .app(library: nil, systems: ["iOS"])),
            ProjectSurface(id: "android", rule: .app(library: nil, systems: ["Android"])),
            ProjectSurface(id: "visitors", rule: .web(hosts: [], visitors: true), counted: false),
        ]
        let apps = MetricSettings(newUsers: .firstSeen, revenue: .revenueCat, surfaces: surfaces)
        var iosOnly = apps
        iosOnly.surfaces?[1].counted = false
        var measured = MeasuredNumbers()
        measured.add([.activeMonth: 814, .mrr: 86], countedAs: apps)
        XCTAssertEqual(measured.values(countedAs: apps), [.activeMonth: 814, .mrr: 86])

        // Android off: only what does not follow the scope is still shown until it is read again.
        XCTAssertEqual(measured.values(countedAs: iosOnly), [.mrr: 86])
        measured.add([.activeMonth: 174], countedAs: iosOnly)
        XCTAssertEqual(measured.values(countedAs: iosOnly), [.activeMonth: 174, .mrr: 86])

        // Android back on: the iOS-only number is not taken for the first scope's.
        XCTAssertEqual(measured.values(countedAs: apps), [.mrr: 86])
    }
}
