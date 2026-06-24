import Foundation
import NaturalLanguage

enum TTSSentenceSplitter {
    struct Segment: Sendable {
        let text: String
        let offset: Int
    }

    static func segments(in text: String, baseOffset: Int) -> [Segment] {
        guard !text.isEmpty else { return [] }

        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var segments: [Segment] = []

        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { tokenRange, _ in
            let sentence = String(text[tokenRange])
            let nsRange = NSRange(tokenRange, in: text)
            segments.append(Segment(text: sentence, offset: baseOffset + nsRange.location))
            return true
        }

        if segments.isEmpty {
            segments.append(Segment(text: text, offset: baseOffset))
        }
        return segments
    }
}
