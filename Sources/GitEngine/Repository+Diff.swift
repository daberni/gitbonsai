import Foundation

extension Repository {
    /// The line counts of the file lists, through the same textconv drivers as the diffs they summarize.
    static var countOptions: MachineDiff {
        var options = MachineDiff(.numstat)
        options.textconv = true
        options.nulTerminated = true
        return options
    }
}
