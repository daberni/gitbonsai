import Foundation
import GitEngine

/// The result of a three-way merge as the user builds it, change by change: which sides are taken and in which order, or lines the word merge produced or the user typed.
/// Changes of one side start as taken, as git merges them; conflicts start open. Taking a side appends it after what is taken already; untaking it takes it out again, and a conflict with nothing taken is open again. A decided change with nothing taken keeps the base.
/// Typed lines belong to the change or the run of agreeing lines they were typed into. Taking or untaking a side rebuilds that change from the base and its remaining takes, so typed lines in that change give way while typed lines everywhere else stay.
package struct MergeResolution: Sendable, Equatable {
    package struct State: Sendable, Equatable {
        /// The sides in the result, in the order they were taken.
        package var taken: [ConflictSide]
        /// Sides the user took or ignored; a conflict is resolved once one side is.
        var decided: Set<ConflictSide>
        /// The word merge, in place of the sides.
        fileprivate(set) var merged: [String]?
        /// What the user typed over all of this, which counts again once the typed lines are gone.
        fileprivate(set) var typed: [String]?

        init(taken: [ConflictSide], decided: Set<ConflictSide>) {
            self.taken = taken
            self.decided = decided
        }

        /// Lines that show in place of the sides.
        package var replacement: [String]? { typed ?? merged }
    }

    /// A run of lines of the result: agreeing lines (by region index) or the lines of a change (by change index). An open conflict stands in with its base.
    package struct Segment: Sendable, Equatable {
        package enum Kind: Sendable, Equatable {
            case same(region: Int)
            case change(Int)
        }

        package let kind: Kind
        package let lines: [String]
    }

    package let document: MergeDocument
    package private(set) var states: [State]
    /// Lines typed into a run of agreeing lines, by region index.
    package private(set) var sameEdits: [Int: [String]] = [:]
    /// The states around edits that the lines alone do not lead back over: across several segments, or taking lines out at the edge of one.
    private var history: [MergeResolution] = []

    /// What undo may need is no decision.
    package static func == (lhs: MergeResolution, rhs: MergeResolution) -> Bool {
        lhs.document == rhs.document && lhs.states == rhs.states && lhs.sameEdits == rhs.sameEdits
    }

    init(document: MergeDocument) {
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
    init(document: MergeDocument, states: [State], sameEdits: [Int: [String]] = [:]) {
        self.init(document: document)
        if states.count == self.states.count {
            self.states = states
            self.sameEdits = sameEdits
        }
    }

    package var changes: [MergeChange] { document.changes }

    package mutating func take(_ side: ConflictSide, at index: Int) {
        guard states.indices.contains(index) else { return }
        let side = Self.normalized(side, in: changes[index])
        if !states[index].taken.contains(side) { states[index].taken.append(side) }
        states[index].decided.insert(side)
        dropReplacement(at: index)
    }

    /// Takes a side out of the result again; a conflict left with nothing taken is open again.
    package mutating func untake(_ side: ConflictSide, at index: Int) {
        guard states.indices.contains(index) else { return }
        let side = Self.normalized(side, in: changes[index])
        states[index].taken.removeAll { $0 == side }
        dropReplacement(at: index)
        if changes[index].kind == .conflict && states[index].taken.isEmpty { states[index].decided = [] }
    }

    package func isTaken(_ side: ConflictSide, at index: Int) -> Bool {
        guard states.indices.contains(index) else { return false }
        return states[index].replacement == nil && states[index].taken.contains(Self.normalized(side, in: changes[index]))
    }

    /// Both sides made the same change; it is taken once, as ours.
    private static func normalized(_ side: ConflictSide, in change: MergeChange) -> ConflictSide {
        change.kind == .both ? .ours : side
    }

    mutating func setMerged(_ lines: [String], at index: Int) {
        guard states.indices.contains(index) else { return }
        dropReplacement(at: index)
        states[index].merged = lines
        states[index].decided = [.ours, .theirs]
    }

    private mutating func dropReplacement(at index: Int) {
        states[index].merged = nil
        states[index].typed = nil
        // The text is another one now, and the undo of its edits starts over.
        history = []
    }

    /// Resolves every open conflict with the sides in `order`.
    package mutating func takeInOpenConflicts(_ order: [ConflictSide]) {
        for index in states.indices where !isResolved(index) {
            order.forEach { take($0, at: index) }
        }
    }

    /// Takes the given sides of every change that is not a conflict, where that side changed something and is not taken yet.
    package mutating func takeNonConflicting(_ sides: Set<ConflictSide>) {
        for (index, change) in changes.enumerated() where change.kind != .conflict {
            for side in [ConflictSide.ours, .theirs] where sides.contains(side) && change.lines(of: side) != change.base && !isTaken(side, at: index) {
                take(side, at: index)
            }
        }
    }

    /// Changes that are not conflicts and have a side not in the result, per side.
    package func untakenNonConflicting(_ side: ConflictSide) -> Int {
        changes.indices.filter { changes[$0].kind != .conflict && changes[$0].lines(of: side) != changes[$0].base && !isTaken(side, at: $0) }.count
    }

    package func isResolved(_ index: Int) -> Bool {
        guard states.indices.contains(index) else { return false }
        return !states[index].decided.isEmpty || states[index].replacement != nil
    }

    /// The lines of a change in the result, nil while it is an open conflict.
    package func result(at index: Int) -> [String]? {
        guard isResolved(index) else { return nil }
        let state = states[index]
        return state.replacement ?? sides(at: index)
    }

    private func sides(at index: Int) -> [String] {
        let (change, taken) = (changes[index], states[index].taken)
        return taken.isEmpty ? change.base : taken.flatMap { change.lines(of: $0) }
    }

    /// Something was chosen, merged by words or typed.
    package var hasDecisions: Bool { self != MergeResolution(document: document) }

    package var openConflicts: Int { states.indices.filter { !isResolved($0) }.count }

    /// The result as it is shown, with each open conflict's base standing in for it.
    package var segments: [Segment] {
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
    package var text: String? {
        guard openConflicts == 0 else { return nil }
        let lines = segments.flatMap(\.lines)
        guard !lines.isEmpty else { return "" }
        return lines.joined(separator: "\n") + (document.endsWithNewline ? "\n" : "")
    }

    /// Takes an edit of the shown result: `inserted` in the place of `removed`. Typed lines decide the change they are in, until they are gone again: a segment that shows what it did before it was typed into is in its earlier state, so an open conflict is open again instead of resolved with its base.
    /// The lines alone can fit several states: a line typed into an empty conflict and the undo of deleting the same line beside it are one and the same edit here. The state with the most open conflicts wins, since an open conflict asks again, while one decided by mistake drops both sides.
    package mutating func edit(_ removed: Range<Int>, with inserted: [String]) {
        guard lines(in: removed) != inserted else { return }
        var earlier = self
        earlier.history = []
        var result = earlier
        let isRemembered = result.type(inserted, over: removed)
        let place = removed.lowerBound..<(removed.lowerBound + inserted.count)
        let lines = result.segments.flatMap(\.lines)
        // The number of lines and the edited ones come first: comparing whole texts would slow typing down in a long file.
        let fitting = history.reversed().filter { $0.lineCount == lines.count && Self.areSame($0.lines(in: place), inserted) && Self.areSame($0.segments.flatMap(\.lines), lines) }
        result = (fitting + [result]).min { $0.openConflicts > $1.openConflicts } ?? result
        result.history = history + (isRemembered ? [earlier, result] : [])
        self = result
    }

    /// The lines go to the segment they were typed into; those of an edit across several segments go to the first, and the others it covered become empty. Returns whether an undo may need the state before.
    private mutating func type(_ inserted: [String], over removed: Range<Int>) -> Bool {
        let segments = self.segments
        var starts: [Int] = []
        var offset = 0
        for segment in segments {
            starts.append(offset)
            offset += segment.lines.count
        }
        let touched: [Int]
        if removed.isEmpty {
            // An insertion between segments goes to a change next to it before a run of agreeing lines, but not to an open conflict that shows its base: that would decide it for lines beside it.
            let place = removed.lowerBound
            let candidates = segments.indices.filter { starts[$0] <= place && place <= starts[$0] + segments[$0].lines.count }
            let preferred = candidates.first { index in
                guard case .change(let change) = segments[index].kind else { return false }
                return isResolved(change) || segments[index].lines.isEmpty
            }
            touched = [preferred ?? candidates.first { if case .same = segments[$0].kind { true } else { false } } ?? candidates.first].compactMap { $0 }
        } else {
            touched = segments.indices.filter { starts[$0] < removed.upperBound && removed.lowerBound < starts[$0] + segments[$0].lines.count }
        }
        guard let first = touched.first, let last = touched.last else { return false }
        let head = Array(segments[first].lines.prefix(max(0, removed.lowerBound - starts[first])))
        let tail = Array(segments[last].lines.dropFirst(max(0, removed.upperBound - starts[last])))
        type(head + inserted + tail, into: segments[first])
        for index in touched.dropFirst() { type([], into: segments[index]) }
        return touched.count > 1 || inserted.count < removed.count
    }

    private var lineCount: Int { segments.reduce(0) { $0 + $1.lines.count } }

    /// The lines of the shown result in `range`, as far as it has them.
    private func lines(in range: Range<Int>) -> [String] {
        var offset = 0
        return segments.flatMap { segment in
            defer { offset += segment.lines.count }
            return segment.lines[((range.lowerBound - offset)..<(range.upperBound - offset)).clamped(to: segment.lines.indices)]
        }
    }

    /// Whatever their endings: an undo of deleted lines does not know them.
    private static func areSame(_ lines: [String], _ others: [String]) -> Bool {
        func bare(_ line: String) -> Substring { line.utf8.last == 0x0D ? line.dropLast() : line[...] }
        return lines.count == others.count && zip(lines, others).allSatisfy { $0 == $1 || bare($0) == bare($1) }
    }

    /// Lines equal to those beneath give way to them.
    private mutating func type(_ lines: [String], into segment: Segment) {
        guard lines != segment.lines else { return }
        switch segment.kind {
        case .same(let region):
            guard case .same(let original) = document.regions[region] else { return }
            sameEdits[region] = Self.areSame(lines, original) ? nil : lines
        case .change(let index):
            states[index].typed = Self.areSame(lines, states[index].merged ?? sides(at: index)) ? nil : lines
        }
    }
}
