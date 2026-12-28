import Foundation
import GitEngine

/// The fetch, pull or push running in a tab, whichever part of the app started it, so it can be shown and cancelled.
@MainActor
package final class RemoteActivity {
    package enum Kind: Sendable, Hashable {
        case fetch, pull, push
    }

    private struct Entry {
        let id: Int
        let kind: Kind
        let running: RunningCommand
        let cancel: () -> Void
    }

    /// Different remote operations can overlap in one tab.
    private var entries: [Entry] = []
    private var nextID = 0
    package var onChange: (() -> Void)?
    /// How far the running fetch has come, between 0 and 1; nil while git reports no share yet (connecting, or counting and compressing on the remote) and when no fetch runs.
    package private(set) var fetchProgress: Double?
    /// The fetch progress changed; separate from `onChange`, which fires only when operations start or end.
    package var onFetchProgress: (() -> Void)?

    package var isActive: Bool { !entries.isEmpty }

    /// The git commands of the operations under way, oldest first.
    var runningCommands: [RunningCommand] { entries.map(\.running) }

    /// Whether an operation of `kind` runs, automatic ones included; a second one would race the first on git's lock files.
    package func isActive(_ kind: Kind) -> Bool {
        entries.contains { $0.kind == kind }
    }

    /// The kinds of the operations that still run; an automatic fetch shows and cancels like one the user started.
    package var runningKinds: Set<Kind> {
        Set(entries.map(\.kind))
    }

    /// Runs `body` as the tab's remote operation, named by its git command. It runs in a task of its own so that `cancel` stops it, and with it git, whoever awaits the result.
    func run<T: Sendable>(_ kind: Kind, command: String, _ body: @escaping @MainActor () async -> T) async -> T {
        let task = Task { @MainActor in await body() }
        nextID += 1
        let id = nextID
        entries.append(Entry(id: id, kind: kind, running: RunningCommand(line: command, start: .now), cancel: { task.cancel() }))
        onChange?()
        let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        entries.removeAll { $0.id == id }
        if kind == .fetch, !isActive(.fetch) { setFetchProgress(nil) }
        onChange?()
        return result
    }

    /// Cancels the running operation of that kind, whoever started it.
    package func cancel(_ kind: Kind) {
        entries.last { $0.kind == kind }?.cancel()
    }

    /// Takes a progress line of the running fetch.
    func reportFetch(_ progress: TransferProgress) {
        guard isActive(.fetch) else { return }
        setFetchProgress(Self.share(of: progress) ?? fetchProgress)
    }

    private func setFetchProgress(_ value: Double?) {
        guard value != fetchProgress else { return }
        fetchProgress = value
        onFetchProgress?()
    }

    /// Receiving objects takes most of a fetch, resolving deltas the rest; the remote's counting and compressing come before any share is known. A fetch of fewer objects than `fetch.unpackLimit` reports no share at all, but ends quickly. Each remote of `fetch --all` starts again from zero.
    package static func share(of progress: TransferProgress) -> Double? {
        let receiving = 0.8
        switch progress.phase {
        case .receiving: return receiving * progress.fraction
        case .resolving: return receiving + (1 - receiving) * progress.fraction
        case .counting, .compressing, .updatingFiles: return nil
        }
    }
}
