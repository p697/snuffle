import Foundation
import NaturalLanguage
import Synchronization

/// Which language a piece of review text is written in, for translating it to the reader's language.
public enum ReviewLanguage {
    /// Below this, a guess is not trusted: "ok" or "Super!" could be many languages.
    static let confidence = 0.5

    private final class RecognizerBox: @unchecked Sendable {
        let recognizer = NLLanguageRecognizer()
    }

    private static let shared = Mutex(RecognizerBox())

    /// The language `review` is written in: recognized from its words; when they are too few to tell, the language
    /// Google Play says its writer uses. Nil when neither says.
    public static func of(_ review: Review, sampleLimit: Int? = nil) -> Locale.Language? {
        let text: String
        if let sampleLimit {
            let title = String((review.title ?? "").prefix(sampleLimit))
            text = title + "\n" + review.body.prefix(max(0, sampleLimit - title.count))
        } else {
            text = [review.title, review.body].compactMap { $0 }.joined(separator: "\n")
        }
        return recognized(text) ?? review.language.map { Locale.Language(identifier: $0) }
    }

    /// The language of `text`, when the recognizer is fairly sure.
    public static func recognized(_ text: String) -> Locale.Language? {
        shared.withLock { box in
            box.recognizer.reset()
            box.recognizer.processString(text)
            guard let (language, probability) = box.recognizer.languageHypotheses(withMaximum: 1).first,
                  probability >= confidence, language != .undetermined else { return nil }
            return Locale.Language(identifier: language.rawValue)
        }
    }

    /// Whether a reader of `reader` reads `text` as it is. Regional and script variants count as the same language:
    /// simplified and traditional Chinese, or Brazilian and European Portuguese, are read without a translation.
    public static func reads(_ text: Locale.Language, as reader: Locale.Language) -> Bool {
        guard let code = text.languageCode else { return true }
        return code == reader.languageCode
    }
}
