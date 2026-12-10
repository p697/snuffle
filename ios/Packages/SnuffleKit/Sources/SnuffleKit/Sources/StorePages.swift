import Foundation

/// The stores' public web pages, read without any sign-in for what no API gives: how an App Store storefront's
/// ratings split by stars, and Google Play's rating, installs and last update. Neither page is documented, so a page
/// that changes shape reads as nothing and the listing keeps what it had (`StoreListing`).
public struct StorePageClient: Sendable {
    public var http: HTTPClient

    public init(http: HTTPClient = HTTPClient()) {
        self.http = http
    }

    /// One storefront's ratings by stars, one star first; nil when the page does not say.
    public func appStoreStars(appId: String, country: String) async throws -> [Int]? {
        guard appId.allSatisfy({ $0.isASCII && $0.isNumber }), country.count == 2,
              let url = URL(string: "https://apps.apple.com/\(country.lowercased())/app/id\(appId)") else { return nil }
        let data = try await page(url, connector: .appStore)
        return StorePageParsing.appStoreStars(String(decoding: data, as: UTF8.self), appId: appId)
    }

    /// The app's Google Play page as `country`'s store shows it, in English so its date reads one way; nil when
    /// Google has no public page for it (not released yet, or testing only). The rating on it is that country's own.
    public func googlePlay(packageName: String, country: String) async throws -> StoreListing? {
        guard let html = try await googlePlayHTML(packageName: packageName, country: country) else { return nil }
        return StorePageParsing.googlePlay(html)
    }

    /// The app's Google Play icon URL in `country`'s store; nil when Google has no public page or icon for it.
    public func googlePlayIcon(packageName: String, country: String) async throws -> URL? {
        guard let html = try await googlePlayHTML(packageName: packageName, country: country) else { return nil }
        return StorePageParsing.googlePlayIcon(html)
    }

    /// The app's Google Play icon URL across candidate countries (e.g. phone region then US).
    public func googlePlayIcon(packageName: String, countries: [String]) async -> URL? {
        var seen = Set<String>()
        for country in countries.map({ $0.lowercased() }) where seen.insert(country).inserted {
            if let icon = try? await googlePlayIcon(packageName: packageName, country: country) {
                return icon
            }
        }
        return nil
    }

    private func googlePlayHTML(packageName: String, country: String) async throws -> String? {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._"))
        guard !packageName.isEmpty, packageName.unicodeScalars.allSatisfy(allowed.contains),
              country.count == 2, country.allSatisfy({ $0.isASCII && $0.isLetter }),
              let url = URL(string: "https://play.google.com/store/apps/details?id=\(packageName)&hl=en&gl=\(country.lowercased())") else { return nil }
        do {
            return String(decoding: try await page(url, connector: .googlePlay), as: UTF8.self)
        } catch SourceError.http(.googlePlay, 404, _) {
            return nil
        }
    }

    private func page(_ url: URL, connector: ConnectorID) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        do {
            return try await http.send(request, connector: connector)
        } catch SourceError.forbidden(let connector, _), SourceError.unauthorized(let connector) {
            // Nothing to sign in to: a page turned away is too many requests.
            throw SourceError.rateLimited(connector)
        }
    }
}

/// Where to look for an app's Google Play rating. Google shows each country only its own people's average, and
/// only once enough of them rated, so a small app has a rating in a few countries and none in the rest. Its pages are
/// large, so a few likely ones are looked at: the phone's country, where the app has App Store ratings (people tend
/// to be in the same places on both), then Google Play's large markets.
public enum GooglePlayRegions {
    static let large = ["us", "in", "br", "id", "ru", "mx", "tr", "jp", "kr", "de", "gb", "fr", "cn"]
    public static let most = 12

    public static func candidates(home: String?, appStore: [String]) -> [String] {
        var seen = Set<String>()
        let all = [home?.lowercased()].compactMap { $0 } + appStore.prefix(6) + large
        return Array(all.filter { $0.count == 2 && seen.insert($0).inserted }.prefix(most))
    }
}

public enum StorePageParsing {
    /// The product page embeds its ratings as `"productId":"<id>","ratingAverage":4.4,"totalNumberOfRatings":8,…,
    /// "ratingCounts":[6,1,0,0,1]`, five stars first. Other apps on the page carry other ids.
    public static func appStoreStars(_ html: String, appId: String) -> [Int]? {
        guard let start = html.range(of: "\"productId\":\"\(appId)\",\"ratingAverage\"")?.upperBound else { return nil }
        let rest = html[start...].prefix(400)
        guard let match = rest.firstMatch(of: #/"ratingCounts":\[(\d+),(\d+),(\d+),(\d+),(\d+)\]/#) else { return nil }
        let fiveFirst = [match.1, match.2, match.3, match.4, match.5].compactMap { Int($0) }
        return fiveFirst.count == 5 ? fiveFirst.reversed() : nil
    }

    /// What the page's own data (its `ds:5` block) says: the rating as `[["4.6",4.6],[null,["3",3],…],["214",214]…`,
    /// one star first and only once enough people rated, and the installs as `["1,000+",1000,1236,"1K+"]`. The last
    /// update is read from the page text, "Updated on … Oct 7, 2026".
    public static func googlePlay(_ html: String) -> StoreListing {
        let data = dataBlock(html, key: "ds:5")
        var listing = StoreListing()
        let rating = #/\[\["([\d.]+)",[\d.]+\],\[null,\["(\d+)",\d+\],\["(\d+)",\d+\],\["(\d+)",\d+\],\["(\d+)",\d+\],\["(\d+)",\d+\]\],\["(\d+)",\d+\]/#
        if let match = data.firstMatch(of: rating) {
            let stars = [match.2, match.3, match.4, match.5, match.6].compactMap { Int($0) }
            listing.rating = Double(match.1)
            listing.ratingCount = Int(match.7)
            listing.stars = stars.count == 5 ? stars : nil
        }
        if let match = data.firstMatch(of: #/\["[\d,.]+\+",\d+,\d+,"([^"]{1,12})"\]/#) {
            listing.installs = String(match.1)
        }
        if let anchor = html.range(of: ">Updated on</div>"),
           let match = html[anchor.lowerBound...].prefix(120).firstMatch(of: #/>Updated on</div><div[^>]*>([A-Z][a-z]{2}) (\d{1,2}), (\d{4})</div>/#) {
            listing.updated = playDate(month: String(match.1), day: Int(match.2), year: Int(match.3))
        }
        return listing
    }

    /// The app icon URL on a Google Play page. Prefers the full-bleed `alt="Icon image"` image (2x from `srcset` when
    /// present, else `src`) over `og:image`, which carries rounded corners baked in.
    public static func googlePlayIcon(_ html: String) -> URL? {
        for match in html.matches(of: #/<img\b[^>]*>/#) {
            let tag = String(match.0)
            guard tag.contains("alt=\"Icon image\"") || tag.contains("alt='Icon image'"),
                  tag.contains("itemprop=\"image\"") || tag.contains("itemprop='image'") else { continue }
            if let srcset = attribute("srcset", in: tag),
               let first = srcset.split(separator: ",").first?.split(whereSeparator: \.isWhitespace).first,
               let url = httpsURL(String(first)) {
                return url
            }
            if let src = attribute("src", in: tag), let url = httpsURL(src) {
                return url
            }
        }
        for match in html.matches(of: #/<meta\b[^>]*>/#) {
            let tag = String(match.0)
            guard attribute("property", in: tag) == "og:image",
                  let content = attribute("content", in: tag),
                  let url = httpsURL(content) else { continue }
            return url
        }
        return nil
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        for quote in ["\"", "'"] {
            var search = tag.startIndex..<tag.endIndex
            let prefix = "\(name)=\(quote)"
            while let range = tag.range(of: prefix, range: search) {
                let boundary = range.lowerBound == tag.startIndex || tag[tag.index(before: range.lowerBound)].isWhitespace
                if boundary, let end = tag[range.upperBound...].firstIndex(of: Character(quote)) {
                    return tag[range.upperBound..<end].replacingOccurrences(of: "&amp;", with: "&")
                }
                search = range.upperBound..<tag.endIndex
            }
        }
        return nil
    }

    private static func httpsURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", url.host != nil else { return nil }
        return url
    }

    private static let monthNumbers: [String: Int] = [
        "Jan": 1, "Feb": 2, "Mar": 3, "Apr": 4, "May": 5, "Jun": 6,
        "Jul": 7, "Aug": 8, "Sep": 9, "Oct": 10, "Nov": 11, "Dec": 12
    ]

    private static let pacificCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles") ?? .gmt
        return calendar
    }()

    /// "Oct 7, 2026" as Google writes it on an English page; its days are Pacific time.
    static func playDate(month: String, day: Int?, year: Int?) -> Date? {
        guard let monthNumber = monthNumbers[month], let day, let year else { return nil }
        return pacificCalendar.date(from: DateComponents(year: year, month: monthNumber, day: day))
    }

    /// The page's data callback for `key` up to the next one; the whole page when it is not found.
    static func dataBlock(_ html: String, key: String) -> Substring {
        guard let start = html.range(of: "key: '\(key)'")?.lowerBound else { return html[...] }
        let end = html[start...].dropFirst().range(of: "AF_initDataCallback")?.lowerBound ?? html.endIndex
        return html[start..<end]
    }
}
