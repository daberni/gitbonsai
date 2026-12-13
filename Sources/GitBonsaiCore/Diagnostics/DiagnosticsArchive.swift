import Foundation
import OSLog

/// What "Export diagnostics…" writes: the app's own log entries and a description of the app, zipped into one file. Nothing leaves the Mac.
package enum DiagnosticsArchive {
    package static let logFileName = "log.txt"
    package static let infoFileName = "info.txt"

    /// The entries this process wrote under `Log.subsystem` since `date`, one line each.
    /// The store hands out `.private` values as `<private>`, even to the process that wrote them, unless the Mac logs private data (a configuration profile); public parts such as command names, outcomes, durations and exit codes always come through.
    package static func logLines(since date: Date) throws -> [String] {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        let predicate = NSPredicate(format: "subsystem == %@", Log.subsystem)
        let entries = try store.getEntries(at: store.position(date: date), matching: predicate)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return entries.compactMap { entry in
            guard let log = entry as? OSLogEntryLog else { return nil }
            return "\(formatter.string(from: log.date)) [\(log.category)] \(level(log.level)) \(log.composedMessage)"
        }
    }

    /// Writes `files` into a folder named after `archive` and zips it there with `ditto`, the way Finder compresses.
    package static func write(_ files: [String: String], to archive: URL) throws {
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let folder = staging.appendingPathComponent(archive.deletingPathExtension().lastPathComponent, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: staging) }
        for (name, content) in files {
            try Data(content.utf8).write(to: folder.appendingPathComponent(name))
        }
        try? FileManager.default.removeItem(at: archive)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", "--keepParent", folder.path, archive.path]
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: archive.path]) }
    }

    private static func level(_ level: OSLogEntryLog.Level) -> String {
        switch level {
        case .debug: "debug"
        case .info: "info"
        case .notice: "notice"
        case .error: "error"
        case .fault: "fault"
        default: "-"
        }
    }
}
