import Foundation

/// One line of git's transfer progress (`git clone --progress`, `git fetch --progress`), such as "Receiving objects:  45% (450/1000)".
public struct TransferProgress: Sendable, Equatable {
    public enum Phase: String, Sendable {
        case counting = "Counting objects"
        case compressing = "Compressing objects"
        case receiving = "Receiving objects"
        case resolving = "Resolving deltas"
        case updatingFiles = "Updating files"
    }

    public let phase: Phase
    public let completed: Int
    public let total: Int

    public init(phase: Phase, completed: Int, total: Int) {
        self.phase = phase
        self.completed = completed
        self.total = total
    }

    public var fraction: Double { total > 0 ? Double(completed) / Double(total) : 0 }

    /// The progress lines in `output`, which git separates with carriage returns while a phase runs and a newline when it ends. Other lines are ignored.
    public static func parse(_ output: String) -> [TransferProgress] {
        output.split(whereSeparator: { $0 == "\r" || $0 == "\n" }).compactMap { parseLine(String($0)) }
    }

    fileprivate static func parseLine(_ line: String) -> TransferProgress? {
        var text = Substring(line)
        if text.hasPrefix("remote: ") { text = text.dropFirst("remote: ".count) }
        guard let colon = text.firstIndex(of: ":"), let phase = Phase(rawValue: String(text[..<colon])) else { return nil }
        guard let open = text.firstIndex(of: "("), let close = text[open...].firstIndex(of: ")") else { return nil }
        let counts = text[text.index(after: open)..<close].split(separator: "/")
        guard counts.count == 2, let completed = Int(counts[0]), let total = Int(counts[1]) else { return nil }
        return TransferProgress(phase: phase, completed: completed, total: total)
    }
}

/// Splits stderr chunks into progress lines; a line may arrive in two chunks.
final class ProgressReader: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = ""
    private let report: @Sendable (TransferProgress) -> Void

    init(_ report: @escaping @Sendable (TransferProgress) -> Void) {
        self.report = report
    }

    func append(_ chunk: Data) {
        lock.lock()
        pending += String(decoding: chunk, as: UTF8.self)
        var lines: [String] = []
        while let end = pending.firstIndex(where: { $0 == "\r" || $0 == "\n" }) {
            lines.append(String(pending[..<end]))
            pending = String(pending[pending.index(after: end)...])
        }
        lock.unlock()
        for line in lines {
            if let progress = TransferProgress.parseLine(line) { report(progress) }
        }
    }
}
