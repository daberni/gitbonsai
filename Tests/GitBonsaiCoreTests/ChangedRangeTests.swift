import Foundation
import GitEngine
import Testing
@testable import GitBonsaiCore

struct ChangedRangeTests {
    /// Two lines replaced by three, a line added and two removed.
    private let ranges = ChangedRange.ranges(in: Array(" --+++ + --").map { DiffLine(kind: $0 == "-" ? .removed : $0 == "+" ? .added : .context, text: "", oldNumber: nil, newNumber: nil) })

    @Test func rangesPairRemovedLinesWithTheAddedOnesBelowThem() {
        #expect(ranges == [ChangedRange(removed: 1..<3, added: 3..<6), ChangedRange(removed: 7..<7, added: 7..<8), ChangedRange(removed: 9..<11, added: 11..<11)])
    }

    @Test func aLineHasTheOneAtItsPlaceOpposite() {
        #expect(ChangedRange.opposite(of: [1], in: ranges) == [3])
        #expect(ChangedRange.opposite(of: [3], in: ranges) == [1])
        #expect(ChangedRange.opposite(of: [4], in: ranges) == [2])
    }

    @Test func theLastLineOfTheShorterSideStandsForTheLinesTheOtherHasMore() {
        #expect(ChangedRange.opposite(of: [2], in: ranges) == [4, 5])
        #expect(ChangedRange.opposite(of: [1, 2], in: ranges) == [3, 4, 5])
        #expect(ChangedRange.opposite(of: [5], in: ranges).isEmpty)
    }

    @Test func linesWithoutCounterpartHaveNothingOpposite() {
        #expect(ChangedRange.opposite(of: [0, 6, 7, 8, 9, 10], in: ranges).isEmpty)
    }
}
