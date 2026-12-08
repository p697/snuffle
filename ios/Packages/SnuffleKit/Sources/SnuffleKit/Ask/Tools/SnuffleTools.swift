import Foundation

/// Snuffle's own tools, in every request whatever is connected: the project's counting, the web search snuffle.ai runs, a step to think,
/// the phone's scheduled tasks, and the app itself (`AppTools`). Memory changes come with the answer instead (`AskAnswer.remember`).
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

    /// Claude Sonnet takes a step between reading and answering ("write answer"). Without a tool for it, it took that
    /// step with whatever else it had: a "placeholder" note, an empty task list, a reminder nobody asked for. terra
    /// never calls it.
    public static let think = ToolSpec(
        name: "think",
        summary: "A scratchpad for thinking while you work: a plan, what you noticed, what to check next. Reads no data; nothing is kept or shown.",
        parameters: [ToolParameter("thought", ToolParameter.string("The thought."), optional: false)],
        access: .reads,
        shapes: [],
        doc: ToolDoc(arguments: "`thought`", result: "Nothing; the app shows no step for it."),
        runner: .think
    )

    /// How the project counts, read and changed (`CountingTools`).
    static let counting = [ToolSpec(CountingTool()), ToolSpec(change: CountingUpdateTool())]

    static let all: [ToolSpec] = counting + [webSearch, ToolSpec(BenchmarksTool()), think] + TaskTools.tools + AppTools.tools
}
