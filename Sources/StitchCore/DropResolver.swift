import CoreGraphics
import Foundation

/// Works out where a drag would land from the on-screen frames. Pure geometry, so it can be tested without a window.
public struct DropResolver {
    public struct Card: Equatable {
        public let group: UUID
        public let frame: CGRect
        public let tiles: [CGRect]

        public init(group: UUID, frame: CGRect, tiles: [CGRect]) {
            self.group = group
            self.frame = frame
            self.tiles = tiles
        }
    }

    /// In sequence order.
    public let cards: [Card]

    public init(cards: [Card]) { self.cards = cards }

    /// Over a card, a clip joins that group. Anywhere else, it becomes its own group in the nearest gap.
    public func targetForClip(at point: CGPoint) -> DropTarget? {
        // The card's rim belongs to the gap, which makes the gaps easier to hit.
        if let card = cards.first(where: { $0.frame.insetBy(dx: 7, dy: 3).contains(point) }), let nearest = Self.nearest(card.tiles, to: point) {
            return .intoGroup(card.group, index: point.x < card.tiles[nearest].midX ? nearest : nearest + 1)
        }
        return gap(at: point).map { .betweenGroups($0) }
    }

    public func targetForGroup(at point: CGPoint) -> DropTarget? {
        gap(at: point).map { .betweenGroups($0) }
    }

    private func gap(at point: CGPoint) -> Int? {
        guard let i = Self.nearest(cards.map(\.frame), to: point) else { return nil }
        let frame = cards[i].frame
        let sharesRow = cards.indices.contains { $0 != i && cards[$0].frame.minY < frame.maxY && cards[$0].frame.maxY > frame.minY }
        // Beside other cards, left or right decides. A card alone on its row also accepts above and below.
        if !sharesRow && (point.y < frame.minY || point.y > frame.maxY) { return point.y < frame.midY ? i : i + 1 }
        return point.x < frame.midX ? i : i + 1
    }

    private static func nearest(_ rects: [CGRect], to point: CGPoint) -> Int? {
        rects.indices.min { score(rects[$0], point) < score(rects[$1], point) }
    }

    /// Distance to the rectangle, with vertical distance weighted so that the row under the pointer wins.
    private static func score(_ rect: CGRect, _ point: CGPoint) -> CGFloat {
        let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
        let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
        return dx + dy * 8
    }
}
