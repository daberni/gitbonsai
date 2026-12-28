import Foundation

/// Every occurrence of a search text in a document, case and diacritics ignored.
public struct TextFind: Sendable {
    public let query: String
    /// UTF-16 ranges in document order.
    public let matches: [NSRange]

    /// `isSearched` leaves out matches that start in some lines.
    public init(_ query: String, in document: TextDocument, isSearched: (_ line: Int) -> Bool = { _ in true }) {
        self.query = query
        guard !query.isEmpty else {
            matches = []
            return
        }
        let text = document.text as NSString
        var found: [NSRange] = []
        var searchRange = NSRange(location: 0, length: text.length)
        while searchRange.length > 0 {
            let match = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: searchRange)
            guard match.location != NSNotFound else { break }
            if isSearched(document.line(atOffset: match.location)) { found.append(match) }
            let next = NSMaxRange(match)
            searchRange = NSRange(location: next, length: text.length - next)
        }
        matches = found
    }
}
