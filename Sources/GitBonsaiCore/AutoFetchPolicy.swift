import Foundation
import GitEngine

/// Decides when a repository fetches on its own: whenever it comes into view, and periodically while it stays in view. The two are independent: the periodic interval does not hold back the fetch on activation.
///
/// The rules, in the order they apply:
/// - A fetch counts from the later of the last fetch (`FETCH_HEAD`, so manual fetches count too) and the last automatic attempt, so failures do not retry on every tab switch.
/// - Coming into view fetches unless that was within `activationDebounce`, so switching quickly between apps or tabs does not fetch again and again.
/// - The periodic fetch doubles its interval on battery and pauses in Low Power Mode, which the user turned on to save energy; coming into view still fetches then.
/// - Failures double the periodic interval, up to eight times. A failure that looks like no network pauses the periodic fetch until the next time the tab comes into view.
package struct AutoFetchPolicy: Sendable {
    package enum Trigger: String, Sendable {
        /// The app became active or the tab became the visible one.
        case activation
        /// The periodic timer fired while the tab was visible in the active app.
        case interval
    }

    package enum Power: Sendable {
        case adapter, battery, lowPower
    }

    package enum Skip: String, Equatable, Sendable {
        case disabled, recent, lowPower, offline, backingOff, noRemote, operationInProgress, fetchRunning
    }

    /// What has to be read from the repository before a fetch may start.
    package struct Situation: Sendable {
        var hasRemote: Bool
        var operationInProgress: Bool
        var fetchRunning: Bool

        package init(hasRemote: Bool, operationInProgress: Bool, fetchRunning: Bool) {
            self.hasRemote = hasRemote
            self.operationInProgress = operationInProgress
            self.fetchRunning = fetchRunning
        }
    }

    /// Short enough that coming back to the app always looks at the remote, long enough to absorb quick app and tab switching.
    private static let activationDebounce: TimeInterval = 12
    private static let defaultIntervalMinutes = 10
    /// Minutes the periodic fetch can be set to; 0 is off.
    package static let intervalChoices = [0, 5, 10, 30]
    private static let maxBackoffFactor = 8.0

    /// Someone who never chose an interval gets the default; an explicit choice, "off" included, stays.
    package static func intervalMinutes(stored: Int?) -> Int {
        stored ?? defaultIntervalMinutes
    }

    package var fetchOnActivation: Bool
    /// Seconds between periodic fetches; nil turns them off.
    package var interval: TimeInterval?
    private(set) var lastAttempt: Date?
    private(set) var failures = 0
    private(set) var isOffline = false

    package init(fetchOnActivation: Bool, interval: TimeInterval?) {
        self.fetchOnActivation = fetchOnActivation
        self.interval = interval
    }

    /// Whether a trigger at `now` may fetch, judged without asking git; nil means it is due.
    package func skip(_ trigger: Trigger, now: Date, lastFetch: Date?, power: Power) -> Skip? {
        let latest = [lastFetch, lastAttempt].compactMap(\.self).max()
        func isRecent(within span: TimeInterval) -> Bool { latest.map { now.timeIntervalSince($0) < span } ?? false }
        switch trigger {
        case .activation:
            guard fetchOnActivation else { return .disabled }
            return isRecent(within: Self.activationDebounce) ? .recent : nil
        case .interval:
            guard let interval, interval > 0 else { return .disabled }
            if power == .lowPower { return .lowPower }
            if isOffline { return .offline }
            let span = power == .battery ? interval * 2 : interval
            if failures > 0, let lastAttempt, now.timeIntervalSince(lastAttempt) < span * backoffFactor { return .backingOff }
            return isRecent(within: span) ? .recent : nil
        }
    }

    /// The checks that need the repository; nil means the fetch may start.
    package static func skip(_ situation: Situation) -> Skip? {
        if situation.fetchRunning { return .fetchRunning }
        if !situation.hasRemote { return .noRemote }
        if situation.operationInProgress { return .operationInProgress }
        return nil
    }

    package mutating func started(at date: Date) {
        lastAttempt = date
    }

    /// Records the outcome: nil for success, otherwise git's error output.
    package mutating func finished(failure: String?) {
        guard let failure else {
            failures = 0
            isOffline = false
            return
        }
        failures += 1
        isOffline = GitError.Kind.isUnreachable(failure)
    }

    private var backoffFactor: Double {
        min(pow(2, Double(failures)), Self.maxBackoffFactor)
    }
}
