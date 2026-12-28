import Foundation

/// One local operation that can be taken back while nothing has moved since: refs and HEAD it moved, an interactive rebase of the app, a stash just made, or a removed remote.
public enum UndoStep: Sendable, Equatable {
    case refs(UndoPoint)
    case rebase(RebaseUndo)
    case stash(NewStash)
    case remote(RemovedRemote)

    /// The commands that undo it, for the status line.
    public var commandLine: String {
        switch self {
        case .refs(let point): point.commandLine
        case .rebase: "git reset --keep ORIG_HEAD"
        case .stash: "git stash pop --index stash@{0}"
        case .remote(let removed): "git remote add \(removed.name) && git fetch \(removed.name)"
        }
    }
}

extension Worktree {
    /// True while everything the step changed is still as it left it, so that taking it back loses nothing.
    public func canUndo(_ step: UndoStep) async -> Bool {
        switch step {
        case .refs(let point): (try? await canUndoRefs(point)) == true
        case .rebase(let undo): await canUndoRebase(undo)
        case .stash(let created): (try? await stashUndoRefusal(created)) == .some(nil)
        case .remote(let removed): (try? await repository.canRestoreRemote(removed)) == true
        }
    }

    /// Takes the step back; throws without changing anything when `canUndo` no longer holds. A stash that cannot be taken back throws `StashUndoError`.
    public func undo(_ step: UndoStep) async throws {
        switch step {
        case .refs(let point): try await undoRefs(point)
        case .rebase(let undo): try await undoRebase(undo)
        case .stash(let created): try await undoStash(created)
        case .remote(let removed): try await repository.restoreRemote(removed)
        }
    }
}

/// The refs a local operation moved, recorded before and after it, so that the operation can be undone without asking first: the commits stay reachable, only the refs go back.
public struct UndoPoint: Sendable, Equatable {
    public struct State: Sendable, Equatable {
        /// HEAD's branch as a full ref name, nil when detached.
        public var branch: Ref?
        public var head: ObjectName?
        /// The watched refs that exist.
        public var refs: [Ref: ObjectName]
    }

    public let watched: [Ref]
    public let before: State
    public var after: State?
    /// How HEAD's branch goes back when the operation moved it: `soft` and `mixed` undo a reset of that kind exactly; everything else goes back with `keep`, which leaves local changes in place and refuses where they would be overwritten.
    public let headRestore: ResetMode

    /// The commands that undo it, for the status line.
    public var commandLine: String {
        guard let after else { return "" }
        var commands: [String] = []
        if before.branch != after.branch {
            commands.append(before.branch.map { "git switch \($0.shortName)" } ?? "git switch --detach")
        } else if before.head != after.head {
            commands.append("git reset --\(headRestore.rawValue)")
        }
        if watched.contains(where: { !isHeadBranch($0) && before.refs[$0] != after.refs[$0] }) { commands.append("git update-ref --stdin") }
        return commands.joined(separator: " && ")
    }

    /// The branch HEAD stayed on goes back with the reset; after a switch, the branch left behind is an ordinary ref again.
    fileprivate func isHeadBranch(_ ref: Ref) -> Bool { before.branch == after?.branch && ref == before.branch }

}

extension Worktree {
    /// Records HEAD and `refs` (full names) before a local operation; `finishUndoPoint` records them after it.
    /// Throws when they cannot be read: a ref that merely was not read would look as if it had not existed, and undoing would delete it.
    /// `reset` is the mode of a reset the operation runs; a hard reset goes back with `keep`, so that undoing it never discards local changes.
    public func undoPoint(watching refs: [Ref], reset: ResetMode? = nil) async throws -> UndoPoint {
        let headRestore: ResetMode = switch reset {
        case .soft: .soft
        case .mixed: .mixed
        default: .keep
        }
        return UndoPoint(watched: refs, before: try await undoState(refs), after: nil, headRestore: headRestore)
    }

    /// The point with the state the operation left, or nil when it changed nothing.
    public func finishUndoPoint(_ point: UndoPoint) async throws -> UndoPoint? {
        var point = point
        let after = try await undoState(point.watched)
        guard after != point.before else { return nil }
        point.after = after
        return point
    }

    /// True while HEAD and every watched ref are still where the operation left them and no other operation is in progress.
    private func canUndoRefs(_ point: UndoPoint) async throws -> Bool {
        guard let after = point.after, await operationInProgress() == nil else { return false }
        return try await undoState(point.watched) == after
    }

    /// Puts HEAD and the watched refs back where they were before the operation. Local changes stay; git refuses where they would be overwritten.
    /// The refs go back first, in one transaction that checks their current values: if any moved meanwhile nothing changes, and HEAD is only moved once they are back.
    /// Only the branch HEAD leaves goes back after the switch, since git cannot switch away from a branch that is gone; if that last step fails, HEAD is back and the branch merely stays.
    private func undoRefs(_ point: UndoPoint) async throws {
        guard let after = point.after, try await canUndoRefs(point) else { throw GitError(arguments: ["update-ref"], exitCode: 1, stderr: "The refs have moved since; there is nothing to undo.") }
        let before = point.before
        let changed = point.watched.filter { !point.isHeadBranch($0) && before.refs[$0] != after.refs[$0] }
        let left = before.branch != after.branch ? after.branch : nil
        try await moveBack(changed.filter { $0 != left }, before: before, after: after)
        if before.branch != after.branch {
            if let branch = before.branch {
                _ = try await runner.runWrite(["switch", "--no-guess", branch.shortName])
            } else if let head = before.head {
                _ = try await runner.runWrite(["switch", "--detach", head.rawValue])
            }
        } else if before.head != after.head, let head = before.head {
            _ = try await runner.runWrite(["reset", "--\(point.headRestore.rawValue)", head.rawValue])
        }
        try await moveBack(changed.filter { $0 == left }, before: before, after: after)
    }

    /// One `update-ref` transaction that puts `refs` back, each only if it is still where the operation left it.
    private func moveBack(_ refs: [Ref], before: UndoPoint.State, after: UndoPoint.State) async throws {
        let moves = refs.map { ref -> String in
            switch (before.refs[ref], after.refs[ref]) {
            case (let old?, let new?): "update \(ref) \(old) \(new)\n"
            case (let old?, nil): "create \(ref) \(old)\n"
            case (nil, let new?): "delete \(ref) \(new)\n"
            case (nil, nil): ""
            }
        }
        guard !moves.isEmpty else { return }
        _ = try await runner.runWrite(["update-ref", "--stdin"], stdin: Data(("start\n" + moves.joined() + "commit\n").utf8))
    }

    /// HEAD and those of `refs` that exist, each with the object it points at, unpeeled: an annotated tag comes back as the tag object itself.
    private func undoState(_ refs: [Ref]) async throws -> UndoPoint.State {
        // Exit code 1 means HEAD is detached.
        let branch = try await runner.run(["symbolic-ref", "-q", "HEAD"], accepting: [0, 1]).stdoutString.trimmingCharacters(in: .whitespacesAndNewlines)
        return UndoPoint.State(branch: Ref(branch), head: try await existingCommit(.head), refs: try await objects(of: refs))
    }

    private func objects(of refs: [Ref]) async throws -> [Ref: ObjectName] {
        // Without a pattern git lists every ref.
        guard !refs.isEmpty else { return [:] }
        let result = try await runner.run(["for-each-ref", FieldRecords.formatArgument(["%(refname)", "%(objectname)"], terminator: "%00")] + refs.map(\.rawValue))
        return Dictionary(uniqueKeysWithValues: FieldRecords.parse(result.stdout, fieldCount: 2).map { (Ref(parsed: $0[0]), ObjectName($0[1])) })
    }
}
