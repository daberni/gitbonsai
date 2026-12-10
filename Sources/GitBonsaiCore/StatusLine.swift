import Foundation
import GitEngine

/// A snapshot of the history summary and the last action. Refreshes can update the summary independently.
package struct StatusLine {
    package enum Summary {
        case loading
        case reading(commits: Int, elapsed: Duration)
        case loaded(commits: Int, lanes: Int, stashes: Int, elapsed: Duration?, refresh: Duration?)
        case refsFailed(Error)
        case logFailed(Error)
    }

    package enum Note {
        case command(String)
        case publishedRewrite(PublishedRewrite)
        case rebaseStep(RebaseSingleStep, ObjectName)
        case completed(String, elapsed: Duration)
        case failed(String, elapsed: Duration, error: Error)
        case cancelled(String)
        case switching
        case showingWorktree(String)
        case replacedWorktree(removed: String, shown: String)
        case autostashConflicts
        case changesStashed(command: String)
    }

    /// A Git command and the details shown alongside it in the status line and Undo.
    package struct Command: Equatable {
        let line: String
        var published: PublishedRewrite? = nil
        var stashed = false

        package var notes: [Note] {
            StatusLine.notes(command: stashed ? .changesStashed(command: line) : .command(line), published: published)
        }
    }

    package var summary: Summary = .loading
    package var notes: [Note] = []

    package init() {}

    static func notes(command: Note, published: PublishedRewrite?) -> [Note] {
        [command] + (published.map { [.publishedRewrite($0)] } ?? [])
    }
}
