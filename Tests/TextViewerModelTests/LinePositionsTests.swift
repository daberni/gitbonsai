import Foundation
import Testing
@testable import TextViewerModel

struct LinePositionsTests {
    @Test func linesOfOneRowStandAtMultiplesOfTheRowHeight() {
        let positions = LinePositions(lineCount: 3, rowHeight: 20)
        #expect(positions.height == 60)
        #expect((0...4).map(positions.y(ofLine:)) == [0, 20, 40, 60, 60])
        #expect(positions.line(at: -5) == 0)
        #expect(positions.line(at: 39.9) == 1)
        #expect(positions.line(at: 40) == 2)
        #expect(positions.line(at: 500) == 2)
        #expect(positions == LinePositions(lineCount: 3, rowHeight: 20))
    }

    @Test func aWrappedLineMovesTheLinesBelowIt() {
        let positions = LinePositions(rowCounts: [1, 3, 1, 2], rowHeight: 20, wrapWidth: 100)
        #expect(positions.height == 140)
        #expect((0...4).map(positions.y(ofLine:)) == [0, 20, 80, 100, 140])
        #expect((0..<4).map(positions.height(ofLine:)) == [20, 60, 20, 40])
        #expect([0, 19, 20, 79, 80, 99, 100, 139, 140].map { positions.line(at: $0) } == [0, 0, 1, 1, 2, 2, 3, 3, 3])
    }

    @Test func noLinesTakeNoRoom() {
        for positions in [LinePositions(lineCount: 0, rowHeight: 20), LinePositions(rowCounts: [], rowHeight: 20, wrapWidth: 100)] {
            #expect(positions.height == 0)
            #expect(positions.line(at: 10) == 0)
            #expect(positions.y(of: positions.place(at: 7)) == 7)
        }
    }

    @Test func aPlaceStaysInItsLineWhenTheRowsChange() {
        let narrow = LinePositions(rowCounts: [4, 4, 1], rowHeight: 20, wrapWidth: 100)
        let wide = LinePositions(rowCounts: [2, 2, 1], rowHeight: 20, wrapWidth: 100)
        #expect(wide.y(of: narrow.place(at: 80)) == 40, "the top of the second line")
        #expect(wide.y(of: narrow.place(at: 120)) == 60, "halfway down the second line")
        #expect(wide.y(of: narrow.place(at: -12)) == -12, "above the text")
        #expect(wide.y(of: narrow.place(at: 190)) == 110, "below the text")
        for y in stride(from: CGFloat(-10), to: 200, by: 7) { #expect(abs(narrow.y(of: narrow.place(at: y)) - y) < 0.001) }
    }
}
