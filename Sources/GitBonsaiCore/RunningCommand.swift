/// A git command under way in a tab, as the status bar shows it.
package struct RunningCommand: Equatable {
    package let line: String
    package let start: ContinuousClock.Instant
}
