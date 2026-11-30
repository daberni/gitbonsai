import System
import GitEngine

/// What the "New Branch" sheet offers: the start points to pick from, the one picked first, and what the new branch is for.
struct NewBranchQuestion {
    enum Purpose {
        case branch
        /// `freeBranches` are the local branches no worktree has checked out; only those can get a worktree of their own.
        case worktree(freeBranches: Set<String>)
    }

    let repository: Repository
    /// The worktree whose history the start picker reads.
    let worktree: Worktree
    let purpose: Purpose
    let existingBranches: Set<String>
    let catalog: RefCatalog
    let selection: RefCatalog.Item?
    /// The folder a new worktree for a branch of this name goes to, until the folder is edited by hand.
    let defaultPath: (String) -> FilePath
}

/// What the "New Branch" sheet asks git to do.
struct NewBranchRequest: Equatable {
    enum Follow: Equatable {
        /// Only creates the branch.
        case stay
        /// Switches to it in the current folder.
        case checkout
        /// Checks it out in a new worktree at this path.
        case worktree(FilePath)
    }

    let name: String
    let start: Revision
    let follow: Follow
}
