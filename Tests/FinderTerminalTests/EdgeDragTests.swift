import CoreGraphics
import Testing
@testable import FinderTerminal

@Test func aSlowDragTracksInWholePoints() {
    var edge = EdgeDrag()
    var extent: CGFloat = 300
    var steps: [CGFloat] = []
    for _ in 0..<10 {
        edge.add(0.3)
        if let next = edge.extent(from: extent, atLeast: 120, atMost: 900) { extent = next; steps.append(next) }
    }
    #expect(extent == 303)
    #expect(steps == [301, 302, 303])
}

@Test func aFractionLeftOverIsNotMovement() {
    var edge = EdgeDrag()
    edge.add(0.3)
    #expect(edge.moved)
    #expect(edge.extent(from: 300, atLeast: 120, atMost: 900) == nil)
    #expect(!edge.moved)
    #expect(edge.extent(from: 300, atLeast: 120, atMost: 900) == nil)
}

@Test func theEdgeMeetsTheMouseAgainAfterALimit() {
    var edge = EdgeDrag()
    edge.add(-400)                                     // the mouse goes 220 past the smallest extent
    #expect(edge.extent(from: 300, atLeast: 120, atMost: 900) == 120)
    edge.add(219)
    #expect(edge.extent(from: 120, atLeast: 120, atMost: 900) == nil)
    edge.add(11)
    #expect(edge.extent(from: 120, atLeast: 120, atMost: 900) == 130)
}

@Test func aNewDragOwesNothing() {
    var edge = EdgeDrag()
    edge.add(-400)
    _ = edge.extent(from: 300, atLeast: 120, atMost: 900)
    edge = EdgeDrag()
    edge.add(10)
    #expect(edge.extent(from: 120, atLeast: 120, atMost: 900) == 130)
}

@Test func aWindowWithNothingToGiveMovesNothing() {
    var edge = EdgeDrag()
    edge.add(50)
    #expect(edge.extent(from: 200, atLeast: 120, atMost: 200) == nil)
    edge.add(-60)
    #expect(edge.extent(from: 200, atLeast: 120, atMost: 200) == 190)
}
