import Foundation
import System

/// An interactive rebase git has started and that waits, before its first step, for the user's plan.
/// git wrote its own todo list, following the user's configuration (`rebase.autoSquash`, `rebase.updateRefs`, `rebase.instructionFormat` …), stashed local changes and checked out the commit it replays onto; nothing else ran yet.
public struct PlannedRebase: Sendable, Equatable {
    /// The old base: the commits after it are replayed.
    public let base: ObjectName
    /// The commit the steps land on; `base` itself for an in-place rebase.
    public let target: ObjectName
    /// The branch or tag the target was chosen by, if any.
    public let targetRef: Ref?
    /// The branch being rebased, nil for a detached HEAD.
    public let branch: Ref?
    /// Where HEAD was when the rebase started.
    public let originalHead: ObjectName
    /// git's todo list as it proposes it.
    public let proposal: String
}

extension Worktree {
    /// Starts `git rebase --interactive` from `base` onto `target` and lets git stop at once, with its todo list written and waiting: the sequence editor puts a `break` in front of git's own list.
    /// The rebase is in progress from here on, as git and every other tool see it; `continuePlannedRebase(_:)` runs the user's plan, `cancelPlannedRebase()` aborts it, and `plannedRebase()` finds it again after a restart.
    public func beginPlannedRebase(from base: ObjectName, onto target: ObjectName, targetRef: Ref?) async throws -> PlannedRebase {
        let head = try await commit(of: .head)
        let session = try await rebaseSession()
        try session.createPlanning(PlanningRecord(base: base, target: target, targetRef: targetRef))
        let onto = base == target ? [] : ["--onto", target.rawValue]
        let arguments = Self.messageConfig + ["rebase", "--interactive", "--empty=drop", "--autostash"] + onto + ["--end-of-options", base.rawValue]
        do {
            _ = try await runner.runWrite(arguments, environment: session.environment)
        } catch {
            // git refused before it started, or stopped elsewhere; a rebase it left in progress is the banner's to show.
            if await operationInProgress() == nil { session.remove() }
            throw error
        }
        guard let planned = await plannedRebase() else {
            throw GitError(arguments: arguments, exitCode: 0, stderr: "git did not stop before the first step of the rebase.")
        }
        guard planned.originalHead == head else { throw GitError(arguments: arguments, exitCode: 0, stderr: "HEAD moved while the rebase started.") }
        return planned
    }

    /// The rebase `beginPlannedRebase` started while it still waits for its plan, also after the app was restarted; nil otherwise.
    public func plannedRebase() async -> PlannedRebase? {
        guard let progress = await operationInProgress(), progress.stop == .planning, let session = try? await rebaseSession(), let record = session.readPlanning() else { return nil }
        let directory = session.rebaseDirectory.path
        func read(_ file: String) -> String? { try? String(contentsOfFile: directory + "/" + file, encoding: .utf8) }
        guard let head = read("orig-head")?.trimmingCharacters(in: .whitespacesAndNewlines), !head.isEmpty, let todo = read("git-rebase-todo") else { return nil }
        return PlannedRebase(base: record.base, target: record.target, targetRef: record.targetRef, branch: progress.branch, originalHead: ObjectName(head), proposal: todo)
    }

    /// Replaces git's waiting todo list with `plan` (`git rebase --edit-todo`) and lets it run (`git rebase --continue`). Stops and failures behave as in `startInteractiveRebase(_:)`.
    public func continuePlannedRebase(_ plan: RebasePlan) async throws -> InteractiveRebaseOutcome {
        if let problem = plan.problem { throw problem }
        guard let planned = await plannedRebase() else { throw GitError(arguments: ["rebase", "--continue"], exitCode: 1, stderr: "No planned rebase is waiting.") }
        let stacked = plan.updateRefs ? plan.branches.flatMap { sha, refs in refs.map { RebaseUndo.Move(ref: $0, before: sha, after: nil) } }.sorted { $0.ref < $1.ref } : []
        let session = try await rebaseSession()
        do {
            try session.create(for: plan, state: RebaseUndo(branch: planned.branch, before: planned.originalHead, after: nil, stacked: stacked))
            _ = try await runner.runWrite(["rebase", "--edit-todo"], environment: session.environment)
        } catch {
            // git's list is still the one waiting: the planning record comes back, so the banner and the sheet still find the rebase that waits for its plan.
            try? session.createPlanning(PlanningRecord(base: planned.base, target: planned.target, targetRef: planned.targetRef))
            throw error
        }
        do {
            let result = try await runner.runWrite(Self.messageConfig + ["rebase", "--continue"], environment: session.environment)
            if let progress = await operationInProgress() { return .stopped(progress, output: result.stderr + result.stdoutString) }
            return .finished(firstCommit: await landing(of: plan))
        } catch let error as GitError {
            if let progress = await operationInProgress() { return .stopped(progress, output: error.stderr) }
            session.remove()
            throw error
        }
    }

    /// Ends the waiting rebase without running anything (`git rebase --abort`): HEAD, the branch and the stashed local changes come back.
    public func cancelPlannedRebase() async throws {
        guard await plannedRebase() != nil else { return }
        _ = try await runner.runWrite(["rebase", "--abort"])
        try? await rebaseSession().remove()
    }
}

/// What the app keeps about a rebase that waits for its plan, which git's own files do not say.
private struct PlanningRecord: Codable, Equatable {
    let base: ObjectName
    let target: ObjectName
    let targetRef: Ref?
}

extension Worktree.RebaseSession {
    private var planningFile: URL { directory.appendingPathComponent("planning.json") }

    /// Writes a session whose sequence editor keeps git's own list and puts a `break` in front of it, so git stops before the first step.
    fileprivate func createPlanning(_ record: PlanningRecord) throws {
        let files = FileManager.default
        try? files.removeItem(at: directory)
        try files.createDirectory(at: messagesDirectory, withIntermediateDirectories: true)
        try writeScript(Self.planningSequenceEditorScript, to: sequenceEditor)
        try writeScript(Self.messageEditorScript(done: rebaseDirectory.appendingPathComponent("done").path, messages: messagesDirectory.path), to: messageEditor)
        try JSONEncoder().encode(record).write(to: planningFile)
    }

    fileprivate func readPlanning() -> PlanningRecord? {
        guard let data = try? Data(contentsOf: planningFile) else { return nil }
        return try? JSONDecoder().decode(PlanningRecord.self, from: data)
    }

    /// Whether the app's planning record lies next to git's `rebase-merge` folder at `rebaseDirectory`.
    static func isPlanning(rebaseDirectory: String) -> Bool {
        let gitDirectory = FilePath(rebaseDirectory).removingLastComponent().string
        return FileManager.default.fileExists(atPath: gitDirectory + "/gitbonsai-rebase/planning.json")
    }

    private static let planningSequenceEditorScript = """
        #!/bin/sh
        # GitBonsai: keeps git's todo list and stops before its first step, so the app can show the list and hand back the user's plan.
        list=$(cat "$1") || exit 1
        printf 'break\\n%s\\n' "$list" > "$1"

        """
}
