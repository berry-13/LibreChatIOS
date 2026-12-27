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

    /// More of the words is better. As many of them are better where they
    /// begin a word and are not inside another one.
    public func score(in text: String) -> Int {
        let places = places(in: text)
        let found = Set(places.map(\.word)).count
        let beginnings = Set(places.lazy.filter { Self.beginsWord($0.range, in: text) }.map(\.word)).count
        return found * (words.count + 1) + beginnings
    }

    /// Where the words stand, in reading order and without overlaps. Words next
    /// to each other are one place.
    public func ranges(in text: String) -> [Range<String.Index>] {
        var merged: [Range<String.Index>] = []
        for (range, _) in places(in: text) {
            if let last = merged.last, range.lowerBound < last.upperBound || Self.areNeighbours(last, range, in: text) {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    /// How far down the text the place with the most of the words is, 0 to 1.
    /// Counted in lines, and a long one breaks unless it is code.
    public func share(in text: String, breaksLines: Bool = true) -> Double {
        func height(_ text: Substring) -> Double {
            text.split(separator: "\n", omittingEmptySubsequences: false)
                .reduce(0) { $0 + (breaksLines ? max(1, Double($1.count) / 45) : 1) }
        }
        let before = text[..<best(in: text, length: 160)]
        guard !before.isEmpty else { return 0 }
        return min(1, height(before) / height(text[...]))
    }

    /// Where the most of the words stand close together, or the start.
    private func best(in text: String, length: Int) -> String.Index {
        let places = places(in: text)
        var best = text.startIndex
        var (bestCount, bestSpan) = (0, 0)
        for (index, place) in places.enumerated() {
            var nearby = Set<Int>()
            var reach = place.range.upperBound
            let end = text.index(place.range.lowerBound, offsetBy: length, limitedBy: text.endIndex) ?? text.endIndex
            for other in places[index...] {
                guard other.range.upperBound <= end else { break }
                if nearby.insert(other.word).inserted { reach = other.range.upperBound }
            }
            guard nearby.count >= bestCount else { continue }
            let span = text.distance(from: place.range.lowerBound, to: reach)
            if nearby.count > bestCount || span < bestSpan {
                (best, bestCount, bestSpan) = (place.range.lowerBound, nearby.count, span)
            }
        }
        return best
    }

    /// A short piece of a long text, around that place. It starts with the text
    /// when no word is there: the server also finds words with a typing mistake.
    public func excerpt(of text: String, length: Int = 160) -> String {
        let best = best(in: text, length: length)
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
            while rest < text.endIndex, starts.count + inside.count < 1_000,
                  let range = text.range(of: word, options: Self.options, range: rest..<text.endIndex) {
                if Self.beginsWord(range, in: text) { starts.append(range) } else { inside.append(range) }
                rest = range.upperBound > rest ? range.upperBound : text.index(after: rest)
            }
            result += (starts.isEmpty ? inside : starts).map { ($0, number) }
        }
        return result.sorted { ($0.range.lowerBound, $0.range.upperBound) < ($1.range.lowerBound, $1.range.upperBound) }
    }

    /// Nothing between them but a space, with a comma or the like.
    private static func areNeighbours(_ first: Range<String.Index>, _ second: Range<String.Index>, in text: String) -> Bool {
        let between = text[first.upperBound..<second.lowerBound]
        return !between.contains { $0.isLetter || $0.isNumber || $0.isNewline }
            && between.filter { !$0.isWhitespace }.count < 3
    }

    private static func beginsWord(_ range: Range<String.Index>, in text: String) -> Bool {
        guard range.lowerBound > text.startIndex else { return true }
        let before = text[text.index(before: range.lowerBound)]
        return !before.isLetter && !before.isNumber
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
