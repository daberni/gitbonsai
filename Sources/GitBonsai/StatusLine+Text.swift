import Foundation
import GitBonsaiCore
import GitEngine

extension StatusLine {
    /// What the last action ran and how it ended.
    var action: String { notes.map(Self.text).joined(separator: " · ") }

    /// Why the history could not be read.
    var failure: String? {
        switch summary {
        case .refsFailed(let error): String(localized: "history.status.refsFailed", defaultValue: "Reading refs failed: \(Self.failureText(error))", bundle: .module)
        case .logFailed(let error): String(localized: "history.status.logFailed", defaultValue: "git log failed: \(Self.failureText(error))", bundle: .module)
        case .loading, .reading, .loaded: nil
        }
    }

    /// How many commits the history has, so far while it is read.
    var commits: String {
        switch summary {
        case .loading: String(localized: "history.status.loading", defaultValue: "Loading…", bundle: .module)
        case .reading(let commits, _), .loaded(let commits, _, _, _): String(localized: "common.commitCount", defaultValue: "\(commits) commits", bundle: .module)
        case .refsFailed, .logFailed: ""
        }
    }

    /// How long the first load and the last refresh took, and how many lanes the graph has.
    var loadTimes: String {
        switch summary {
        case .loading, .refsFailed, .logFailed: return ""
        case .reading(_, let elapsed): return elapsed.formattedForStatus
        case .loaded(_, let lanes, let elapsed, let refresh):
            var details: [String] = []
            if let elapsed { details.append(String(localized: "history.status.loadedIn", defaultValue: "loaded in \(elapsed.formattedForStatus)", bundle: .module)) }
            if let refresh { details.append(String(localized: "history.status.view", defaultValue: "view \(refresh.formattedForStatus)", bundle: .module)) }
            details.append(String(localized: "history.status.lanes", defaultValue: "\(lanes) lanes", bundle: .module))
            return details.joined(separator: " · ")
        }
    }

    var rawHistoryFailure: String? {
        switch summary {
        case .refsFailed(let error), .logFailed(let error):
            guard let gitError = error as? GitError else { return nil }
            return gitError.details
        case .loading, .reading, .loaded:
            return nil
        }
    }

    private static func failureText(_ error: Error) -> String {
        guard let gitError = error as? GitError else { return String(describing: error) }
        return gitError.summary.plain
    }

    private static func text(_ note: Note) -> String {
        switch note {
        case .command(let command): return command
        case .publishedRewrite(let rewrite): return rewrite.text.plain
        case .rebaseStep(let step, let commit):
            return rebaseStepText(step, commit: commit)
        case .completed(let command, let elapsed): return "\(command) \(elapsed.formattedForStatus)"
        case .failed(let command, let elapsed, let error):
            let diagnostic = failureText(error)
            return String(localized: "history.status.failedAfter", defaultValue: "\(command) failed after \(elapsed.formattedForStatus): \(diagnostic)", bundle: .module)
        case .cancelled(let command):
            return String(localized: "history.status.cancelled", defaultValue: "\(command) cancelled", bundle: .module)
        case .switching:
            return String(localized: "history.status.switching", defaultValue: "Switching…", bundle: .module)
        case .showingWorktree(let folder):
            return String(localized: "history.status.worktreeShown", defaultValue: "Showing worktree \(folder)", bundle: .module)
        case .replacedWorktree(let removed, let shown):
            return String(localized: "history.status.worktreeRemoved", defaultValue: "Worktree \(removed) was removed; showing \(shown)", bundle: .module)
        case .autostashConflicts:
            return String(localized: "pull.toast.conflictedChanges", defaultValue: "local changes brought back with conflicts, stash “autostash” stays", bundle: .module, comment: "Status line after a pull, after the git command.")
        case .changesStashed(let command):
            return String(localized: "stash.message.carriedAlong", defaultValue: "\(command) · local changes carried along in a stash", bundle: .module)
        }
    }

    private static func rebaseStepText(_ step: RebaseSingleStep, commit: ObjectName) -> String {
        let verb = switch step {
        case .drop: "drop"
        case .reword: "reword"
        case .moveUp: String(localized: "rebase.move.up", defaultValue: "move up", bundle: .module, comment: "Status line, inside “git rebase -i (move up 1a2b3c4)”: the commit was moved up one step.")
        case .moveDown: String(localized: "rebase.move.down", defaultValue: "move down", bundle: .module, comment: "Status line, inside “git rebase -i (move down 1a2b3c4)”: the commit was moved down one step.")
        }
        return "git rebase -i (\(verb) \(commit.short))"
    }
}

extension Duration {
    /// Whole milliseconds below a second, seconds with two digits from there on.
    fileprivate var formattedForStatus: String {
        let milliseconds = self / .milliseconds(1)
        let measurement = milliseconds < 1000 ? Measurement(value: milliseconds.rounded(), unit: UnitDuration.milliseconds) : Measurement(value: milliseconds / 1000, unit: UnitDuration.seconds)
        return measurement.formattedForStatus(fractionDigits: milliseconds < 1000 ? 0 : 2)
    }

    /// Whole seconds, for a clock that ticks once a second.
    var formattedAsSeconds: String {
        Measurement(value: Double(components.seconds), unit: UnitDuration.seconds).formattedForStatus(fractionDigits: 0)
    }
}

extension Measurement<UnitDuration> {
    fileprivate func formattedForStatus(fractionDigits: Int) -> String {
        formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(fractionDigits)).locale(AppLanguage.locale)).locale(AppLanguage.locale))
    }
}
