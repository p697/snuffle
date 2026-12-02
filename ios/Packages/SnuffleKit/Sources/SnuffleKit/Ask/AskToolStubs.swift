import Foundation

// Placeholders so the app builds while the tools are written; replaced by their implementations.

extension AskToolCall {
    /// The step as the person reads it while it runs: "7 日新增，对比上 7 天".
    public func title(in projects: [Project]) -> String { name }
    /// The source the step reads, for its line under the title.
    public func source(in projects: [Project]) -> Platform? { nil }
}

extension LiveProvider {
    public func ask(_ call: AskToolCall, projects: [Project], cache: RefreshCache) async -> AskToolResult {
        AskToolResult(callId: call.id, output: #"{"error":"not_available"}"#, title: call.name)
    }
}

extension DemoProvider {
    public func ask(_ call: AskToolCall, projects: [Project], cache: RefreshCache) async -> AskToolResult {
        AskToolResult(callId: call.id, output: #"{"error":"not_available"}"#, title: call.name)
    }
}
