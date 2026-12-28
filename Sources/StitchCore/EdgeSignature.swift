import Foundation

/// A video frame shrunk to a small RGB grid: enough to tell scenes apart, small enough to compare thousands per millisecond.
public struct FrameGrid: Sendable {
    public static let width = 40, height = 30
    public static let count = width * height * 3
    public let rgb: [UInt8]

    public init(rgb: [UInt8]) {
        precondition(rgb.count == Self.count)
        self.rgb = rgb
    }

    /// Mean absolute difference per channel, 0...255.
    public func distance(to other: FrameGrid) -> Float {
        rgb.withUnsafeBufferPointer { a in
            other.rgb.withUnsafeBufferPointer { b in
                var sum: Int32 = 0
                for i in 0..<Self.count { sum &+= abs(Int32(a[i]) &- Int32(b[i])) }
                return Float(sum) / Float(Self.count)
            }
        }
    }

    /// Standard deviation of brightness. Near zero for black or blank frames, which match each other and prove nothing.
    var detail: Float {
        var sum: Float = 0, squares: Float = 0
        let n = Float(Self.width * Self.height)
        for i in stride(from: 0, to: Self.count, by: 3) {
            let luma = 0.299 * Float(rgb[i]) + 0.587 * Float(rgb[i + 1]) + 0.114 * Float(rgb[i + 2])
            sum += luma
            squares += luma * luma
        }
        return max(0, squares / n - (sum / n) * (sum / n)).squareRoot()
    }

    /// Colour histogram: which colours are present, ignoring where they are.
    var histogram: [Float] {
        var bins = [Float](repeating: 0, count: 512)
        let share = 1 / Float(Self.width * Self.height)
        for i in stride(from: 0, to: Self.count, by: 3) {
            bins[Int(rgb[i] >> 5) << 6 | Int(rgb[i + 1] >> 5) << 3 | Int(rgb[i + 2] >> 5)] += share
        }
        return bins
    }
}

/// What the matcher knows about a clip: the frames at each end.
public struct EdgeSignature: Sendable {
    public let head: [FrameGrid]
    public let tail: [FrameGrid]
    public let frameDuration: Double
    public let duration: Double
    /// Typical change between neighbouring frames near each end.
    let headMotion: Float, tailMotion: Float
    let headDetail: Float, tailDetail: Float
    let headHistogram: [Float], tailHistogram: [Float]

    public init(head: [FrameGrid], tail: [FrameGrid], frameDuration: Double, duration: Double) {
        precondition(!head.isEmpty && !tail.isEmpty)
        self.head = head
        self.tail = tail
        self.frameDuration = frameDuration
        self.duration = duration
        headMotion = Self.motion(head.prefix(6))
        tailMotion = Self.motion(tail.suffix(6))
        headDetail = head[0].detail
        tailDetail = tail[tail.count - 1].detail
        headHistogram = head[0].histogram
        tailHistogram = tail[tail.count - 1].histogram
    }

    private static func motion(_ frames: ArraySlice<FrameGrid>) -> Float {
        guard frames.count > 1 else { return 0 }
        // The maximum, because the step across the cut can be as large as any step beside it.
        return zip(frames, frames.dropFirst()).map { $0.distance(to: $1) }.max() ?? 0
    }
}
