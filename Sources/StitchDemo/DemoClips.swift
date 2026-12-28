import AVFoundation
import CoreGraphics

/// Synthetic footage with a known correct order, for tests and for trying the app without private videos.
public enum DemoClips {
    public struct Piece: Sendable {
        public let label: String
        public let file: String
        let scene: Int
        let frames: Range<Int>
    }

    public static let size = CGSize(width: 320, height: 240)
    static let fps = 30

    /// Labels are scene + position. Filenames are deliberately in the wrong order.
    public static let pieces: [Piece] = [
        // A: one continuous shot in four pieces.
        Piece(label: "A1", file: "07", scene: 0, frames: 0..<90),
        Piece(label: "A2", file: "02", scene: 0, frames: 90..<180),
        Piece(label: "A3", file: "11", scene: 0, frames: 180..<270),
        Piece(label: "A4", file: "05", scene: 0, frames: 270..<360),
        // B: each piece repeats the last 12 frames of the one before.
        Piece(label: "B1", file: "09", scene: 1, frames: 0..<90),
        Piece(label: "B2", file: "01", scene: 1, frames: 78..<168),
        Piece(label: "B3", file: "12", scene: 1, frames: 156..<246),
        // C: the middle piece is missing, so these must not be joined.
        Piece(label: "C1", file: "04", scene: 2, frames: 0..<90),
        Piece(label: "C3", file: "08", scene: 2, frames: 260..<350),
        // D fades to black and E fades in from black. Black matches black, which proves nothing.
        Piece(label: "D1", file: "10", scene: 3, frames: 0..<90),
        Piece(label: "E1", file: "03", scene: 4, frames: 0..<90),
        // An exact re-encode of A2.
        Piece(label: "A2 copy", file: "13", scene: 0, frames: 90..<180),
    ]

    /// Writes the clips into `folder` and returns label → file.
    @discardableResult
    public static func write(to folder: URL) async throws -> [String: URL] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try await withThrowingTaskGroup(of: (String, URL).self) { group in
            for piece in pieces {
                group.addTask {
                    let url = folder.appendingPathComponent("\(piece.file).mp4")
                    try? FileManager.default.removeItem(at: url)
                    try await write(piece, to: url)
                    return (piece.label, url)
                }
            }
            return try await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
        }
    }

    /// A 2.4 second portrait clip at 25 fps, which has to be fitted when joined to the others.
    public static func writePortrait(to url: URL) async throws {
        try await write(Piece(label: "P", file: "P", scene: 2, frames: 0..<60), to: url, size: CGSize(width: 240, height: 320), fps: 25)
    }

    private static func write(_ piece: Piece, to url: URL, size: CGSize = size, fps: Int = fps) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 700_000],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: Int(size.width), kCVPixelBufferHeightKey as String: Int(size.height),
        ])
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64_000,
        ])
        writer.add(video)
        writer.add(audio)
        guard writer.startWriting() else { throw writer.error! }
        writer.startSession(atSourceTime: .zero)

        // All the audio goes in first: the writer interleaves, and stops accepting video while it is owed audio.
        audio.append(try tone(hertz: 220 * pow(1.25, Double(piece.scene)), seconds: Double(piece.frames.count) / Double(fps)))
        audio.markAsFinished()

        for (i, frame) in piece.frames.enumerated() {
            while !video.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
                try await Task.sleep(nanoseconds: 1_000_000)
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            draw(scene: piece.scene, frame: frame, into: buffer!, size: size)
            adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(fps)))
        }
        video.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error! }
    }

    private static func draw(scene: Int, frame: Int, into buffer: CVPixelBuffer, size canvas: CGSize) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: Int(canvas.width), height: Int(canvas.height),
            bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.scaleBy(x: canvas.width / size.width, y: canvas.height / size.height)
        let t = Double(frame) / Double(fps)
        let palettes: [(sky: [CGFloat], ground: [CGFloat], thing: [CGFloat])] = [
            ([0.36, 0.62, 0.86], [0.24, 0.45, 0.25], [0.95, 0.75, 0.25]),
            ([0.95, 0.62, 0.42], [0.42, 0.24, 0.30], [0.30, 0.20, 0.45]),
            ([0.72, 0.80, 0.78], [0.55, 0.52, 0.46], [0.75, 0.25, 0.22]),
            ([0.16, 0.20, 0.38], [0.10, 0.12, 0.18], [0.85, 0.88, 0.95]),
            ([0.90, 0.88, 0.80], [0.20, 0.42, 0.48], [0.90, 0.45, 0.30]),
        ]
        let palette = palettes[scene]
        func fill(_ c: [CGFloat], _ rect: CGRect, round: Bool = false) {
            context.setFillColor(red: c[0], green: c[1], blue: c[2], alpha: 1)
            if round { context.fillEllipse(in: rect) } else { context.fill(rect) }
        }
        fill(palette.sky, CGRect(origin: .zero, size: size))
        let horizon = 90 + 14 * sin(t * 0.5 + Double(scene))
        fill(palette.ground, CGRect(x: 0, y: 0, width: 320, height: horizon))
        // Fence posts pan steadily, so every moment in the shot is different.
        for post in 0..<14 {
            let x = (Double(post) * 61 + Double(post * post % 7) * 9 - t * 38).truncatingRemainder(dividingBy: 854)
            fill(palette.ground.map { $0 * 0.6 }, CGRect(x: x < -40 ? x + 854 : x, y: horizon - 22, width: 16, height: 48 + Double(post % 4) * 12))
        }
        let radius = 24 + 8 * sin(t * 0.7)
        fill(palette.thing, CGRect(
            x: 160 + 105 * sin(t * 0.9 + Double(scene)) - radius, y: 160 + 42 * cos(t * 0.6) - radius,
            width: radius * 2, height: radius * 2), round: true)

        let black: Double = switch scene {
        case 3: min(1, max(0, Double(frame - 55) / 30))
        case 4: min(1, max(0, 1 - Double(frame - 4) / 30))
        default: 0
        }
        if black > 0 {
            context.setFillColor(red: 0, green: 0, blue: 0, alpha: black)
            context.fill(CGRect(origin: .zero, size: size))
        }
    }

    private static func tone(hertz: Double, seconds: Double) throws -> CMSampleBuffer {
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 44_100, channels: 1, interleaved: true)!
        let count = Int(seconds * 44_100)
        let samples = (0..<count).map { Int16(3000 * sin(2 * .pi * hertz * Double($0) / 44_100)) }
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(
            allocator: nil, memoryBlock: nil, blockLength: count * 2, blockAllocator: nil, customBlockSource: nil,
            offsetToData: 0, dataLength: count * 2, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &block)
        _ = samples.withUnsafeBytes { CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block!, offsetIntoDestination: 0, dataLength: count * 2) }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block!, formatDescription: format.formatDescription, sampleCount: count,
            presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &sample)
        return sample!
    }
}
