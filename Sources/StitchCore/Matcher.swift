import Foundation

/// How well one clip's end leads into another clip's start.
public struct Join: Sendable, Equatable {
    /// Picture difference across the cut (0...255). A true continuation is about as big as normal frame-to-frame motion.
    public let distance: Float
    /// Colour difference across the cut (0...2). Low means "same scene", even if the picture has moved on.
    public let look: Float
    /// Frames at the start of the second clip that repeat the end of the first.
    public let overlapFrames: Int
    /// True when the evidence is good enough to join the clips automatically.
    public let isConfident: Bool
}

public struct Suggestion: Sendable, Identifiable, Equatable {
    public var id: String { clip }
    public let clip: String
    public let join: Join
}

/// Compares every clip's end with every other clip's start.
public struct MatchResult: Sendable {
    public let ids: [String]
    /// Clip → the original it appears to be a copy of.
    public let duplicates: [String: String]
    /// Chains of confidently linked clips, plus every remaining clip on its own, ordered by the first clip's filename.
    public let chunks: [[String]]

    private let index: [String: Int]
    private let joins: [Join]   // row = clip that ends, column = clip that starts

    public func join(from a: String, to b: String) -> Join? {
        guard let i = index[a], let j = index[b], i != j else { return nil }
        return joins[i * ids.count + j]
    }

    /// Clips that look like the same scene, best first. Hints for a person to judge, never joined automatically.
    public func suggestions(after clip: String, limit: Int = 4) -> [Suggestion] {
        rank(ids.compactMap { other in join(from: clip, to: other).map { Suggestion(clip: other, join: $0) } }, limit)
    }

    public func suggestions(before clip: String, limit: Int = 4) -> [Suggestion] {
        rank(ids.compactMap { other in join(from: other, to: clip).map { Suggestion(clip: other, join: $0) } }, limit)
    }

    private func rank(_ all: [Suggestion], _ limit: Int) -> [Suggestion] {
        let plausible = all.filter { $0.join.isConfident || $0.join.look < 0.6 }
        return Array(plausible.sorted { Self.score($0.join) < Self.score($1.join) }.prefix(limit))
    }

    private static func score(_ join: Join) -> Float {
        join.isConfident ? -1 : join.look + join.distance / 100
    }

    // MARK: Matching

    /// - Parameter clips: in the order they should appear when nothing links them.
    public static func match(_ clips: [(id: String, signature: EdgeSignature)]) -> MatchResult {
        let n = clips.count
        let ids = clips.map(\.id)
        let signatures = clips.map(\.signature)

        var duplicateOf = [Int?](repeating: nil, count: n)
        for j in 0..<n {
            duplicateOf[j] = (0..<j).first { duplicateOf[$0] == nil && isCopy(signatures[$0], signatures[j]) }
        }

        var raw = [Raw](repeating: Raw(), count: n * n)
        raw.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let cells = buffer
            DispatchQueue.concurrentPerform(iterations: n) { i in
                for j in 0..<n where i != j { cells[i * n + j] = compare(signatures[i], signatures[j]) }
            }
        }

        // The best rival in the same row or column. A real continuation stands out from every alternative;
        // in a static shot where everything looks alike, nothing does, so nothing is joined.
        func rival(_ i: Int, _ j: Int) -> Float {
            var best = Float.infinity
            for k in 0..<n where duplicateOf[k] == nil {
                if k != i && k != j {
                    best = min(best, raw[i * n + k].distance, raw[k * n + j].distance)
                }
            }
            return best
        }

        var joins: [Join] = []
        joins.reserveCapacity(n * n)
        var links: [(from: Int, to: Int, distance: Float)] = []
        for i in 0..<n {
            for j in 0..<n {
                let cell = raw[i * n + j]
                var confident = i != j && cell.plausible && duplicateOf[i] == nil && duplicateOf[j] == nil
                if confident { confident = (cell.distance + 0.5) * 1.5 < rival(i, j) }
                if confident { links.append((i, j, cell.distance)) }
                joins.append(Join(distance: cell.distance, look: cell.look, overlapFrames: confident ? cell.overlap : 0, isConfident: confident))
            }
        }

        // Build chains from the strongest link down, never giving a clip two neighbours on one side or closing a loop.
        var next = [Int?](repeating: nil, count: n), previous = next
        for link in links.sorted(by: { $0.distance < $1.distance }) {
            guard next[link.from] == nil, previous[link.to] == nil else { continue }
            var end = link.to
            while let step = next[end] { end = step }
            guard end != link.from else { continue }
            next[link.from] = link.to
            previous[link.to] = link.from
        }

        var chunks: [[String]] = []
        for start in 0..<n where previous[start] == nil {
            var chain = [start]
            while let step = next[chain[chain.count - 1]] { chain.append(step) }
            chunks.append(chain.map { ids[$0] })
        }

        var duplicates: [String: String] = [:]
        for (j, original) in duplicateOf.enumerated() { if let original { duplicates[ids[j]] = ids[original] } }
        return MatchResult(
            ids: ids, duplicates: duplicates, chunks: chunks,
            index: Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) }), joins: joins
        )
    }

    private struct Raw {
        var distance: Float = .infinity
        var look: Float = 2
        var overlap = 0
        var plausible = false
    }

    private static func compare(_ a: EdgeSignature, _ b: EdgeSignature) -> Raw {
        var result = Raw()
        let direct = a.tail[a.tail.count - 1].distance(to: b.head[0])
        result.distance = direct
        // Two black frames look identical but say nothing about the scene, so they don't count as alike.
        let hasDetail = min(a.tailDetail, b.headDetail) > 8
        if hasDetail { result.look = zip(a.tailHistogram, b.headHistogram).reduce(0) { $0 + abs($1.0 - $1.1) } }

        let motion = max(a.tailMotion, b.headMotion)
        result.plausible = hasDetail && direct < min(25, 3 + 2 * motion)

        // Some splitters repeat footage, so the second clip starts a little before the first one ends.
        // Slide the two edges over each other and look for a run of frames that is (nearly) identical.
        let longest = min(a.tail.count, b.head.count)
        if longest >= 3 {
            for overlap in 3...longest {
                let start = a.tail.count - overlap
                guard a.tail[start].distance(to: b.head[0]) < 6, b.head[0].detail > 8 else { continue }
                var total: Float = 0
                for k in 0..<overlap { total += a.tail[start + k].distance(to: b.head[k]) }
                let mean = total / Float(overlap)
                if mean < 5, mean < result.distance * 0.5 {
                    result.distance = mean
                    result.overlap = overlap
                    result.plausible = true
                }
            }
        }
        return result
    }

    private static func isCopy(_ a: EdgeSignature, _ b: EdgeSignature) -> Bool {
        guard abs(a.duration - b.duration) < 0.25, a.headDetail > 8 || a.tailDetail > 8 else { return false }
        func mean(_ x: [FrameGrid], _ y: [FrameGrid]) -> Float {
            let pairs = zip(x, y).map { $0.distance(to: $1) }
            return pairs.reduce(0, +) / Float(pairs.count)
        }
        let limit: Float = 2
        guard a.head[0].distance(to: b.head[0]) < 2 * limit else { return false }
        return mean(a.head, b.head) < limit && mean(a.tail.reversed(), b.tail.reversed()) < limit
    }
}
