import Foundation
import GitEngine

extension OperationReport {
    /// The toast for what a rebase, cherry-pick or revert reported besides its result, or nil.
    var skippedStepsText: RefString? {
        let skipped = alreadyApplied
        switch (skipped > 0, skippedEmptyStep) {
        case (true, true): return RefString(LocalizedStringResource("rebase.skipped.commitsAndEmptyStep", defaultValue: "Skipped \(skipped) already applied commits and an empty step", bundle: .module))
        case (true, false): return RefString(LocalizedStringResource("rebase.skipped.commits", defaultValue: "Skipped \(skipped) already applied commits", bundle: .module))
        case (false, true): return RefString(LocalizedStringResource("rebase.skipped.emptyStep", defaultValue: "Skipped an empty step", bundle: .module))
        case (false, false): return nil
        }
    }
}
