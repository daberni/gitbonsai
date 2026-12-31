import Foundation
import GitEngine

/// A query matched against a title: every character of each query word appears in order, ignoring case and diacritics.
/// Matches at the start of a word and runs of consecutive characters score higher, so "pf" prefers "Pull (Fast-Forward)" over "Stash apply".
struct FuzzyMatch: Sendable, Equatable {
    let score: Int
    /// The matched characters as UTF-16 ranges of the text, merged where they touch.
    let ranges: [NSRange]

    private static let wordStartBonus = 8
    private static let consecutiveBonus = 5
    private static let prefixBonus = 12
    private static let gapPenalty = 1

    /// Nil when the text does not contain the query's characters in order. An empty query matches with score 0.
    static func match(_ query: String, in text: String) -> FuzzyMatch? {
        let needle = Array(fold(query))
        guard !needle.isEmpty else { return FuzzyMatch(score: 0, ranges: []) }
        let characters = Array(text)
        let folded = characters.map { fold(String($0)).first ?? $0 }
        let starts = wordStarts(characters)
        var positions: [Int] = []
        var cursor = 0
        for (offset, wanted) in needle.enumerated() {
            let rest = needle[(offset + 1)...]
            // A word start ahead wins over an earlier mid-word hit, as long as the rest of the query still fits after it.
            let plain = (cursor..<folded.count).first { folded[$0] == wanted }
            guard let plain else { return nil }
            let atWord = (plain..<folded.count).first { folded[$0] == wanted && starts[$0] && fits(rest, in: folded, from: $0 + 1) }
            let continuesRun = positions.last.map { $0 + 1 == plain } ?? false
            let chosen = continuesRun || starts[plain] ? plain : atWord ?? plain
            positions.append(chosen)
            cursor = chosen + 1
        }
        var score = positions.count
        for (index, position) in positions.enumerated() {
            if starts[position] { score += wordStartBonus }
            if index > 0 {
                let gap = position - positions[index - 1] - 1
                score += gap == 0 ? consecutiveBonus : -min(gap, 10) * gapPenalty
            }
        }
        if positions.first == 0 { score += prefixBonus }
        return FuzzyMatch(score: score, ranges: utf16Ranges(of: positions, in: characters))
    }

    /// A keyword is one word, so its hit always starts the text; without this discount any keyword would beat a word inside a title, as "editor" in the keywords of "Einstellungen …" would beat "Im Editor öffnen".
    private static let secondaryDiscount = prefixBonus + 2

    /// Every word has to match the title or one of the `others`, such as keywords, which count less. The ranges are what to highlight in the title.
    static func match(_ words: [String], in title: String, or others: [String]) -> FuzzyMatch? {
        var total = 0
        var ranges: [NSRange] = []
        for word in words {
            let inTitle = match(word, in: title)
            let inOthers = others.compactMap { match(word, in: $0) }.map(\.score).max().map { $0 - secondaryDiscount }
            switch (inTitle, inOthers) {
            case (nil, nil): return nil
            case (let title?, let other?) where other > title.score: total += other
            case (let title?, _):
                total += title.score
                ranges += title.ranges
            case (nil, let other?): total += other
            }
        }
        return FuzzyMatch(score: total, ranges: ranges.sorted { $0.location < $1.location })
    }

    private static func fits(_ rest: ArraySlice<Character>, in text: [Character], from start: Int) -> Bool {
        var cursor = start
        for wanted in rest {
            guard let found = (cursor..<max(text.count, cursor)).first(where: { text[$0] == wanted }) else { return false }
            cursor = found + 1
        }
        return true
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    /// The first character, one after a separator, and an uppercase letter after a lowercase one.
    private static func wordStarts(_ characters: [Character]) -> [Bool] {
        characters.indices.map { index in
            guard index > 0 else { return true }
            let previous = characters[index - 1]
            if !(previous.isLetter || previous.isNumber) { return true }
            return previous.isLowercase && characters[index].isUppercase
        }
    }

    private static func utf16Ranges(of positions: [Int], in characters: [Character]) -> [NSRange] {
        var offsets: [Int] = []
        var offset = 0
        for character in characters {
            offsets.append(offset)
            offset += character.utf16.count
        }
        var ranges: [NSRange] = []
        for position in positions {
            let range = NSRange(location: offsets[position], length: characters[position].utf16.count)
            if let last = ranges.last, NSMaxRange(last) == range.location {
                ranges[ranges.count - 1].length += range.length
            } else {
                ranges.append(range)
            }
        }
        return ranges
    }
}

/// Orders commands for a query. Pure, so the ranking rules are testable on their own.
package enum CommandRanking {
    package struct Candidate: Sendable {
        let id: String
        let title: String
        let keywords: [String]
        let isEnabled: Bool

        package init(id: String, title: String, keywords: [String] = [], isEnabled: Bool = true) {
            self.id = id
            self.title = title
            self.keywords = keywords
            self.isEnabled = isEnabled
        }
    }

    package struct Result: Sendable, Equatable {
        package let id: String
        /// What to highlight in the title; empty when only keywords matched.
        package let titleRanges: [NSRange]
    }

    /// Every word of the query has to match the title or a keyword. Enabled entries come before disabled ones, then recently used ones in the order of `recent` (most recent first), then the best match; ties keep the registry's order.
    package static func rank(_ candidates: [Candidate], query: String, recent: [String]) -> [Result] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let recency = Dictionary(recent.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        var scored: [(index: Int, candidate: Candidate, score: Int, ranges: [NSRange])] = []
        for (index, candidate) in candidates.enumerated() {
            guard let match = FuzzyMatch.match(words, in: candidate.title, or: candidate.keywords) else { continue }
            scored.append((index, candidate, match.score, match.ranges))
        }
        scored.sort { a, b in
            if a.candidate.isEnabled != b.candidate.isEnabled { return a.candidate.isEnabled }
            let ra = recency[a.candidate.id] ?? Int.max
            let rb = recency[b.candidate.id] ?? Int.max
            if ra != rb { return ra < rb }
            if a.score != b.score { return a.score > b.score }
            return a.index < b.index
        }
        return scored.map { Result(id: $0.candidate.id, titleRanges: $0.ranges) }
    }
}
