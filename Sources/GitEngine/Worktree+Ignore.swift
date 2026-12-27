import Foundation

extension Worktree {
    /// Appends `rules` to the `.gitignore` at the root of this working tree and creates the file when there is none. git has no command for this.
    public func ignore(_ rules: [IgnoreRule]) throws {
        let file = url(of: ".gitignore")
        if !FileManager.default.fileExists(atPath: file.path) { try Data().write(to: file, options: .withoutOverwriting) }
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        // Reading to the end also puts the next write there.
        let content = try handle.readToEnd() ?? Data()
        // Without a final newline the first rule would continue the last line.
        let endsInsideLine = !content.isEmpty && content.last != UInt8(ascii: "\n")
        let lines = rules.map { $0.pattern + "\n" }.joined()
        try handle.write(contentsOf: Data(((endsInsideLine ? "\n" : "") + lines).utf8))
    }
}
