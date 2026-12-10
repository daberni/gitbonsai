import Foundation

extension SearchCounter {
    /// "3 of 42" while a match is selected, otherwise the number of matches; "No matches" for none.
    var text: String {
        switch self {
        case .searching: "…"
        case .noMatches: String(localized: "history.search.noMatches", defaultValue: "No matches", bundle: .module)
        case .matches(let total): String(localized: "history.search.matches", defaultValue: "\(total) matches", bundle: .module)
        case .position(let position, let total): String(localized: "history.search.position", defaultValue: "\(position) of \(total)", bundle: .module, comment: "Search counter: the selected match of all matches")
        }
    }
}
