import CoreGraphics
import Foundation
import Testing
@testable import StitchCore

@Suite struct ArrangementTests {
    func make(_ groups: [String]) -> Arrangement { Arrangement(chunks: groups.map { $0.map(String.init) }) }
    func text(_ a: Arrangement) -> [String] { a.groups.map { $0.clips.joined() } }

    @Test func reordersWithinGroup() {
        var a = make(["ABCD"])
        let id = a.groups[0].id
        a.moveClip("A", to: .intoGroup(id, index: 3))
        #expect(text(a) == ["BCAD"])
        a.moveClip("D", to: .intoGroup(id, index: 0))
        #expect(text(a) == ["DBCA"])
        a.moveClip("B", to: .intoGroup(id, index: 1))
        a.moveClip("B", to: .intoGroup(id, index: 2))
        #expect(text(a) == ["DBCA"], "Dropping a clip on either side of itself changes nothing")
    }

    @Test func movesBetweenGroups() {
        var a = make(["AB", "C", "DE"])
        a.moveClip("C", to: .intoGroup(a.groups[2].id, index: 1))
        #expect(text(a) == ["AB", "DCE"], "The emptied group disappears")
        a.moveClip("B", to: .intoGroup(a.groups[1].id, index: 3))
        #expect(text(a) == ["A", "DCEB"])
    }

    @Test func pullsClipOutOfGroup() {
        var a = make(["ABC", "D"])
        a.moveClip("B", to: .betweenGroups(2))
        #expect(text(a) == ["AC", "D", "B"])
        a.moveClip("A", to: .betweenGroups(0))
        #expect(text(a) == ["A", "C", "D", "B"])
        let id = a.groups[0].id
        a.moveClip("A", to: .betweenGroups(4))
        #expect(text(a) == ["C", "D", "B", "A"])
        #expect(a.groups[3].id == id)
    }

    @Test func movesGroups() {
        var a = make(["A", "B", "C"])
        a.moveGroup(a.groups[0].id, to: 3)
        #expect(text(a) == ["B", "C", "A"])
        a.moveGroup(a.groups[2].id, to: 0)
        #expect(text(a) == ["A", "B", "C"])
        a.moveGroup(a.groups[1].id, to: 1)
        a.moveGroup(a.groups[1].id, to: 2)
        #expect(text(a) == ["A", "B", "C"])
    }

    @Test func joinsSplitsSeparatesRemoves() {
        var a = make(["AB", "C", "DE"])
        a.join(a.groups[2].id, a.groups[0].id)
        #expect(text(a) == ["C", "DEAB"])
        a.split(before: "A")
        #expect(text(a) == ["C", "DE", "AB"])
        a.separate(a.groups[1].id)
        a.remove("C")
        #expect(text(a) == ["D", "E", "AB"])
    }

    @Test func reconcilesWithFilesOnDisk() {
        let a = make(["AB", "C", "DE"]).reconciled(with: ["A", "D", "E", "F"])
        #expect(text(a) == ["A", "DE", "F"])
    }
}

@Suite struct DropResolverTests {
    // Row 1: a group of two tiles, then a single. Row 2: a single.
    let ids = [UUID(), UUID(), UUID()]
    var resolver: DropResolver {
        DropResolver(cards: [
            .init(group: ids[0], frame: CGRect(x: 0, y: 0, width: 220, height: 100),
                  tiles: [CGRect(x: 10, y: 20, width: 100, height: 70), CGRect(x: 110, y: 20, width: 100, height: 70)]),
            .init(group: ids[1], frame: CGRect(x: 244, y: 0, width: 120, height: 100), tiles: [CGRect(x: 254, y: 20, width: 100, height: 70)]),
            .init(group: ids[2], frame: CGRect(x: 0, y: 124, width: 120, height: 100), tiles: [CGRect(x: 10, y: 144, width: 100, height: 70)]),
        ])
    }

    @Test func clipOverCardJoinsIt() {
        #expect(resolver.targetForClip(at: CGPoint(x: 30, y: 50)) == .intoGroup(ids[0], index: 0))
        #expect(resolver.targetForClip(at: CGPoint(x: 100, y: 50)) == .intoGroup(ids[0], index: 1))
        #expect(resolver.targetForClip(at: CGPoint(x: 200, y: 50)) == .intoGroup(ids[0], index: 2))
        #expect(resolver.targetForClip(at: CGPoint(x: 340, y: 50)) == .intoGroup(ids[1], index: 1))
    }

    @Test func clipInGapStandsAlone() {
        #expect(resolver.targetForClip(at: CGPoint(x: 232, y: 50)) == .betweenGroups(1))
        #expect(resolver.targetForClip(at: CGPoint(x: 500, y: 50)) == .betweenGroups(2))
        #expect(resolver.targetForClip(at: CGPoint(x: 400, y: 180)) == .betweenGroups(3))
        #expect(resolver.targetForClip(at: CGPoint(x: 400, y: 900)) == .betweenGroups(3))
    }

    @Test func groupLandsBesideCards() {
        #expect(resolver.targetForGroup(at: CGPoint(x: 20, y: 50)) == .betweenGroups(0))
        #expect(resolver.targetForGroup(at: CGPoint(x: 180, y: 50)) == .betweenGroups(1))
        #expect(resolver.targetForGroup(at: CGPoint(x: 350, y: 50)) == .betweenGroups(2))
        #expect(resolver.targetForGroup(at: CGPoint(x: 10, y: 180)) == .betweenGroups(2))
    }
}
