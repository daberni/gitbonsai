import Foundation

/// The fetch, pull or push running in a tab, whichever part of the app started it, so it can be shown and cancelled.
@MainActor
package final class RemoteActivity {
    package enum Kind: Sendable, Hashable {
        case fetch, pull, push
    }

    private struct Entry {
        let id: Int
        let kind: Kind
        let isBackground: Bool
        let cancel: () -> Void
    }

    /// Different remote operations can overlap in one tab.
    private var entries: [Entry] = []
    private var nextID = 0
    package var onChange: (() -> Void)?

    package var isActive: Bool { !entries.isEmpty }

    /// Includes background operations of this kind.
    package func isActive(_ kind: Kind) -> Bool {
        entries.contains { $0.kind == kind }
    }

    /// Whether the user already started an operation of `kind` that still runs; a second one would race the first on git's lock files.
    func isRunning(_ kind: Kind) -> Bool {
        entries.contains { $0.kind == kind && !$0.isBackground }
    }

    /// The kinds of the operations the user started that still run.
    package var runningKinds: Set<Kind> {
        Set(entries.filter { !$0.isBackground }.map(\.kind))
    }

    /// Runs `body` as the tab's remote operation. It runs in a task of its own so that `cancel` stops it, and with it git, whoever awaits the result.
    func run<T: Sendable>(_ kind: Kind, background: Bool = false, _ body: @escaping @MainActor () async -> T) async -> T {
        let task = Task { @MainActor in await body() }
        nextID += 1
        let id = nextID
        entries.append(Entry(id: id, kind: kind, isBackground: background, cancel: { task.cancel() }))
        onChange?()
        let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        entries.removeAll { $0.id == id }
        onChange?()
        return result
    }

    /// Cancels only the user's operation of that kind; a background one keeps running.
    package func cancel(_ kind: Kind) {
        entries.last { $0.kind == kind && !$0.isBackground }?.cancel()
    }
}
