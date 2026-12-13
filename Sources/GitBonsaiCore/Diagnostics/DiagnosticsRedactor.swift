import Foundation

/// Replaces repository paths and ref names in exported text with numbered placeholders, and the home folder with `~`.
package struct DiagnosticsRedactor: Sendable {
    private let paths: [(String, String)]
    private let names: [(NSRegularExpression, String)]
    private let home: String?

    package init(repositoryPaths: [String], refNames: [String], home: String? = NSHomeDirectory()) {
        // Longer values first, so a nested worktree or `origin/main` is replaced before the folder or branch it contains.
        let uniquePaths = Array(Set(repositoryPaths.filter { !$0.isEmpty })).sorted { ($0.count, $0) > ($1.count, $1) }
        paths = uniquePaths.enumerated().map { ($1, "<repository-\($0 + 1)>") }
        let uniqueNames = Array(Set(refNames.filter { !$0.isEmpty })).sorted { ($0.count, $0) > ($1.count, $1) }
        names = uniqueNames.enumerated().compactMap { index, name in
            // A name counts only where it is not part of a longer word or path segment, so `main` leaves `MainWindow` alone.
            let pattern = "(?<![\\w./-])\(NSRegularExpression.escapedPattern(for: name))(?![\\w/-]|\\.\\w)"
            return (try? NSRegularExpression(pattern: pattern)).map { ($0, "<ref-\(index + 1)>") }
        }
        self.home = home.flatMap { $0.count > 1 ? $0 : nil }
    }

    package func redact(_ text: String) -> String {
        var result = text
        for (path, placeholder) in paths { result = result.replacingOccurrences(of: path, with: placeholder) }
        for (expression, placeholder) in names {
            result = expression.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: NSRegularExpression.escapedTemplate(for: placeholder))
        }
        if let home { result = result.replacingOccurrences(of: home, with: "~") }
        return result
    }
}
