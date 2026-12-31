import Foundation
import GitEngine

/// The decisions on one conflicted text file, shared by every view of the file: a change in one shows in the others at once.
@MainActor
package final class ConflictSession {
    package let conflict: Conflict
    package let sides: ConflictSides
    package private(set) var resolution: MergeResolution
    /// What the working tree file held when its conflict was read: the result replaces only that without a question. nil while it is not known.
    package var file: Data?
    /// The word merges git found for open conflicts, by change; a conflict without one cannot be merged word by word.
    package private(set) var wordMerges: [Int: [String]] = [:]
    /// The conflicts git has not yet answered for, because no lookup ran or its call failed; the next lookup asks again.
    private var unknownWordMerges: Set<Int>
    private var isFindingWordMerges = false
    /// The change the navigation stands on, the same in both views.
    package var current = 0 { didSet { notify() } }
    private var observers: [UUID: () -> Void] = [:]

    package init(conflict: Conflict, document: MergeDocument, sides: ConflictSides, states: [MergeResolution.State], file: Data?) {
        self.conflict = conflict
        self.file = file
        self.sides = sides
        let resolution = MergeResolution(document: document, states: states)
        self.resolution = resolution
        unknownWordMerges = Set(resolution.changes.indices.filter { resolution.changes[$0].kind == .conflict })
        current = resolution.states.indices.first { !resolution.isResolved($0) } ?? 0
    }

    package var path: String { conflict.path }

    package func update(_ change: (inout MergeResolution) -> Void) {
        change(&resolution)
        notify()
    }

    /// Forgets every decision and typed line; the file is as undecided as when it was opened first.
    package func startOver() { update { $0 = MergeResolution(document: $0.document) } }

    package func take(_ side: ConflictSide, at index: Int) { update { $0.take(side, at: index) } }

    /// Takes the word merge of a conflict; false when git found none.
    @discardableResult
    package func mergeWords(at index: Int) -> Bool {
        guard let lines = wordMerges[index] else { return false }
        update { $0.setMerged(lines, at: index) }
        return true
    }

    /// The open conflicts git found a word merge for; nil while git has not answered for every conflict.
    package var openWordMerges: [Int: [String]]? {
        guard unknownWordMerges.isEmpty else { return nil }
        return wordMerges.filter { !resolution.isResolved($0.key) }
    }

    /// Takes every word merge of an open conflict; false when there was none.
    @discardableResult
    package func mergeAllWords() -> Bool {
        let open = wordMerges.filter { !resolution.isResolved($0.key) }
        guard !open.isEmpty else { return false }
        update { resolution in open.forEach { resolution.setMerged($0.value, at: $0.key) } }
        return true
    }

    /// Opens a conflict again, as it was before any decision.
    package func reopen(_ index: Int) {
        var states = resolution.states
        guard states.indices.contains(index) else { return }
        states[index] = MergeResolution.State(taken: [], decided: [])
        update { $0 = MergeResolution(document: $0.document, states: states, sameEdits: $0.sameEdits) }
    }

    /// Asks git for the word merge of every conflict it has not answered for yet; a failed call leaves its conflict unknown for the next lookup.
    func findWordMerges(in worktree: Worktree) async {
        guard !unknownWordMerges.isEmpty, !isFindingWordMerges else { return }
        isFindingWordMerges = true
        defer { isFindingWordMerges = false }
        for index in unknownWordMerges.sorted() {
            do {
                let lines = try await worktree.mergeWords(of: resolution.changes[index])
                unknownWordMerges.remove(index)
                if let lines { wordMerges[index] = lines }
            } catch {
                continue
            }
        }
        notify()
    }

    /// The next conflict after (or before, for a negative step) `index`, open or decided.
    package func conflict(from index: Int, by step: Int) -> Int? {
        let conflicts = resolution.changes.indices.filter { resolution.changes[$0].kind == .conflict }
        return step > 0 ? conflicts.first { $0 > index } : conflicts.last { $0 < index }
    }

    package func observe(_ block: @escaping () -> Void) -> UUID {
        let id = UUID()
        observers[id] = block
        return id
    }

    package func stopObserving(_ id: UUID) {
        observers[id] = nil
    }

    private func notify() {
        observers.values.forEach { $0() }
    }
}
