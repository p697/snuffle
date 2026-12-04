import Foundation

/// Snuffle's own tools, in every request whatever is connected: the web search snuffle.ai runs, and the phone's
/// scheduled tasks and memory.
public enum SnuffleTools {
    public static let webSearch = ToolSpec(
        name: "web_search",
        summary: "Searches the web: title, URL and text of up to 3 pages. Outside facts only (benchmarks, competitors, platform or store news), never the person's own numbers.",
        parameters: [ToolParameter("query", ToolParameter.string("What to look for, as a search query."), optional: false)],
        access: .reads,
        // Its pages back the answer's links rather than show under it.
        shapes: [],
        doc: ToolDoc(arguments: "`query`", result: "Web search results (Web search above): title, URL and text of up to 3 pages, for outside facts only."),
        runner: .search
    )

    static let all: [ToolSpec] = [webSearch] + TaskTools.tools + MemoryTools.tools
}
