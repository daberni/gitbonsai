import Foundation
import System
import Synchronization

/// When the app itself last wrote to a working tree, so the file watcher can tell the app's own writes from outside changes.
/// The action that wrote refreshes on its own; the file events it causes must not refresh a second time.
public enum WriteActivity {
    /// What the app is writing: anything a write command may touch, or only the index, which reads that compare the working tree with it may rewrite.
    public enum Kind: Sendable {
        case write
        case indexRefresh
    }

    /// How long after a write its file events may still arrive.
    static let settle: TimeInterval = 0.5

    struct Entry {
        var running = 0
        var began = Date.distantPast
        var ended = Date.distantPast

        /// A write that starts while another runs or settles continues its span, so it cannot cut off the earlier write's file events.
        mutating func begin(at now: Date) {
            if running == 0, now > ended.addingTimeInterval(WriteActivity.settle) { began = now }
            running += 1
        }

        mutating func end(at now: Date) {
            running -= 1
            ended = now
        }

        func covers(from first: Date, to last: Date) -> Bool {
            guard first >= began else { return false }
            return running > 0 || last <= ended.addingTimeInterval(WriteActivity.settle)
        }
    }

    private static let entries = Mutex<[FilePath: [Kind: Entry]]>([:])

    static func began(_ path: FilePath, _ kind: Kind = .write) {
        let key = RealPath.of(path)
        entries.withLock { $0[key, default: [:]][kind, default: Entry()].begin(at: Date()) }
    }

    static func ended(_ path: FilePath, _ kind: Kind = .write) {
        let key = RealPath.of(path)
        entries.withLock { $0[key, default: [:]][kind, default: Entry()].end(at: Date()) }
    }

    /// True when every moment from `first` to `last` falls into a write of the app on `path`, or into the settle time after it in which its file events still arrive.
    /// A burst that touched only the index (`indexOnly`) is also covered by the app's index-refreshing reads; any other file changed meanwhile is someone else's.
    public static func covers(_ path: FilePath, from first: Date, to last: Date, indexOnly: Bool = false) -> Bool {
        let key = RealPath.of(path)
        guard let kinds = entries.withLock({ $0[key] }) else { return false }
        if kinds[.write]?.covers(from: first, to: last) == true { return true }
        return indexOnly && kinds[.indexRefresh]?.covers(from: first, to: last) == true
    }
}

/// The path with every link resolved, as git records it and FSEvents reports it: `/tmp/x` becomes `/private/tmp/x`, which Foundation's `resolvingSymlinksInPath` would turn back.
/// A path that does not exist is only standardized.
public enum RealPath {
    public static func of(_ path: FilePath) -> FilePath {
        guard let resolved = realpath(path.string, nil) else { return FilePath(URL(fileURLWithPath: path.string).standardizedFileURL.path) }
        defer { free(resolved) }
        return FilePath(String(cString: resolved))
    }
}
