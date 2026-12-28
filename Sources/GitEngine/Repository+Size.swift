import Foundation

extension Repository {
    /// The bytes its objects take on disk, loose and packed; objects borrowed from another repository through alternates do not count.
    public func objectsSize() async throws -> Int64 {
        let result = try await runner.run(["count-objects", "-v"])
        guard let size = Self.parseObjectsSize(result.stdoutString) else {
            throw GitError(arguments: result.arguments, exitCode: result.exitCode, stderr: result.stdoutString)
        }
        return size
    }

    /// `size` (loose) and `size-pack` are in KiB.
    static func parseObjectsSize(_ output: String) -> Int64? {
        let values = output.split(separator: "\n").reduce(into: [Substring: Int64]()) { values, line in
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { return }
            values[parts[0]] = Int64(parts[1].trimmingCharacters(in: .whitespaces))
        }
        guard let loose = values["size"], let packed = values["size-pack"] else { return nil }
        return (loose + packed) * 1024
    }
}
