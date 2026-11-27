import Foundation

extension Repository {
    /// git reports changes carried with `--autostash` that conflicted on their way back with exit code 0, so only its message tells: "Applying autostash resulted in conflicts" or "…however applying them resulted in conflicts", wrapped over lines.
    /// The conflicts are then in the working tree, and the stash stays as `autostash`.
    static func autostashConflicted(_ output: String) -> Bool {
        output.replacingOccurrences(of: "\n", with: " ").contains("resulted in conflicts")
    }
}
