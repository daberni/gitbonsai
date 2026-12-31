import Foundation
import GitBonsaiCore
import GitEngine

private extension TagSyncState {
    var differs: Bool { if case .differs = self { true } else { false } }
}

/// The rows of the Tags list with their marks, as the branch labels draw them: laptop for a tag only here, cloud for one on the remote,
/// a clay cloud and wash for one that differs, a muted row for one only on the remote. With several remotes each mark names its remote.
struct TagRows {
    let rows: [PanelRow]
    let scopes: [PanelScope]

    /// `tags` in the order of the list; `states` is what each remote that answered has of every tag.
    init(tags: [Tag], remotes: [Remote], states: [(remote: Remote, states: [Ref: TagSyncState])]) {
        var byName: [Ref: [(remote: Remote, state: TagSyncState)]] = [:]
        for (remote, remoteStates) in states {
            for (name, state) in remoteStates { byName[name, default: []].append((remote, state)) }
        }
        let labelled = remotes.count > 1
        let localNames = Set(tags.map(\.ref))
        // The tags only remotes have, by name.
        let remoteOnly = byName.filter { name, states in !localNames.contains(name) && states.contains { if case .remoteOnly = $0.state { true } else { false } } }.keys.sorted()
        let localRows = tags.map { tag in Self.row(tag, states: byName[tag.ref] ?? [], labelled: labelled) }
        let remoteRows = remoteOnly.map { name in Self.remoteOnlyRow(name, states: byName[name] ?? [], labelled: labelled) }
        rows = localRows + remoteRows

        // The scopes are offered from the start whenever there is a remote, empty until it answers, so the switch in the title line never appears late.
        guard !remotes.isEmpty else {
            scopes = []
            return
        }
        let onlyLocal = Set(localNames.filter { name in byName[name]?.allSatisfy { $0.state == .localOnly } ?? false })
        let differing = Set(byName.filter { _, states in states.contains(where: \.state.differs) }.keys)
        let onlyRemote = Set(remoteOnly)
        scopes = [
            PanelScope(title: String(localized: "tag.scope.localOnly", defaultValue: "Local only", bundle: .module, comment: "Tag filter: tags no remote has."), empty: String(localized: "tag.scope.localOnlyEmpty", defaultValue: "No local-only tags", bundle: .module)) { onlyLocal.contains(.tag($0)) },
            PanelScope(title: String(localized: "tag.scope.remoteOnly", defaultValue: "Remote only", bundle: .module, comment: "Tag filter: tags only a remote has."), empty: String(localized: "tag.scope.remoteOnlyEmpty", defaultValue: "No remote-only tags", bundle: .module)) { onlyRemote.contains(.tag($0)) },
            PanelScope(title: String(localized: "tag.scope.diverging", defaultValue: "Diverging", bundle: .module, comment: "Tag filter: tags that point elsewhere on a remote."), empty: String(localized: "tag.scope.divergingEmpty", defaultValue: "No diverging tags", bundle: .module)) { differing.contains(.tag($0)) },
        ]
    }

    // MARK: Rows

    private static func row(_ tag: Tag, states: [(remote: Remote, state: TagSyncState)], labelled: Bool) -> PanelRow {
        let notes = (tag.isAnnotated ? [String(localized: "tag.row.annotated", defaultValue: "Annotated tag", bundle: .module)] : []) + states.map { describe($0.state, on: $0.remote) }
        var row = PanelRow(id: tag.name, glyph: .tag, title: tag.name, marker: tag.isAnnotated ? "◆" : nil, tooltip: notes.isEmpty ? nil : notes.joined(separator: "\n"), detail: tag.subject, date: tag.date, sha: tag.commit.short, searchText: tag.subject)
        row.badges = states.map { badge(for: $0.state, remote: $0.remote, labelled: labelled) }
        row.isHighlighted = states.contains(where: \.state.differs)
        return row
    }

    private static func remoteOnlyRow(_ name: Ref, states: [(remote: Remote, state: TagSyncState)], labelled: Bool) -> PanelRow {
        let having = states.compactMap { entry -> (remote: Remote, target: RemoteTag)? in if case .remoteOnly(let target) = entry.state { (entry.remote, target) } else { nil } }
        let target = having.first?.target
        let isAnnotated = target?.isAnnotated ?? false
        let remotes = having.map(\.remote.name).joined(separator: ", ")
        let detail = String(localized: "tag.status.onlyRemote", defaultValue: "Only on \(remotes), not fetched yet", bundle: .module, comment: "A tag only on the listed remotes.")
        var row = PanelRow(id: name.shortName, glyph: .tag, title: name.shortName, marker: isAnnotated ? "◆" : nil, tooltip: states.map { describe($0.state, on: $0.remote) }.joined(separator: "\n"), detail: detail, date: nil, sha: target?.commit.short ?? "", searchText: detail)
        row.badges = states.map { badge(for: $0.state, remote: $0.remote, labelled: labelled) }
        row.isDimmed = true
        return row
    }

    private static func badge(for state: TagSyncState, remote: Remote, labelled: Bool) -> PanelBadge {
        let label = labelled ? remote.name : nil
        return switch state {
        case .same, .remoteOnly: PanelBadge(glyph: .cloud, label: label, tone: .muted)
        case .localOnly: PanelBadge(glyph: .laptop, label: label, tone: .muted)
        case .differs: PanelBadge(glyph: .cloud, label: label, tone: .alert)
        }
    }

    private static func describe(_ state: TagSyncState, on remote: Remote) -> String {
        let remote = remote.name
        switch state {
        case .same:
            return String(localized: "tag.status.on", defaultValue: "On \(remote)", bundle: .module, comment: "Tooltip of a tag the remote has too.")
        case .localOnly:
            return String(localized: "tag.status.onlyLocal", defaultValue: "Only local, not on \(remote)", bundle: .module)
        case .remoteOnly(let target):
            let commit = target.commit.short
            return String(localized: "tag.status.onlyRemoteCommit", defaultValue: "Only on \(remote) (\(commit)), not fetched yet", bundle: .module)
        case .differs(let local, let other):
            let here = local.commit.short
            guard local.commit == other.commit else {
                let there = other.commit.short
                return String(localized: "tag.status.differentCommits", defaultValue: "Differs from \(remote): \(here) here, \(there) there", bundle: .module)
            }
            // Same commit, so the tags differ in kind, or both are annotated with different tag objects.
            switch (local.isAnnotated, other.isAnnotated) {
            case (false, true):
                return String(localized: "tag.status.lightweightHere", defaultValue: "Differs from \(remote): same commit \(here), but a lightweight tag here and an annotated tag there", bundle: .module)
            case (true, false):
                return String(localized: "tag.status.annotatedHere", defaultValue: "Differs from \(remote): same commit \(here), but an annotated tag here and a lightweight tag there", bundle: .module)
            default:
                return String(localized: "tag.status.differentAnnotated", defaultValue: "Differs from \(remote): same commit \(here), but different annotated tags here and there", bundle: .module)
            }
        }
    }
}
