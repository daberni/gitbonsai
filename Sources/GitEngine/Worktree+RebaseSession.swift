import Foundation

extension Worktree {
    /// The undo record of an interactive rebase the app started and git has since finished, or nil. Reading it ends the session and keeps the record for `lastRebaseUndo`; an aborted rebase leaves nothing to undo.
    public func finishedInteractiveRebase() async -> RebaseUndo? {
        guard let session = try? await rebaseSession(), session.exists else { return nil }
        guard !FileManager.default.fileExists(atPath: session.rebaseDirectory.path) else { return nil }
        guard var undo = session.readState(), let head = try? await commit(of: "HEAD"), head != undo.before else {
            session.remove()
            return nil
        }
        undo.after = head
        for index in undo.stacked.indices {
            undo.stacked[index].after = try? await commit(of: undo.stacked[index].ref.revision)
        }
        // A record that could not be written leaves the session in place, so the next look finishes it again.
        guard (try? session.finish(with: undo)) != nil else { return nil }
        return undo
    }

    /// The last finished interactive rebase while it can still be undone, also after the app was restarted. A record that no longer applies is removed.
    public func lastRebaseUndo() async -> RebaseUndo? {
        guard let session = try? await rebaseSession(), !session.exists, let undo = session.readUndo() else { return nil }
        guard await canUndoRebase(undo) else {
            session.remove()
            return nil
        }
        return undo
    }

    /// True while HEAD, its branch and `ORIG_HEAD` are still where the rebase left them and no other operation is in progress.
    func canUndoRebase(_ undo: RebaseUndo) async -> Bool {
        guard let after = undo.after, await operationInProgress() == nil else { return false }
        let branch = await currentHead()?.branch
        guard branch == undo.branch else { return false }
        let head = try? await commit(of: "HEAD")
        let original = try? await commit(of: "ORIG_HEAD")
        return head == after && original == undo.before
    }

    /// Puts the branch back on `ORIG_HEAD`, the commit before the rebase, keeping uncommitted changes (`git reset --keep`), and moves stacked branches back that are still where the rebase put them.
    func undoRebase(_ undo: RebaseUndo) async throws {
        guard await canUndoRebase(undo) else { throw GitError(arguments: ["reset", "--keep", "ORIG_HEAD"], exitCode: 1, stderr: "HEAD has moved since the rebase; there is nothing to undo.") }
        // Stacked branches go back first, only those still where the rebase put them; the record is removed once the branch is back too.
        var moves: [String] = []
        for move in undo.stacked {
            guard let after = move.after, (try? await commit(of: move.ref.revision)) == after else { continue }
            moves.append("update \(move.ref) \(move.before) \(after)\n")
        }
        try await updateRefs(moves)
        _ = try await runner.runWrite(["reset", "--keep", undo.before.rawValue])
        if let session = try? await rebaseSession(), !session.exists { session.remove() }
    }

    /// The session folder of this worktree and git's own rebase folder next to it.
    func rebaseSession() async throws -> RebaseSession {
        let result = try await runner.run(["rev-parse", "--path-format=absolute", "--git-path", RebaseSession.folderName, "--git-path", "rebase-merge"])
        let paths = result.stdoutString.split(separator: "\n").map(String.init)
        guard paths.count == 2 else { throw GitError(arguments: result.arguments, exitCode: 0, stderr: "unexpected output: \(result.stdoutString)") }
        return RebaseSession(directory: URL(fileURLWithPath: paths[0], isDirectory: true), rebaseDirectory: URL(fileURLWithPath: paths[1], isDirectory: true))
    }

    /// The environment and options for continuing or skipping a rebase: the app's message script while its session lasts, otherwise none that could open an editor.
    func rebaseContinuation() async -> (options: [String], environment: [String: String]) {
        guard let session = try? await rebaseSession(), session.exists else { return ([], ["GIT_EDITOR": "true"]) }
        return (Self.messageConfig, session.environment)
    }
}

extension Worktree {
    /// The files an interactive rebase started by the app keeps next to git's own state: the todo list, the prepared messages, the two editor scripts and what the branches pointed at before.
    ///
    /// git asks for the todo list through `GIT_SEQUENCE_EDITOR` and for commit messages through `GIT_EDITOR`. Both point at small `/bin/sh` scripts here instead of a helper mode of the app:
    /// they work for every program that uses the engine (app and tests), need no path to the app binary, and stay valid while a stopped rebase waits, across app updates and restarts.
    /// The message script looks at the last line of git's `done` file, which names the todo line git has just run, and writes the message prepared for that commit; for any other commit it leaves git's text untouched, as `GIT_EDITOR=true` would. Neither script ever opens an editor.
    /// The folder lives in the worktree's own git directory (`git rev-parse --git-path gitbonsai-rebase`), so each worktree has its own.
    struct RebaseSession {
        static let folderName = "gitbonsai-rebase"

        let directory: URL
        /// git's `rebase-merge` folder of the same worktree, whose `done` file the message script reads.
        let rebaseDirectory: URL

        private var todoFile: URL { directory.appendingPathComponent("todo") }
        private var messagesDirectory: URL { directory.appendingPathComponent("messages", isDirectory: true) }
        private var sequenceEditor: URL { directory.appendingPathComponent("sequence-editor.sh") }
        private var messageEditor: URL { directory.appendingPathComponent("message-editor.sh") }
        private var stateFile: URL { directory.appendingPathComponent("state.json") }
        /// What a finished rebase left to undo; it outlives the rest of the session until the next rebase or the undo.
        private var undoFile: URL { directory.appendingPathComponent("undo.json") }

        var exists: Bool { FileManager.default.fileExists(atPath: messageEditor.path) }

        /// The environment for `git rebase` and for continuing or skipping it.
        var environment: [String: String] {
            [
                "GIT_SEQUENCE_EDITOR": Self.shellQuoted(sequenceEditor.path),
                "GIT_EDITOR": Self.shellQuoted(messageEditor.path),
            ]
        }

        /// Writes a fresh session for `plan`, replacing one left over from an earlier rebase.
        func create(for plan: RebasePlan, state: RebaseUndo) throws {
            try emptyFolder()
            try Data(plan.todoText.utf8).write(to: todoFile)
            for (sha, message) in plan.editorMessages {
                try Data(message.utf8).write(to: messagesDirectory.appendingPathComponent(sha))
            }
            try writeScripts(sequenceEditor: Self.sequenceEditorScript(todo: todoFile.path))
            try JSONEncoder().encode(state).write(to: stateFile)
        }

        func emptyFolder() throws {
            remove()
            try FileManager.default.createDirectory(at: messagesDirectory, withIntermediateDirectories: true)
        }

        /// The session exists once the message editor does, so the scripts come after what they read.
        func writeScripts(sequenceEditor script: String) throws {
            try writeScript(script, to: sequenceEditor)
            try writeScript(Self.messageEditorScript(done: rebaseDirectory.appendingPathComponent("done").path, messages: messagesDirectory.path), to: messageEditor)
        }

        fileprivate func readState() -> RebaseUndo? { read(from: stateFile) }

        func read<Value: Decodable>(from file: URL) -> Value? {
            guard let data = try? Data(contentsOf: file) else { return nil }
            return try? JSONDecoder().decode(Value.self, from: data)
        }

        func remove() {
            try? FileManager.default.removeItem(at: directory)
        }

        /// Ends the session of a finished rebase and keeps only its undo record. The record is written before anything else goes, so a failed write leaves the session to finish again rather than losing the undo.
        func finish(with undo: RebaseUndo) throws {
            let files = FileManager.default
            try JSONEncoder().encode(undo).write(to: undoFile, options: .atomic)
            for item in try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) where item.lastPathComponent != undoFile.lastPathComponent {
                try? files.removeItem(at: item)
            }
        }

        fileprivate func readUndo() -> RebaseUndo? { read(from: undoFile) }

        private func writeScript(_ script: String, to url: URL) throws {
            try Data(script.utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }

        private static func sequenceEditorScript(todo: String) -> String {
            """
            #!/bin/sh
            # GitBonsai: hands git the todo list the app prepared.
            cat \(shellQuoted(todo)) > "$1"

            """
        }

        private static func messageEditorScript(done: String, messages: String) -> String {
            """
            #!/bin/sh
            # GitBonsai: supplies the message prepared for the step git has just run; never opens an editor.
            file="$1"
            done_file=\(shellQuoted(done))
            messages=\(shellQuoted(messages))
            [ -f "$done_file" ] || exit 0
            last=""
            while IFS= read -r line || [ -n "$line" ]; do
                case "$line" in
                    ''|'#'*) ;;
                    *) last="$line" ;;
                esac
            done < "$done_file"
            set -f
            set -- $last
            [ $# -ge 2 ] || exit 0
            shift
            case "$1" in -C|-c) shift ;; esac
            sha="$1"
            case "$sha" in */*|.*|'') exit 0 ;; esac
            if [ -f "$messages/$sha" ]; then
                cat "$messages/$sha" > "$file"
            fi
            exit 0

            """
        }

        /// Single quotes keep spaces and every other character literal; a single quote itself is closed, escaped and reopened.
        private static func shellQuoted(_ text: String) -> String {
            "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
    }
}

/// Where a finished interactive rebase started, so that it can be undone: the branch and the stacked branches it moved, each with its place before and after.
public struct RebaseUndo: Sendable, Equatable, Codable {
    public struct Move: Sendable, Equatable, Codable {
        public let ref: Ref
        public let before: ObjectName
        public var after: ObjectName?

        public init(ref: Ref, before: ObjectName, after: ObjectName?) {
            self.ref = ref
            self.before = before
            self.after = after
        }
    }

    /// The current branch as a full ref name, or nil for a detached HEAD.
    public let branch: Ref?
    public let before: ObjectName
    /// HEAD once the rebase has finished; nil while it still runs.
    public var after: ObjectName?
    /// Other branches `--update-refs` was asked to move.
    public var stacked: [Move]

    public init(branch: Ref?, before: ObjectName, after: ObjectName?, stacked: [Move]) {
        self.branch = branch
        self.before = before
        self.after = after
        self.stacked = stacked
    }

    /// The record of `plan` before it runs from `before`.
    init(of plan: RebasePlan, branch: Ref?, before: ObjectName) {
        let stacked = plan.updateRefs ? plan.branches.flatMap { sha, refs in refs.map { Move(ref: $0, before: sha, after: nil) } } : []
        self.init(branch: branch, before: before, after: nil, stacked: stacked.sorted { $0.ref < $1.ref })
    }

    public var shortBranch: String? { branch?.shortName }
}
