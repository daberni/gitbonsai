import GitBonsaiCore
import Foundation
import GitEngine

/// What the merge window shows: each side as its diff against the base, the result as the file it will write, and for each change the lines it covers in every column, its colour and the button beside each side.
/// A side's change lists the base lines it removed beside the lines it added, as a diff does; the result holds no removed text, so a taken deletion is a place between two lines there. An open conflict shows its base in the result, so it can be edited as it is.
struct MergeColumnsModel {
    enum Column: CaseIterable { case ours, result, theirs }

    /// A side's line against the base.
    enum LineKind: Equatable { case context, added, removed }

    /// One row of a side column: its text, its kind and its line number in the side's file, nil for a removed base line.
    struct SideLine: Equatable {
        let text: String
        let kind: LineKind
        let number: Int?
    }

    /// How a change is coloured in one column and on the connector band to the result.
    enum Tint: Equatable {
        case ours
        case theirs
        /// An open conflict.
        case conflict
        /// Both sides, the word merge or typed lines.
        case mixed
    }

    /// What a change not yet applied would do to the base lines it shows in the result.
    struct Pending: Equatable {
        enum Kind: Equatable {
        /// It would remove the lines.
        case deletion
        /// It would replace the lines.
        case modification
        /// It would insert lines here, between two lines.
        case addition
        }
        /// The side the change comes from.
        let side: Tint
        let kind: Kind
    }

    /// The button beside one side of a change.
    enum Action: Equatable {
        /// `>>` / `<<`: put this side into the result.
        case take
        /// ↘ / ↙: the other side is taken already; append this one below it.
        case addBelow
        /// Take this side out of the result again.
        case untake
    }

    struct Change: Equatable {
        let index: Int
        let isConflict: Bool
        /// Lines of the change in each column; an empty range is a place between two lines.
        let ours: Range<Int>
        let result: Range<Int>
        let theirs: Range<Int>
        /// nil where the side did not change anything here: no band, no button.
        let oursTint: Tint?
        let theirsTint: Tint?
        let resultTint: Tint?
        /// The side each result line came from, where both sides were taken as they are; nil otherwise, and the whole change shows `resultTint`.
        let resultSources: [Tint]?
        /// A change that is not in the result yet, with the side it comes from; the result shows the base lines where it would land.
        let pending: Pending?
        /// Whether a side is in the result; its band is drawn quieter then.
        let oursTaken: Bool
        let theirsTaken: Bool
        let oursAction: Action?
        let theirsAction: Action?

        func range(in column: Column) -> Range<Int> {
            switch column {
            case .ours: ours
            case .result: result
            case .theirs: theirs
            }
        }
    }

    private(set) var ours: [SideLine] = []
    private(set) var result: [String] = []
    private(set) var theirs: [SideLine] = []
    private(set) var changes: [Change] = []
    /// Line positions that belong together in all three columns, at the start and end of every region; scrolling maps between them.
    private(set) var anchors: [(ours: Int, result: Int, theirs: Int)] = [(0, 0, 0)]

    init(_ resolution: MergeResolution) {
        var segments = resolution.segments.makeIterator()
        for region in resolution.document.regions {
            guard let segment = segments.next() else { break }
            switch region {
            case .same(let lines):
                Self.append(lines.map { ($0, .context) }, to: &ours)
                Self.append(lines.map { ($0, .context) }, to: &theirs)
                result += segment.lines
            case .change(let change):
                guard case .change(let index) = segment.kind else { continue }
                let oursRows = Self.diff(from: change.base, to: change.ours)
                let theirsRows = Self.diff(from: change.base, to: change.theirs)
                let oursRange = ours.count..<(ours.count + oursRows.count)
                let theirsRange = theirs.count..<(theirs.count + theirsRows.count)
                let resultRange = result.count..<(result.count + segment.lines.count)
                Self.append(oursRows, to: &ours)
                Self.append(theirsRows, to: &theirs)
                result += segment.lines
                changes.append(Self.change(index, change, resolution: resolution, ours: oursRange, result: resultRange, theirs: theirsRange))
            }
            anchors.append((ours.count, result.count, theirs.count))
        }
    }

    private static func change(_ index: Int, _ change: MergeChange, resolution: MergeResolution, ours: Range<Int>, result: Range<Int>, theirs: Range<Int>) -> Change {
        let isConflict = change.kind == .conflict
        let isOpen = !resolution.isResolved(index)
        let state = resolution.states[index]
        // Both sides made the same change: it shows on both, its one button sits on ours.
        let oursChanged = isConflict || change.ours != change.base
        let theirsChanged = isConflict || (change.theirs != change.base && change.kind != .both)
        let oursTaken = resolution.isTaken(.ours, at: index)
        let theirsTaken = resolution.isTaken(.theirs, at: index)
        func action(taken: Bool, otherTaken: Bool) -> Action {
            if taken { return .untake }
            return isConflict && otherTaken ? .addBelow : .take
        }
        let resultTint: Tint? = if isOpen {
            .conflict
        } else if state.replacement != nil || state.taken.count > 1 {
            .mixed
        } else if state.taken == [.ours] {
            .ours
        } else if state.taken == [.theirs] {
            .theirs
        } else {
            nil
        }
        let pending: Pending? = {
            guard !isConflict, state.taken.isEmpty, state.replacement == nil else { return nil }
            let side: Tint = change.ours != change.base ? .ours : .theirs
            let lines = side == .ours ? change.ours : change.theirs
            let kind: Pending.Kind = lines.isEmpty ? .deletion : (change.base.isEmpty ? .addition : .modification)
            return Pending(side: side, kind: kind)
        }()
        let resultSources: [Tint]? = state.replacement == nil && state.taken.count > 1
            ? state.taken.flatMap { side in Array(repeating: side == .ours ? Tint.ours : .theirs, count: change.lines(of: side).count) }
            : nil
        return Change(
            index: index,
            isConflict: isConflict,
            ours: ours,
            result: result,
            theirs: theirs,
            oursTint: oursChanged ? (isOpen ? .conflict : .ours) : nil,
            theirsTint: change.theirs != change.base || isConflict ? (isOpen ? .conflict : .theirs) : nil,
            resultTint: resultTint,
            resultSources: resultSources?.count == result.count ? resultSources : nil,
            pending: pending,
            oursTaken: oursTaken,
            theirsTaken: theirsTaken,
            oursAction: oursChanged ? action(taken: oursTaken, otherTaken: theirsTaken) : nil,
            theirsAction: theirsChanged ? action(taken: theirsTaken, otherTaken: oursTaken) : nil)
    }

    func lines(of column: Column) -> [String] {
        sideLines(of: column)?.map(\.text) ?? result
    }

    /// The rows of a side column; nil for the result.
    func sideLines(of column: Column) -> [SideLine]? {
        switch column {
        case .ours: ours
        case .result: nil
        case .theirs: theirs
        }
    }

    private static func append(_ rows: [(String, LineKind)], to side: inout [SideLine]) {
        var number = (side.last(where: { $0.number != nil })?.number ?? 0)
        for (text, kind) in rows {
            if kind != .removed { number += 1 }
            side.append(SideLine(text: text, kind: kind, number: kind == .removed ? nil : number))
        }
    }

    /// The base and a side's lines of one change as diff rows: lines both keep, and in each run of differences the removed base lines before the added ones.
    static func diff(from base: [String], to side: [String]) -> [(String, LineKind)] {
        let difference = side.difference(from: base)
        var removals = Set<Int>()
        var insertions = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removals.insert(offset)
            case .insert(let offset, _, _): insertions.insert(offset)
            }
        }
        var rows: [(String, LineKind)] = []
        var removed: [String] = []
        var added: [String] = []
        func flush() {
            rows += removed.map { ($0, .removed) } + added.map { ($0, .added) }
            removed = []
            added = []
        }
        var i = 0
        var j = 0
        while i < base.count || j < side.count {
            if removals.contains(i) {
                removed.append(base[i])
                i += 1
            } else if insertions.contains(j) {
                added.append(side[j])
                j += 1
            } else {
                flush()
                rows.append((base[i], .context))
                i += 1
                j += 1
            }
        }
        flush()
        return rows
    }

    /// The position in `target` that matches `line` (fractional) in `source`: inside a region the lines map proportionally, so a change of three lines on one side and one in the result scroll past together.
    func map(_ line: CGFloat, from source: Column, to target: Column) -> CGFloat {
        guard source != target else { return line }
        func value(_ anchor: (ours: Int, result: Int, theirs: Int), _ column: Column) -> CGFloat {
            switch column {
            case .ours: CGFloat(anchor.ours)
            case .result: CGFloat(anchor.result)
            case .theirs: CGFloat(anchor.theirs)
            }
        }
        for (start, end) in zip(anchors, anchors.dropFirst()) {
            let from = value(start, source)
            let to = value(end, source)
            guard line < to else { continue }
            let fraction = to > from ? max((line - from) / (to - from), 0) : 0
            return value(start, target) + fraction * (value(end, target) - value(start, target))
        }
        // Past the last line, both scroll on line by line.
        let last = anchors[anchors.count - 1]
        return value(last, target) + line - value(last, source)
    }
}
