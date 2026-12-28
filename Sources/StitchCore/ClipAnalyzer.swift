import AVFoundation
import CoreImage

public struct AnalyzedClip: Sendable {
    public let clip: Clip
    public let signature: EdgeSignature
    /// The exact first and last frames, scaled down for display.
    public let firstFrame: CGImage
    public let lastFrame: CGImage
}

public struct UnreadableClip: Error, Sendable, Identifiable {
    public var id: String { url.path }
    public let url: URL
    public let reason: String
}

public enum ClipAnalyzer {
    /// How much of each end to look at. Overlaps longer than this are not detected.
    static let edgeSeconds = 2.0
    static let maxEdgeFrames = 120
    private static let imageContext = CIContext(options: [.cacheIntermediates: false])

    /// Reads all files, a few at a time. Results come back in the order of `urls`.
    public static func analyze(
        _ urls: [URL], progress: @Sendable @escaping (Int) -> Void = { _ in }
    ) async -> (clips: [AnalyzedClip], unreadable: [UnreadableClip]) {
        var results = [Result<AnalyzedClip, UnreadableClip>?](repeating: nil, count: urls.count)
        await withTaskGroup(of: (Int, Result<AnalyzedClip, UnreadableClip>).self) { group in
            var next = 0
            func addNext() {
                guard next < urls.count, !Task.isCancelled else { return }
                let i = next
                next += 1
                group.addTask {
                    do { return (i, .success(try await analyze(urls[i]))) }
                    catch let error as UnreadableClip { return (i, .failure(error)) }
                    catch { return (i, .failure(UnreadableClip(url: urls[i], reason: error.localizedDescription))) }
                }
            }
            for _ in 0..<min(8, ProcessInfo.processInfo.activeProcessorCount) { addNext() }
            var done = 0
            for await (i, result) in group {
                results[i] = result
                done += 1
                progress(done)
                addNext()
            }
        }
        var clips: [AnalyzedClip] = [], unreadable: [UnreadableClip] = []
        for case let result? in results {
            switch result {
            case .success(let clip): clips.append(clip)
            case .failure(let error): unreadable.append(error)
            }
        }
        return (clips, unreadable)
    }

    public static func analyze(_ url: URL) async throws -> AnalyzedClip {
        let source = try await SourceAsset.load(url)
        let track = source.video, range = source.videoRange
        let (naturalSize, transform, fps, bitrate, formats) = try await track.load(
            .naturalSize, .preferredTransform, .nominalFrameRate, .estimatedDataRate, .formatDescriptions)
        let displayed = CGRect(origin: .zero, size: naturalSize).applying(transform)
        let duration = range.duration.seconds

        let head: Edge, tail: Edge
        if duration <= edgeSeconds * 3 {
            let all = try readFrames(source.asset, track, nil)
            head = all.keeping(all.frames.prefix(maxEdgeFrames).filter { $0.time < range.start.seconds + edgeSeconds })
            tail = all.keeping(all.frames.suffix(maxEdgeFrames).filter { $0.time > range.end.seconds - edgeSeconds })
        } else {
            let edge = CMTime(seconds: edgeSeconds, preferredTimescale: 90_000)
            let start = try readFrames(source.asset, track, CMTimeRange(start: range.start, duration: edge))
            let end = try readFrames(source.asset, track, CMTimeRange(start: range.end - edge, end: .positiveInfinity))
            head = start.keeping(start.frames.prefix(maxEdgeFrames))
            tail = end.keeping(end.frames.suffix(maxEdgeFrames))
        }
        guard !head.frames.isEmpty, !tail.frames.isEmpty, let first = head.first, let last = tail.last else {
            throw UnreadableClip(url: url, reason: "No video frames could be decoded.")
        }

        let rate = fps > 0 ? Double(fps) : 30
        let clip = Clip(
            url: url, duration: duration,
            size: CGSize(width: abs(displayed.width).rounded(), height: abs(displayed.height).rounded()),
            fps: rate, videoBitrate: Double(bitrate),
            codec: formats.first.map { fourCC($0.mediaSubType.rawValue) } ?? "?", hasAudio: source.audio != nil)
        let signature = EdgeSignature(
            head: head.frames.map(\.grid), tail: tail.frames.map(\.grid), frameDuration: 1 / rate, duration: duration)
        guard let firstImage = thumbnail(first, transform), let lastImage = thumbnail(last, transform) else {
            throw UnreadableClip(url: url, reason: "Its frames could not be turned into thumbnails.")
        }
        return AnalyzedClip(clip: clip, signature: signature, firstFrame: firstImage, lastFrame: lastImage)
    }

    // MARK: Frames

    private struct Frame {
        let time: Double
        let grid: FrameGrid
    }

    /// Decoded frames as grids. Only the outermost two stay at full size, because decoded HD frames are large.
    private struct Edge {
        var frames: [Frame] = []
        var first: CVPixelBuffer?
        var last: CVPixelBuffer?

        func keeping<S: Sequence>(_ subset: S) -> Edge where S.Element == Frame {
            Edge(frames: Array(subset), first: first, last: last)
        }
    }

    private static func readFrames(_ asset: AVAsset, _ track: AVAssetTrack, _ range: CMTimeRange?) throws -> Edge {
        let reader = try AVAssetReader(asset: asset)
        if let range { reader.timeRange = range }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        guard reader.canAdd(output) else { throw CocoaError(.fileReadCorruptFile) }
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        var edge = Edge()
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            edge.frames.append(Frame(time: CMSampleBufferGetPresentationTimeStamp(sample).seconds, grid: grid(buffer)))
            if edge.first == nil { edge.first = buffer }
            edge.last = buffer
        }
        // A damaged file can fail part-way; what was decoded before that is still usable.
        if edge.frames.isEmpty, let error = reader.error { throw error }
        return edge
    }

    /// Averages the frame down to the grid, sampling at most 8×8 pixels per cell so HD costs no more than SD.
    private static func grid(_ buffer: CVPixelBuffer) -> FrameGrid {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        let pixels = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        let gw = FrameGrid.width, gh = FrameGrid.height
        var rgb = [UInt8](repeating: 0, count: FrameGrid.count)
        for gy in 0..<gh {
            let y0 = gy * height / gh, y1 = max(y0 + 1, (gy + 1) * height / gh), dy = max(1, (y1 - y0) / 8)
            for gx in 0..<gw {
                let x0 = gx * width / gw, x1 = max(x0 + 1, (gx + 1) * width / gw), dx = max(1, (x1 - x0) / 8)
                var r = 0, g = 0, b = 0, n = 0
                var y = y0
                while y < y1 {
                    let row = pixels + y * stride
                    var x = x0
                    while x < x1 {
                        b += Int(row[x * 4]); g += Int(row[x * 4 + 1]); r += Int(row[x * 4 + 2]); n += 1
                        x += dx
                    }
                    y += dy
                }
                let cell = (gy * gw + gx) * 3
                rgb[cell] = UInt8(r / n); rgb[cell + 1] = UInt8(g / n); rgb[cell + 2] = UInt8(b / n)
            }
        }
        return FrameGrid(rgb: rgb)
    }

    private static func thumbnail(_ buffer: CVPixelBuffer, _ transform: CGAffineTransform) -> CGImage? {
        var image = CIImage(cvPixelBuffer: buffer)
        switch (atan2(transform.b, transform.a) * 180 / .pi).rounded() {
        case 90: image = image.oriented(.right)
        case -90: image = image.oriented(.left)
        case 180, -180: image = image.oriented(.down)
        default: break
        }
        let scale = min(1, 480 / max(image.extent.width, image.extent.height))
        image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        return imageContext.createCGImage(image, from: image.extent.integral)
    }

    private static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: code >> $0) }
        let text = String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? "?"
        return ["mp1v": "MPEG-1", "mp2v": "MPEG-2", "mp4v": "MPEG-4", "avc1": "H.264", "hvc1": "HEVC", "hev1": "HEVC"][text] ?? text
    }
}

/// A source file opened for reading, with the parts needed to place it on a timeline.
struct SourceAsset: @unchecked Sendable {
    let asset: AVURLAsset
    let video: AVAssetTrack
    let audio: AVAssetTrack?
    let videoRange: CMTimeRange
    let audioRange: CMTimeRange

    static func load(_ url: URL) async throws -> SourceAsset {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        let video: AVAssetTrack?
        do { video = try await asset.loadTracks(withMediaType: .video).first }
        catch { throw UnreadableClip(url: url, reason: "macOS can’t decode this format.") }
        guard let video else { throw UnreadableClip(url: url, reason: "There is no video that macOS can decode in this file.") }
        let audio = try await asset.loadTracks(withMediaType: .audio).first
        return SourceAsset(
            asset: asset, video: video, audio: audio,
            videoRange: try await video.load(.timeRange),
            audioRange: try await audio?.load(.timeRange) ?? .zero)
    }
}
