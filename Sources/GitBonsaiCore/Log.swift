import GitEngine
import os

/// The app's categories in the unified log, subsystem `app.gitbonsai`; `git` and `network` log where those calls run.
/// Names of commands, outcomes and durations are public; paths, refs, messages, URLs and error text are `.private`.
package enum Log {
    package static let subsystem = "app.gitbonsai"
    /// A command the user started from the menu, command bar, toolbar, a shortcut or a list.
    package static let command = Logger(subsystem: subsystem, category: "command")
    /// A write through a use case: what started and how it ended.
    package static let useCase = Logger(subsystem: subsystem, category: "useCase")
    /// History loads and refreshes of a tab.
    package static let load = Logger(subsystem: subsystem, category: "load")
    /// Tabs, worktrees and repositories coming, going and switching.
    package static let window = Logger(subsystem: subsystem, category: "window")
    package static let settings = Logger(subsystem: subsystem, category: "settings")
    /// What a failure sheet or toast told the user.
    package static let failure = Logger(subsystem: subsystem, category: "failure")

    /// The git subcommand of a command line such as `git push origin main`, which names no ref or path and may be public.
    package static func subcommand(of commandLine: String) -> String {
        var words = commandLine.split(separator: " ")[...]
        guard words.popFirst() == "git" else { return "" }
        while let word = words.popFirst() {
            if word == "-C" || word == "-c" { _ = words.popFirst() } else if !word.hasPrefix("-") { return String(word) }
        }
        return ""
    }

    /// What kind of error it was, without its text: safe to log publicly, so an export without private values still tells failures apart.
    package static func kind(of error: Error) -> String {
        if let gitError = error as? GitError { return "git exit \(gitError.exitCode)" }
        return String(describing: type(of: error))
    }
}
