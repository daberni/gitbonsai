import Foundation
import GitBonsaiCore
import GitEngine

extension StatusLine {
    var text: String { (notes.map(Self.text) + [Self.text(summary)]).joined(separator: " · ") }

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

    private static func text(_ summary: Summary) -> String {
        switch summary {
        case .loading:
            return String(localized: "history.status.loading", defaultValue: "Loading…", bundle: .module)
        case .reading(let commits, let elapsed):
            return commitSummary(commits, details: formatted(elapsed))
        case .loaded(let commits, let lanes, let stashes, let elapsed, let refresh):
            let time = elapsed.map(formatted) ?? ""
            var details = [
                String(localized: "history.status.lanes", defaultValue: "\(lanes) lanes", bundle: .module),
                String(localized: "history.status.stashes", defaultValue: "\(stashes) stashes", bundle: .module),
                String(localized: "history.status.loadedIn", defaultValue: "loaded in \(time)", bundle: .module),
            ]
            if let refresh { details.append(String(localized: "history.status.view", defaultValue: "view \(formatted(refresh))", bundle: .module)) }
            return commitSummary(commits, details: details.joined(separator: " · "))
        case .refsFailed(let error):
            return String(localized: "history.status.refsFailed", defaultValue: "Reading refs failed: \(failureText(error))", bundle: .module)
        case .logFailed(let error):
            return String(localized: "history.status.logFailed", defaultValue: "git log failed: \(failureText(error))", bundle: .module)
        }
    }

    private static func text(_ note: Note) -> String {
        switch note {
        case .command(let command): return command
        case .publishedRewrite(let rewrite): return rewrite.text.plain
        case .rebaseStep(let step, let commit):
            return rebaseStepText(step, commit: commit)
        case .completed(let command, let elapsed): return "\(command) \(formatted(elapsed))"
        case .failed(let command, let elapsed, let error):
            let diagnostic = failureText(error)
            return String(localized: "history.status.failedAfter", defaultValue: "\(command) failed after \(formatted(elapsed)): \(diagnostic)", bundle: .module)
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

    private static func commitSummary(_ count: Int, details: String) -> String {
        String(localized: "history.status.commitSummary", defaultValue: "\(count) commits · \(details)", bundle: .module)
    }

    private static func formatted(_ duration: Duration) -> String {
        let milliseconds = Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
        let measurement = milliseconds < 1000 ? Measurement(value: milliseconds.rounded(), unit: UnitDuration.milliseconds) : Measurement(value: milliseconds / 1000, unit: UnitDuration.seconds)
        let digits = milliseconds < 1000 ? 0 : 2
        return measurement.formatted(.measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(digits)).locale(AppLanguage.locale)).locale(AppLanguage.locale))
    }
}
