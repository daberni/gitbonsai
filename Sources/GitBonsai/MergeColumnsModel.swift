import GitBonsaiCore
import Foundation
import GitEngine

/// What the merge window shows: ours, the result and theirs as their own files, without padding, and for each change the lines it covers in every column, its colour and the button beside each side.
/// The result is the file as it will be written, with the base standing in for an open conflict, so it can be edited as it is.
struct MergeColumnsModel {
    enum Column: CaseIterable { case ours, result, theirs }

    /// How a change is coloured in one column and on the connector band to the result.
    enum Tint: Equatable {
        case ours
        case theirs
        /// An open conflict.
        case conflict
        /// Both sides, the word merge or typed lines.
        case mixed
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

    private(set) var ours: [String] = []
    private(set) var result: [String] = []
    private(set) var theirs: [String] = []
    private(set) var changes: [Change] = []
    /// Line positions that belong together in all three columns, at the start and end of every region; scrolling maps between them.
    private(set) var anchors: [(ours: Int, result: Int, theirs: Int)] = [(0, 0, 0)]

    init(_ resolution: MergeResolution) {
        var segments = resolution.segments.makeIterator()
        for region in resolution.document.regions {
            guard let segment = segments.next() else { break }
            switch region {
            case .same(let lines):
                ours += lines
                theirs += lines
                result += segment.lines
            case .change(let change):
                guard case .change(let index) = segment.kind else { continue }
                let oursRange = ours.count..<(ours.count + change.ours.count)
                let theirsRange = theirs.count..<(theirs.count + change.theirs.count)
                let resultRange = result.count..<(result.count + segment.lines.count)
                ours += change.ours
                theirs += change.theirs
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
        } else if state.merged != nil || state.taken.count > 1 {
            .mixed
        } else if state.taken == [.ours] {
            .ours
        } else if state.taken == [.theirs] {
            .theirs
        } else {
            nil
        }
        return Change(
            index: index,
            isConflict: isConflict,
            ours: ours,
            result: result,
            theirs: theirs,
            oursTint: oursChanged ? (isOpen ? .conflict : .ours) : nil,
            theirsTint: change.theirs != change.base || isConflict ? (isOpen ? .conflict : .theirs) : nil,
            resultTint: resultTint,
            oursTaken: oursTaken,
            theirsTaken: theirsTaken,
            oursAction: oursChanged ? action(taken: oursTaken, otherTaken: theirsTaken) : nil,
            theirsAction: theirsChanged ? action(taken: theirsTaken, otherTaken: oursTaken) : nil)
    }

    func lines(of column: Column) -> [String] {
        switch column {
        case .ours: ours
        case .result: result
        case .theirs: theirs
        }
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
