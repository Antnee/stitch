import AVFoundation

/// Clips laid end to end, ready to play or render. Refers to the original files; nothing is copied or converted.
public struct Timeline: @unchecked Sendable {
    public struct Segment: Sendable, Equatable {
        public let clip: String
        public let start: Double
        public let end: Double
    }

    public let composition: AVComposition
    public let videoComposition: AVVideoComposition
    public let segments: [Segment]
    public let renderSize: CGSize
    public let frameDuration: CMTime
    /// True when clips differ in size, rotation or frame rate and have to be fitted to one picture format.
    public let needsFitting: Bool
    public var duration: Double { segments.last?.end ?? 0 }

    public func segment(at time: Double) -> Segment? {
        segments.last { $0.start <= time + 0.001 } ?? segments.first
    }
}

public enum TimelineError: LocalizedError {
    case empty
    public var errorDescription: String? { "There are no clips to play." }
}

public actor TimelineBuilder {
    private var sources: [URL: SourceAsset] = [:]

    public init() {}

    /// - Parameter overlap: repeated frames to skip at the start of the second clip when it follows the first.
    public func build(_ clips: [Clip], overlap: @Sendable (Clip, Clip) -> Int = { _, _ in 0 }) async throws -> Timeline {
        guard !clips.isEmpty else { throw TimelineError.empty }
        let composition = AVMutableComposition()
        let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)!
        let audio = clips.contains(where: \.hasAudio)
            ? composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) : nil

        let renderSize = Self.commonSize(clips)
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: video)
        var segments: [Timeline.Segment] = []
        var cursor = CMTime.zero
        let frameRates = clips.map(\.fps)
        var needsFitting = frameRates.max()! - frameRates.min()! > 0.02

        for (i, clip) in clips.enumerated() {
            let source = try await source(clip.url)
            var range = source.videoRange
            if i > 0 {
                let repeated = CMTime(seconds: Double(overlap(clips[i - 1], clip)) / clip.fps, preferredTimescale: 90_000)
                if repeated > .zero && repeated < range.duration {
                    range = CMTimeRange(start: range.start + repeated, end: range.end)
                }
            }
            try video.insertTimeRange(range, of: source.video, at: cursor)
            if let audio, let sourceAudio = source.audio {
                // Audio is often slightly longer or shorter than the picture. Follow the picture, so sync never drifts.
                let shared = range.intersection(source.audioRange)
                if shared.duration > .zero {
                    try audio.insertTimeRange(shared, of: sourceAudio, at: cursor + (shared.start - range.start))
                }
            }
            let (natural, transform) = try await source.video.load(.naturalSize, .preferredTransform)
            layer.setTransform(Self.fit(natural, transform, into: renderSize), at: cursor)
            if natural != renderSize || !transform.isIdentity { needsFitting = true }
            let end = cursor + range.duration
            segments.append(.init(clip: clip.id, start: cursor.seconds, end: end.seconds))
            cursor = end
        }

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: cursor)
        instruction.layerInstructions = [layer]
        let videoComposition = AVMutableVideoComposition()
        videoComposition.instructions = [instruction]
        videoComposition.renderSize = renderSize
        videoComposition.frameDuration = Self.commonFrameDuration(clips)
        return Timeline(
            composition: composition, videoComposition: videoComposition, segments: segments,
            renderSize: renderSize, frameDuration: videoComposition.frameDuration, needsFitting: needsFitting)
    }

    private func source(_ url: URL) async throws -> SourceAsset {
        if let cached = sources[url] { return cached }
        let loaded = try await SourceAsset.load(url)
        sources[url] = loaded
        return loaded
    }

    // MARK: Choosing the output format

    /// The size that covers the most running time. Clips of another size are fitted inside it with black bars.
    public static func commonSize(_ clips: [Clip]) -> CGSize {
        let size = mostCommon(clips, by: { "\(Int($0.size.width))x\(Int($0.size.height))" })?.size ?? CGSize(width: 640, height: 480)
        // Encoders need even dimensions.
        return CGSize(width: max(2, (size.width / 2).rounded() * 2), height: max(2, (size.height / 2).rounded() * 2))
    }

    public static func commonFrameDuration(_ clips: [Clip]) -> CMTime {
        let standard: [CMTime] = [
            CMTime(value: 1001, timescale: 24000), CMTime(value: 1, timescale: 24), CMTime(value: 1, timescale: 25),
            CMTime(value: 1001, timescale: 30000), CMTime(value: 1, timescale: 30), CMTime(value: 1, timescale: 50),
            CMTime(value: 1001, timescale: 60000), CMTime(value: 1, timescale: 60),
        ]
        let fps = mostCommon(clips, by: { String(format: "%.2f", $0.fps) })?.fps ?? 30
        if let match = standard.min(by: { abs(1 / $0.seconds - fps) < abs(1 / $1.seconds - fps) }), abs(1 / match.seconds - fps) < 0.02 {
            return match
        }
        return CMTime(seconds: 1 / min(max(fps, 1), 120), preferredTimescale: 90_000)
    }

    private static func mostCommon(_ clips: [Clip], by key: (Clip) -> String) -> Clip? {
        let groups = Dictionary(grouping: clips, by: key)
        let best = groups.max { a, b in
            let (x, y) = (a.value.reduce(0) { $0 + $1.duration }, b.value.reduce(0) { $0 + $1.duration })
            return x == y ? a.key < b.key : x < y
        }
        return best?.value.first
    }

    private static func fit(_ natural: CGSize, _ transform: CGAffineTransform, into canvas: CGSize) -> CGAffineTransform {
        let box = CGRect(origin: .zero, size: natural).applying(transform)
        guard box.width > 0, box.height > 0 else { return transform }
        let scale = min(canvas.width / box.width, canvas.height / box.height)
        return transform
            .concatenating(CGAffineTransform(translationX: -box.minX, y: -box.minY))
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
            .concatenating(CGAffineTransform(
                translationX: (canvas.width - box.width * scale) / 2, y: (canvas.height - box.height * scale) / 2))
    }
}
