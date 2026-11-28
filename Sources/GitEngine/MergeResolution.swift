import Foundation

/// The result of a three-way merge as the user builds it, change by change: which sides are taken and in which order, or lines the word merge produced or the user typed.
/// Changes of one side start as taken, as git merges them; conflicts start open. Taking a side appends it after what is taken already; untaking it takes it out again, and a conflict with nothing taken is open again. A decided change with nothing taken keeps the base.
/// Typed lines belong to the change or the run of agreeing lines they were typed into. Taking or untaking a side rebuilds that change from the base and its remaining takes, so typed lines in that change give way while typed lines everywhere else stay.
public struct MergeResolution: Sendable, Equatable {
    public struct State: Sendable, Equatable {
        /// The sides in the result, in the order they were taken.
        public var taken: [ConflictSide]
        /// Sides the user took or ignored; a conflict is resolved once one side is.
        public var decided: Set<ConflictSide>
        /// Lines that replace the sides: the word merge, or what the user typed into the change.
        public var merged: [String]?

        public init(taken: [ConflictSide], decided: Set<ConflictSide>, merged: [String]? = nil) {
            self.taken = taken
            self.decided = decided
            self.merged = merged
        }
    }

    /// A run of lines of the result: agreeing lines (by region index) or the lines of a change (by change index). An open conflict stands in with its base.
    public struct Segment: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            case same(region: Int)
            case change(Int)
        }

        public let kind: Kind
        public let lines: [String]
    }

    public let document: MergeDocument
    public private(set) var states: [State]
    /// Lines typed into a run of agreeing lines, by region index.
    public private(set) var sameEdits: [Int: [String]] = [:]

    public init(document: MergeDocument) {
        self.document = document
        states = document.changes.map { change in
            switch change.kind {
            case .ours, .both: State(taken: [.ours], decided: [.ours, .theirs])
            case .theirs: State(taken: [.theirs], decided: [.ours, .theirs])
            case .conflict: State(taken: [], decided: [])
            }
        }
    }

    /// Continues with states kept from an earlier visit of the same document.
    public init(document: MergeDocument, states: [State], sameEdits: [Int: [String]] = [:]) {
        self.init(document: document)
        if states.count == self.states.count {
            self.states = states
            self.sameEdits = sameEdits
        }
    }

    public var changes: [MergeChange] { document.changes }

    public mutating func take(_ side: ConflictSide, at index: Int) {
        guard states.indices.contains(index) else { return }
        let side = Self.normalized(side, in: changes[index])
        if !states[index].taken.contains(side) { states[index].taken.append(side) }
        states[index].decided.insert(side)
        states[index].merged = nil
    }

    /// Takes a side out of the result again; a conflict left with nothing taken is open again.
    public mutating func untake(_ side: ConflictSide, at index: Int) {
        guard states.indices.contains(index) else { return }
        let side = Self.normalized(side, in: changes[index])
        states[index].taken.removeAll { $0 == side }
        states[index].merged = nil
        if changes[index].kind == .conflict && states[index].taken.isEmpty { states[index].decided = [] }
    }

    /// Takes a side that is not in the result, or takes it out again.
    public mutating func toggle(_ side: ConflictSide, at index: Int) {
        guard states.indices.contains(index) else { return }
        if isTaken(side, at: index) { untake(side, at: index) } else { take(side, at: index) }
    }

    public func isTaken(_ side: ConflictSide, at index: Int) -> Bool {
        guard states.indices.contains(index) else { return false }
        return states[index].merged == nil && states[index].taken.contains(Self.normalized(side, in: changes[index]))
    }

    /// Both sides made the same change; it is taken once, as ours.
    private static func normalized(_ side: ConflictSide, in change: MergeChange) -> ConflictSide {
        change.kind == .both ? .ours : side
    }

    public mutating func ignore(_ side: ConflictSide, at index: Int) {
        guard states.indices.contains(index) else { return }
        states[index].taken.removeAll { $0 == side }
        states[index].decided.insert(side)
        states[index].merged = nil
    }

    public mutating func setMerged(_ lines: [String], at index: Int) {
        guard states.indices.contains(index) else { return }
        states[index].merged = lines
        states[index].decided = [.ours, .theirs]
    }

    /// Resolves every open conflict with the sides in `order`.
    public mutating func takeInOpenConflicts(_ order: [ConflictSide]) {
        for index in states.indices where !isResolved(index) {
            order.forEach { take($0, at: index) }
        }
    }

    /// Takes the given sides of every change that is not a conflict, where that side changed something and is not taken yet.
    public mutating func takeNonConflicting(_ sides: Set<ConflictSide>) {
        for (index, change) in changes.enumerated() where change.kind != .conflict {
            for side in [ConflictSide.ours, .theirs] where sides.contains(side) && change.lines(of: side) != change.base && !isTaken(side, at: index) {
                take(side, at: index)
            }
        }
    }

    /// Changes that are not conflicts and have a side not in the result, per side.
    public func untakenNonConflicting(_ side: ConflictSide) -> Int {
        changes.indices.filter { changes[$0].kind != .conflict && changes[$0].lines(of: side) != changes[$0].base && !isTaken(side, at: $0) }.count
    }

    public func isResolved(_ index: Int) -> Bool {
        guard states.indices.contains(index) else { return false }
        return !states[index].decided.isEmpty || states[index].merged != nil
    }

    /// The lines of a change in the result, nil while it is an open conflict.
    public func result(at index: Int) -> [String]? {
        guard isResolved(index) else { return nil }
        let state = states[index]
        if let merged = state.merged { return merged }
        let change = changes[index]
        return state.taken.isEmpty ? change.base : state.taken.flatMap { change.lines(of: $0) }
    }

    public var openConflicts: Int { states.indices.filter { !isResolved($0) }.count }

    /// The result as it is shown, with each open conflict's base standing in for it.
    public var segments: [Segment] {
        var index = 0
        return document.regions.enumerated().map { region, content in
            switch content {
            case .same(let lines):
                return Segment(kind: .same(region: region), lines: sameEdits[region] ?? lines)
            case .change(let change):
                defer { index += 1 }
                return Segment(kind: .change(index), lines: result(at: index) ?? change.base)
            }
        }
    }

    /// The whole file, nil while a conflict is open.
    public var text: String? {
        guard openConflicts == 0 else { return nil }
        let lines = segments.flatMap(\.lines)
        guard !lines.isEmpty else { return "" }
        return lines.joined(separator: "\n") + (document.endsWithNewline ? "\n" : "")
    }

    /// Takes the result as the user typed it: the lines that differ from the shown result go to the segment they were typed into; an edit across several segments goes to the first, and the others it covered become empty.
    /// Typed lines decide the change they are in.
    public mutating func edit(_ lines: [String]) {
        let segments = self.segments
        let old = segments.flatMap(\.lines)
        guard old != lines else { return }
        var prefix = 0
        while prefix < old.count, prefix < lines.count, old[prefix] == lines[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < old.count - prefix, suffix < lines.count - prefix, old[old.count - 1 - suffix] == lines[lines.count - 1 - suffix] { suffix += 1 }
        let removed = prefix..<(old.count - suffix)
        let inserted = Array(lines[prefix..<(lines.count - suffix)])
        var starts: [Int] = []
        var offset = 0
        for segment in segments {
            starts.append(offset)
            offset += segment.lines.count
        }
        let touched: [Int]
        if removed.isEmpty {
            // An insertion between segments goes to a change next to it before a run of agreeing lines.
            let candidates = segments.indices.filter { starts[$0] <= prefix && prefix <= starts[$0] + segments[$0].lines.count }
            let preferred = candidates.first { if case .change = segments[$0].kind { true } else { false } } ?? candidates.first
            touched = preferred.map { [$0] } ?? []
        } else {
            touched = segments.indices.filter { starts[$0] < removed.upperBound && removed.lowerBound < starts[$0] + segments[$0].lines.count }
        }
        guard let first = touched.first, let last = touched.last else { return }
        let head = Array(segments[first].lines.prefix(max(0, prefix - starts[first])))
        let tail = Array(segments[last].lines.dropFirst(max(0, removed.upperBound - starts[last])))
        assign(head + inserted + tail, to: segments[first])
        for index in touched.dropFirst() { assign([], to: segments[index]) }
    }

    private mutating func assign(_ lines: [String], to segment: Segment) {
        guard lines != segment.lines else { return }
        switch segment.kind {
        case .same(let region):
            if case .same(let original) = document.regions[region], original == lines { sameEdits[region] = nil } else { sameEdits[region] = lines }
        case .change(let index):
            setMerged(lines, at: index)
        }
    }
}
