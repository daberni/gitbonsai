import Foundation
import GitBonsaiCore
import GitEngine

extension InteractiveRebaseUseCase.Model {
    /// A ref as a pill; a target without one is "this commit".
    nonisolated static func targetName(_ ref: Ref?) -> RefString {
        if let ref { return RefString(ref) }
        return RefString(LocalizedStringResource("rebase.onto.thisCommit", defaultValue: "this commit", bundle: .module))
    }
}
