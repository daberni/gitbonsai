import Foundation
import GitEngine

/// The decisions on one conflicted text file, shared by every view of the file: a change in one shows in the others at once.
@MainActor
package final class ConflictSession {
    package let conflict: Conflict
    package let sides: ConflictSides
    package private(set) var resolution: MergeResolution
    /// The word merges git found for open conflicts, by change; a conflict without one cannot be merged word by word.
    package private(set) var wordMerges: [Int: [String]] = [:]
    /// The change the navigation stands on, the same in both views.
    package var current = 0 { didSet { notify() } }
    private var observers: [UUID: () -> Void] = [:]

    package init(conflict: Conflict, document: MergeDocument, sides: ConflictSides, states: [MergeResolution.State]) {
        self.conflict = conflict
        self.sides = sides
        resolution = MergeResolution(document: document, states: states)
        current = resolution.states.indices.first { !resolution.isResolved($0) } ?? 0
    }

    package var path: String { conflict.path }

    package func update(_ change: (inout MergeResolution) -> Void) {
        change(&resolution)
        notify()
    }

    package func take(_ side: ConflictSide, at index: Int) { update { $0.take(side, at: index) } }

    /// Takes the word merge of a conflict; false when git found none.
    @discardableResult
    package func mergeWords(at index: Int) -> Bool {
        guard let lines = wordMerges[index] else { return false }
        update { $0.setMerged(lines, at: index) }
        return true
    }

    /// The open conflicts git found a word merge for.
    package var openWordMerges: [Int: [String]] { wordMerges.filter { !resolution.isResolved($0.key) } }

    /// Takes every word merge of an open conflict; false when there was none.
    @discardableResult
    package func mergeAllWords() -> Bool {
        let open = openWordMerges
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

    /// Asks git for the word merge of every conflict, once after loading.
    func findWordMerges(in worktree: Worktree) async {
        var found: [Int: [String]] = [:]
        for (index, change) in resolution.changes.enumerated() where change.kind == .conflict {
            if let lines = try? await worktree.mergeWords(of: change) { found[index] = lines }
        }
        wordMerges = found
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
