import Foundation
import os

/// Where the app writes its traces in the unified log, subsystem `app.gitbonsai`.
package struct TraceSink: Sendable {
    let subsystem: String
    package init(subsystem: String) {
        self.subsystem = subsystem
    }

    /// Writes `line` to the unified log, where `log stream --predicate 'subsystem == "app.gitbonsai"'` reads it.
    package func note(_ category: String, _ line: String) {
        logger(category).debug("\(line, privacy: .private)")
    }

    func logger(_ category: String) -> Logger {
        Logger(subsystem: subsystem, category: category)
    }
}
