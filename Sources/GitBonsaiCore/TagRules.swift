import GitEngine

/// Which remotes a tag's fetch, push and deletion are offered for, from how the tag stands on each remote.
package enum TagRules {
    /// One tag on every remote; nil where the remote has not answered or neither side has the tag.
    package typealias States = [(remote: Remote, state: TagSyncState?)]

    /// The remotes that have the tag while this repository does not, which "Fetch Tag" offers.
    package static func remotesOnlyHaving(_ states: States) -> [Remote] {
        states.compactMap { if case .remoteOnly = $0.state { $0.remote } else { nil } }
    }

    /// A remote that did not answer gets a normal push; git decides whether a tag may be updated.
    package static func remotesForPush(_ states: States) -> [Remote] {
        states.compactMap { remote, state in
            switch state {
            case nil, .localOnly, .differs: remote
            case .same, .remoteOnly: nil
            }
        }
    }

    /// The remotes that may have the tag, checked where their last answer confirms it.
    package static func remoteDeletions(_ states: States) -> [(remote: Remote, isChecked: Bool)] {
        states.compactMap { remote, state in
            switch state {
            case nil: (remote, false)
            case .localOnly: nil
            case .same, .differs, .remoteOnly: (remote, true)
            }
        }
    }
}

extension RepositoryState {
    /// How the tag stands on each remote, from the answers so far.
    package func remoteStates(ofTag name: Ref) -> TagRules.States {
        remoteTags.states(of: name, local: snapshot.refs.tag(name), otherLocal: snapshot.refs.otherTags[name], on: snapshot.remotes)
    }
}
