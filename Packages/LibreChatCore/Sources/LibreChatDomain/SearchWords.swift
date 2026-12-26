import Foundation

/// The words somebody typed into search, and where they stand in a text. The
/// server only names the chats and messages it found, not the place.
public struct SearchWords: Hashable, Sendable {
    public let words: [String]

    private static let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
    private static let quotes = CharacterSet(charactersIn: "\"“”„«»")

    public init(_ query: String = "") {
        var words: [String] = []
        for part in query.split(whereSeparator: \.isWhitespace).prefix(10) {
            let word = part.trimmingCharacters(in: Self.quotes)
            if !word.isEmpty, !words.contains(word) { words.append(word) }
        }
        self.words = words
    }

    public var isEmpty: Bool { words.isEmpty }

    /// Every word is there, in any order and also inside longer words.
    public func matches(_ text: String) -> Bool {
        !isEmpty && words.allSatisfy { text.range(of: $0, options: Self.options) != nil }
    }

    /// How many of the words are there.
    public func count(in text: String) -> Int {
        words.count { text.range(of: $0, options: Self.options) != nil }
    }

    /// Where the words stand, in reading order and without overlaps.
    public func ranges(in text: String) -> [Range<String.Index>] {
        var merged: [Range<String.Index>] = []
        for (range, _) in places(in: text) {
            if let last = merged.last, range.lowerBound < last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    /// A short piece of a long text, around the place with the most of the
    /// words. It starts with the text when no word is there: the server also
    /// finds words with a typing mistake.
    public func excerpt(of text: String, length: Int = 160) -> String {
        let places = places(in: text)
        var best = text.startIndex
        var bestCount = 0
        for (index, place) in places.enumerated() {
            var nearby = Set<Int>()
            let end = text.index(place.range.lowerBound, offsetBy: length, limitedBy: text.endIndex) ?? text.endIndex
            for other in places[index...] {
                guard other.range.upperBound <= end else { break }
                nearby.insert(other.word)
            }
            if nearby.count > bestCount {
                (best, bestCount) = (place.range.lowerBound, nearby.count)
                if bestCount == words.count { break }
            }
        }

        var start = text.index(best, offsetBy: -40, limitedBy: text.startIndex) ?? text.startIndex
        if start > text.startIndex {
            // Not in the middle of a word, unless there are no spaces.
            start = text[start..<best].firstIndex(where: \.isWhitespace) ?? start
        }
        // Marks of formatting are taken out below, so take a little more.
        let end = text.index(start, offsetBy: length * 2, limitedBy: text.endIndex) ?? text.endIndex
        let piece = Self.withoutFormatting(String(text[start..<end]))
        let cut = piece.count > length || end < text.endIndex
        return (start > text.startIndex ? "…" : "") + piece.prefix(length) + (cut ? "…" : "")
    }

    /// A word counts where a word of the text begins with it. Only if there is
    /// no such place, as in languages without spaces, it counts anywhere.
    private func places(in text: String) -> [(range: Range<String.Index>, word: Int)] {
        var result: [(range: Range<String.Index>, word: Int)] = []
        for (number, word) in words.enumerated() {
            var starts: [Range<String.Index>] = []
            var inside: [Range<String.Index>] = []
            var rest = text.startIndex
            while rest < text.endIndex, starts.count < 200,
                  let range = text.range(of: word, options: Self.options, range: rest..<text.endIndex) {
                let isStart = range.lowerBound == text.startIndex || {
                    let before = text[text.index(before: range.lowerBound)]
                    return !before.isLetter && !before.isNumber
                }()
                if isStart { starts.append(range) } else if inside.count < 200 { inside.append(range) }
                rest = range.upperBound > rest ? range.upperBound : text.index(after: rest)
            }
            result += (starts.isEmpty ? inside : starts).map { ($0, number) }
        }
        return result.sorted { ($0.range.lowerBound, $0.range.upperBound) < ($1.range.lowerBound, $1.range.upperBound) }
    }

    private static func withoutFormatting(_ text: String) -> String {
        let replacements = [
            (#"!?\[([^\]\n]*)\]\([^)\n]*\)"#, "$1"),
            (#"(?m)^\s*(#{1,6}|>|[-*+])\s+"#, " "),
            (#"\*{1,3}|_{2,3}|`+|~{2,}"#, ""),
            (#"(?m)^[\s|:-]+$"#, " "),
            (#"\|"#, " "),
            (#"\s+"#, " ")
        ]
        return replacements.reduce(text) { text, replacement in
            text.replacingOccurrences(of: replacement.0, with: replacement.1, options: .regularExpression)
        }.trimmingCharacters(in: .whitespaces)
    }
}
