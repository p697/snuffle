import Foundation
import Testing
@testable import SnuffleKit

@Suite("Global search")
struct GlobalSearchTests {
    @Test func termsExpandBilingualSynonymsAndPreserveExplicitRefs() {
        let retention = SearchTerms("留存")
        #expect(retention.allowsRemote)
        #expect(retention.exactRef == nil)
        #expect(retention.synonyms.contains("retention"))
        #expect(retention.remoteInsightQueries == ["留存", "retention"])
        #expect(retention.remoteWorkWords.contains("retention"))

        let linearRef = SearchTerms("lum-212")
        #expect(linearRef.exactRef == .linear("LUM-212"))
        #expect(linearRef.allowsRemote)

        let githubRef = SearchTerms("#485")
        #expect(githubRef.exactRef == .github(repository: nil, number: 485))

        let qualifiedRef = SearchTerms("lumen/app#485")
        #expect(qualifiedRef.exactRef == .github(repository: "lumen/app", number: 485))

        // Bare digits should not be mistaken for a PR number so "30" still matches "30 日活跃".
        let bareNumber = SearchTerms("30")
        #expect(bareNumber.exactRef == nil)
    }

    @Test func matchScoresPrimaryAboveDescriptionAndGeneratesSnippet() {
        let terms = SearchTerms("留存")

        let titleHit = SearchMatch.evaluate(terms, primary: ["次周留存"], secondary: [])
        let synonymTitleHit = SearchMatch.evaluate(terms, primary: ["Weekly retention"], secondary: [])
        let descHit = SearchMatch.evaluate(
            terms,
            primary: ["Pro 订阅表现"],
            secondary: [("监控 3.2 同步升级后订阅用户的次月留存表现和续费率变化", true)]
        )

        #expect(titleHit != nil)
        #expect(synonymTitleHit != nil)
        #expect(descHit != nil)
        #expect(titleHit!.score > descHit!.score)
        #expect(descHit!.score > synonymTitleHit!.score)
        #expect(descHit!.matchedPrimary == false)
        #expect(descHit!.snippet?.contains("留存") == true)
    }

    @Test func exactRefMatchScoresHighest() {
        let terms = SearchTerms("LUM-212")
        let exact = SearchMatch.evaluate(terms, primary: ["LUM-212", "iPad missing notebooks"], exactRefMatch: true)
        let mention = SearchMatch.evaluate(terms, primary: ["#485", "Fix migration"], secondary: [("Closes LUM-212", true)])
        #expect(exact != nil && mention != nil)
        #expect(exact!.score > mention!.score)
    }

    @Test func dashboardSummariesDecodeDescriptionsAndSearchHitsParseTagsAndDashboards() throws {
        let dashboardJSON = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {
          "results": [
            {
              "id": 10,
              "name": "Growth",
              "description": "Core retention and funnel health",
              "pinned": true,
              "tags": ["growth", "retention"]
            }
          ]
        }
        """.utf8))
        let summaries = DashboardReading.summaries(dashboardJSON, primary: 10)
        #expect(summaries.count == 1)
        #expect(summaries[0].description == "Core retention and funnel health")
        #expect(summaries[0].tags == ["growth", "retention"])

        let insightJSON = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {
          "results": [
            {
              "id": 99,
              "name": "Cohort return",
              "description": "Tracks 7-day retention for Pro users",
              "tags": ["retention", "pro"],
              "dashboards": [10],
              "query": {
                "kind": "InsightVizNode",
                "source": {
                  "kind": "RetentionQuery"
                }
              }
            },
            {
              "id": 100,
              "deleted": true,
              "name": "Deleted chart"
            }
          ]
        }
        """.utf8))
        let hits = DashboardReading.searchHits(insightJSON)
        #expect(hits.count == 1)
        #expect(hits[0].tile.id == 99)
        #expect(hits[0].tile.detail == "Tracks 7-day retention for Pro users")
        #expect(hits[0].tile.tags == ["retention", "pro"])
        #expect(hits[0].tile.dashboards == [10])
        #expect(hits[0].tile.kind == .retention)
    }

    @Test func demoProviderSearchesInsightsWorkDetailAndCode() async throws {
        let provider = DemoProvider(world: nil, latency: .zero) { _ in }
        let lumen = DemoWorld.projects[0]

        let retentionHits = try await provider.searchInsights(terms: SearchTerms("留存"), for: lumen, limit: 20)
        #expect(retentionHits.contains { $0.tile.name == "Weekly retention" })
        #expect(retentionHits.contains { $0.tile.name == "Web · Daily retention" })

        let work = await provider.searchWork(terms: SearchTerms("sync"), for: lumen, limit: 12)
        #expect(work.items.contains { $0.source == .github && $0.ref.contains("#485") })
        #expect(work.items.contains { $0.source == .linear && $0.ref == "LUM-212" })

        let exactWork = await provider.searchWork(terms: SearchTerms("LUM-212"), for: lumen, limit: 12)
        #expect(exactWork.items.contains { $0.ref == "LUM-212" })

        if let lum212 = exactWork.items.first(where: { $0.ref == "LUM-212" }) {
            let detail = try await provider.workDetail(for: lum212, in: lumen)
            #expect(detail?.item.ref == "LUM-212")
        } else {
            Issue.record("Expected LUM-212 in DemoWork")
        }

        let code = try await provider.searchCode(words: ["paywall"], for: lumen)
        #expect(code.total > 0)
        #expect(code.hits.contains { $0.path.contains("Paywall") })
    }
}
