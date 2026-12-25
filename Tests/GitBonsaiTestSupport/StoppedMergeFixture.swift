import Foundation

/// A merge of `feature` into `main` that both changed the same line of every file.
package enum StoppedMergeFixture {
    package static let resolution = "top\nours and theirs\nbottom\n"

    /// Stops on conflicts in `paths`. rerere is on and puts `resolution` into the `replayed` files again, as an earlier stop of the same merge recorded it; git leaves them unmerged all the same.
    package static func make(in repo: FixtureRepo, conflicts paths: [String], replayed: [String] = [], attributes: String? = nil) throws {
        try repo.git("config", "rerere.enabled", String(!replayed.isEmpty))
        // The path keeps the conflicts apart; rerere shares one recording between files with the same conflict.
        func commit(_ side: String) throws {
            for path in paths + replayed { try repo.write(path, "top\n\(side) \(path.debugDescription)\nbottom\n") }
            try repo.git("add", "-A")
            try repo.git("commit", "-q", "-m", side)
        }
        if let attributes { try repo.write(".gitattributes", attributes) }
        try commit("base")
        try repo.git("switch", "-q", "-c", "feature")
        try commit("theirs")
        try repo.git("switch", "-q", "main")
        try commit("ours")
        _ = try? repo.git("merge", "feature")
        guard !replayed.isEmpty else { return }
        for path in replayed { try repo.write(path, resolution) }
        try repo.git("rerere")
        try repo.git("reset", "-q", "--hard")
        _ = try? repo.git("merge", "feature")
    }
}
