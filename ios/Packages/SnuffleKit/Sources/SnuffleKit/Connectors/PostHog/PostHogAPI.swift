import Foundation

/// One request to PostHog's REST API, without the credential: what a change sends, and what takes it back. Kept with
/// the change (`AskChange.undo`), so it is plain data.
public struct PostHogRequest: Codable, Hashable, Sendable {
    public var method: String
    /// Relative to the host: `api/projects/123/insights/45/`.
    public var path: String
    public var body: JSONValue?

    public init(_ method: String, _ path: String, body: JSONValue? = nil) {
        self.method = method
        self.path = path
        self.body = body
    }
}

/// PostHog said no: its status and what it said, in full, since a validation message is what the model needs to fix
/// its call.
public struct PostHogRefusal: Error, Equatable, Sendable {
    public var status: Int
    public var detail: String
    /// The field it is about (`attr`), when PostHog names one.
    public var field: String?

    /// What the model reads: all PostHog said, to fix the call by.
    var json: AskJSON {
        .obj(["error": "refused", "status": .int(status), "field": field.map(AskJSON.string), "detail": .string(detail)])
    }

    func outcome(query: String? = nil) -> AskOutcome {
        AskOutcome(json: json, detail: String(localized: "PostHog 没接受", bundle: .module), source: .posthog, query: query)
    }
}

extension PostHogClient {
    /// Sends `request` and reads the answer as JSON (`null` for an empty body). A refusal with a reason (400, 403,
    /// 404, 409) throws `PostHogRefusal` with all of it; signing in and rate limits throw `SourceError` as reads do.
    public func send(_ request: PostHogRequest) async throws -> JSONValue {
        var urlRequest = try await authorized(request.path)
        urlRequest.httpMethod = request.method
        if let body = request.body {
            urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
            urlRequest.httpBody = try JSONEncoder().encode(body)
        }
        return try await withRenewal(urlRequest) { try await sendJSON($0) }
    }

    private func sendJSON(_ urlRequest: URLRequest) async throws -> JSONValue {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await http.session.data(for: urlRequest)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch {
            throw SourceError.network(.posthog, error.localizedDescription)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200..<300:
            return data.isEmpty ? .null : (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
        case 401:
            throw SourceError.unauthorized(.posthog)
        case 403 where PostHogOAuth.authenticationFailed(data):
            throw SourceError.unauthorized(.posthog)
        case 429:
            throw SourceError.rateLimited(.posthog)
        case 400, 403, 404, 405, 409, 422:
            let json = try? JSONDecoder().decode(JSONValue.self, from: data)
            let detail = json?["detail"]?.string ?? json?["error"]?.string ?? String(decoding: data.prefix(600), as: UTF8.self)
            throw PostHogRefusal(status: status, detail: String(detail.prefix(600)), field: json?["attr"]?.string)
        default:
            throw SourceError.http(.posthog, status, HTTPClient.detail(from: data))
        }
    }

    public func get(_ path: String) async throws -> JSONValue {
        try await send(PostHogRequest("GET", path))
    }

    /// Runs any query node (`TrendsQuery`, `HogQLQuery`, …) and returns PostHog's answer as it came.
    public func runQuery(projectId: Int, _ query: JSONValue, name: String) async throws -> JSONValue {
        try await send(PostHogRequest("POST", "api/projects/\(projectId)/query/", body: ["query": query, "name": .string(name)]))
    }

    func authorized(_ path: String) async throws -> URLRequest {
        var request = URLRequest(url: URL(string: path, relativeTo: host)!.absoluteURL)
        request.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 60
        return request
    }
}
