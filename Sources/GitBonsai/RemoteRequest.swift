import GitEngine

/// What the remote sheet starts from: a new remote, or the name and URL of the one to edit, and the names already taken.
struct RemoteQuestion {
    enum Mode: Equatable {
        case add
        case edit(name: Remote, url: String)
    }

    let mode: Mode
    /// Checks names as they are typed.
    let repository: Repository
    let existing: Set<Remote>
}

/// What the remote sheet asks git to do: add a remote, or give an existing one another name or URL.
struct RemoteRequest: Equatable {
    let name: Remote
    let url: String
    /// Fetches the new remote right away; only when adding.
    let fetch: Bool
}
