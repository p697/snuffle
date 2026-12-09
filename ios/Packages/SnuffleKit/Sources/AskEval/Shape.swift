import Foundation
import SnuffleKit

/// How an answer is laid out, counted from its text: what a change to the writing instructions should move. A
/// pseudo-heading is a short line without closing punctuation that a "- " list follows ("爬虫的特征"); a label opens
/// the answer with "结论：" or "In short:".
struct Shape {
    var characters: Int
    var bullets: Int
    var headings: Int
    /// Figures the text places ([[chart1]]), and those shown after it because it placed none.
    var placed: Int
    var unplaced: Int
    var labelled: Bool
    /// It asked which of a few things they mean, with options to tap.
    var asked: Bool

    init(_ answer: AskAnswer) {
        let lines = answer.answer.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0.wholeMatch(of: AskText.figureMarker) == nil }
        let item = { (line: String) in ["- ", "• ", "* "].contains { line.hasPrefix($0) } }
        characters = AskText.plain(answer.answer).count
        bullets = lines.filter(item).count
        headings = zip(lines, lines.dropFirst()).filter { line, next in
            !item(line) && item(next) && line.count <= 24 && line.last.map { !"。！？.!?，,；;".contains($0) } ?? false
        }.count
        placed = answer.answer.matches(of: AskText.figureMarker).count
        unplaced = answer.unplaced.count
        labelled = answer.answer.trimmingCharacters(in: .whitespaces).firstMatch(of: /^(结论|总结|简单说|简单来说|In short|Conclusion|Summary)\s*[:：]/) != nil
        asked = !answer.choices.isEmpty
    }

    /// The summary's columns for a configuration's answers: bullets and pseudo-headings per answer, the share with
    /// any list, median length, figures placed in the text and shown after it per answer, answers opening with a
    /// label, and answers asking which they mean.
    static func columns(_ answers: [AskAnswer]) -> [String] {
        let shapes = answers.map(Shape.init)
        guard !shapes.isEmpty else { return Array(repeating: "–", count: headers.count) }
        func mean(_ value: (Shape) -> Int) -> String { String(format: "%.1f", Double(shapes.map(value).reduce(0, +)) / Double(shapes.count)) }
        let lengths = shapes.map(\.characters).sorted()
        return [
            mean(\.bullets) + " / " + mean(\.headings),
            "\(shapes.filter { $0.bullets > 0 }.count * 100 / shapes.count)%",
            "\(lengths[lengths.count / 2])",
            mean(\.placed) + " / " + mean(\.unplaced),
            "\(shapes.filter(\.labelled).count)",
            "\(shapes.filter(\.asked).count)"
        ]
    }

    static let headers = ["Bullets / headings", "With a list", "Median characters", "Figures in text / after", "Labelled", "Asked"]
}
