import Foundation

/// A little of the demo projects' code, for `code`: where Lumen Notes sends its analytics events and what each means,
/// and its paywall. Made up, like their repositories.
enum DemoCode {
    struct File: Sendable {
        var repository: String
        var path: String
        var text: String
    }

    /// Only snapshots actually represented here are valid. Unknown tags must not get today's file.
    static func files(at ref: String?) -> [File] {
        switch ref {
        case nil, "HEAD", "v3.2.0": files
        case "v3.1.0": [File(repository: "lumen/app", path: sharePath, text: """
            func shareResult(_ result: ReviewResult) {
                Analytics.send(.reviewShared)
                presentShareSheet(result)
            }
            """)]
        default: []
        }
    }

    static let sharePath = "Sources/Review/ResultSharing.swift"
    static let files: [File] = [
        File(repository: "lumen/app", path: sharePath, text: """
        func shareResult(_ result: ReviewResult) {
            presentShareSheet(result) { completed, error in
                guard completed, error == nil else { return }
                Analytics.send(.reviewShared)
            }
        }
        """),
        File(repository: "lumen/app", path: "Sources/Analytics/AnalyticsEvent.swift", text: """
        import Foundation

        /// Every event Lumen sends to PostHog. Names are snake_case; properties never hold note text.
        enum AnalyticsEvent {
            /// A note was saved for the first time (typed, scanned or imported). `source`: typed, scan, import.
            static func noteCreated(source: String) -> Event { Event("note_created", ["source": source]) }
            /// A spaced-repetition review began. `deck_size`: cards due.
            static func reviewStarted(deckSize: Int) -> Event { Event("review_started", ["deck_size": deckSize]) }
            /// The last card of a review was answered. `score`: share remembered, 0–100. `passed`: score ≥ 70.
            static func reviewFinished(score: Int) -> Event { Event("review_finished", ["score": score, "passed": score >= 70]) }
            /// A review was left before its last card.
            static func reviewQuit(at card: Int) -> Event { Event("review_quit", ["card": card]) }
            /// A finished review's result card was shared.
            static let reviewShared = Event("review_shared")
            /// The paywall appeared. `trigger`: limit (the 50-note free limit), settings, onboarding.
            static func paywallViewed(trigger: String) -> Event { Event("paywall_viewed", ["trigger": trigger]) }
            /// Subscribe was tapped on the paywall; StoreKit's sheet opens next.
            static func paywallSubscribeTapped(productId: String) -> Event { Event("paywall_subscribe_tapped", ["product_id": productId]) }
            /// StoreKit confirmed the purchase. Sent once per new subscription, never on renewals.
            static func subscriptionPurchased(productId: String) -> Event { Event("subscription_purchased", ["product_id": productId]) }
        }
        """),
        File(repository: "lumen/app", path: "Sources/Paywall/PaywallView.swift", text: """
        import SwiftUI

        /// Shown when a free account reaches 50 notes, from Settings, and once at the end of onboarding.
        struct PaywallView: View {
            /// Pro yearly and Pro monthly; yearly is preselected.
            let products = ["lumen.pro.yearly", "lumen.pro.monthly"]
            var body: some View {
                VStack {
                    Text("Unlimited notes, iPad sync and review stats")
                    ForEach(products, id: \\.self) { PlanRow(productId: $0) }
                    Button("Subscribe") { Analytics.send(.paywallSubscribeTapped(productId: selected)) }
                }
                .onAppear { Analytics.send(.paywallViewed(trigger: trigger)) }
            }
        }
        """)
    ]
}
