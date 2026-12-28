import AVFoundation
import VideoToolbox

public struct ExportSettings: Sendable, Equatable {
    public enum Codec: String, CaseIterable, Sendable, Identifiable {
        case h264, hevc
        public var id: String { rawValue }
    }
    public enum Quality: String, CaseIterable, Sendable, Identifiable {
        case standard, high, maximum
        public var id: String { rawValue }
        /// Bits per pixel per frame for H.264.
        var density: Double { switch self { case .standard: 0.15; case .high: 0.3; case .maximum: 0.6 } }
        /// Multiple of the source's own bitrate to stay above, so re-encoding adds no visible loss.
        var headroom: Double { switch self { case .standard: 1; case .high: 1.75; case .maximum: 3 } }
    }

    public var codec: Codec
    public var quality: Quality

    public init(codec: Codec = .h264, quality: Quality = .high) {
        self.codec = codec
        self.quality = quality
    }

    public func videoBitrate(for clips: [Clip]) -> Int {
        let size = TimelineBuilder.commonSize(clips)
        let fps = 1 / TimelineBuilder.commonFrameDuration(clips).seconds
        let source = clips.map(\.videoBitrate).max() ?? 0
        let wanted = max(size.width * size.height * fps * quality.density, source * quality.headroom)
        return Int(min(max(wanted * (codec == .hevc ? 0.65 : 1), 400_000), 120_000_000))
    }

    static let audioBitrate = 192_000

    public func estimatedBytes(for clips: [Clip]) -> Int64 {
        let audio = clips.contains(where: \.hasAudio) ? Self.audioBitrate : 0
        return Int64(clips.reduce(0) { $0 + $1.duration } * Double(videoBitrate(for: clips) + audio) / 8)
    }
}

public enum ExportError: LocalizedError {
    case wouldOverwriteSource
    case failed(String)
    public var errorDescription: String? {
        switch self {
        case .wouldOverwriteSource: "That would replace one of the original videos. Choose another name or folder."
        case .failed(let reason): reason
        }
    }
}

public enum Exporter {
    /// Renders into the system's temporary area on the same disk, and moves the file into place only once it is complete.
    public static func export(
        _ timeline: Timeline, clips: [Clip], settings: ExportSettings, to destination: URL,
        progress: @Sendable @escaping (Double) -> Void = { _ in }
    ) async throws {
        let target = destination.standardizedFileURL.resolvingSymlinksInPath()
        guard !clips.contains(where: { $0.url.standardizedFileURL.resolvingSymlinksInPath() == target }) else {
            throw ExportError.wouldOverwriteSource
        }
        let workspace = try FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        defer { try? FileManager.default.removeItem(at: workspace) }
        let partial = workspace.appendingPathComponent("render.mp4")

        try await render(timeline, clips: clips, settings: settings, to: partial, progress: progress)
        try Task.checkCancellation()
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: partial)
        } else {
            try FileManager.default.moveItem(at: partial, to: destination)
        }
    }

    private static func render(
        _ timeline: Timeline, clips: [Clip], settings: ExportSettings, to url: URL, progress: @Sendable @escaping (Double) -> Void
    ) async throws {
        let reader = try AVAssetReader(asset: timeline.composition)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true

        let videoTracks = try await timeline.composition.loadTracks(withMediaType: .video)
        let pixels = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        let videoOutput: AVAssetReaderOutput
        if timeline.needsFitting {
            let fitted = AVAssetReaderVideoCompositionOutput(videoTracks: videoTracks, videoSettings: pixels)
            fitted.videoComposition = timeline.videoComposition
            videoOutput = fitted
        } else {
            // Matching clips go straight from decoder to encoder: faster, and every frame keeps its exact timing.
            videoOutput = AVAssetReaderTrackOutput(track: videoTracks[0], outputSettings: pixels)
        }
        videoOutput.alwaysCopiesSampleData = false
        reader.add(videoOutput)

        let hd = timeline.renderSize.height >= 720 || timeline.renderSize.width >= 1280
        let fps = 1 / timeline.frameDuration.seconds
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: settings.codec == .h264 ? AVVideoCodecType.h264 : AVVideoCodecType.hevc,
            AVVideoWidthKey: Int(timeline.renderSize.width),
            AVVideoHeightKey: Int(timeline.renderSize.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: hd ? AVVideoColorPrimaries_ITU_R_709_2 : AVVideoColorPrimaries_SMPTE_C,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: hd ? AVVideoYCbCrMatrix_ITU_R_709_2 : AVVideoYCbCrMatrix_ITU_R_601_4,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: settings.videoBitrate(for: clips),
                AVVideoExpectedSourceFrameRateKey: Int(fps.rounded()),
                AVVideoMaxKeyFrameIntervalDurationKey: 2,
                AVVideoProfileLevelKey: settings.codec == .h264
                    ? AVVideoProfileLevelH264HighAutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel as String,
            ] as [String: Any],
        ])
        videoInput.expectsMediaDataInRealTime = false
        writer.add(videoInput)

        var pumps = [Pump(input: videoInput, output: videoOutput)]
        let audioTracks = try await timeline.composition.loadTracks(withMediaType: .audio)
        if !audioTracks.isEmpty {
            let audioOutput = AVAssetReaderAudioMixOutput(audioTracks: audioTracks, audioSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
            ])
            reader.add(audioOutput)
            let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2,
                AVEncoderBitRateKey: ExportSettings.audioBitrate,
            ])
            audioInput.expectsMediaDataInRealTime = false
            writer.add(audioInput)
            pumps.append(Pump(input: audioInput, output: audioOutput))
        }

        guard writer.startWriting() else { throw writer.error ?? ExportError.failed("The output file could not be created.") }
        guard reader.startReading() else {
            writer.cancelWriting()
            throw reader.error ?? ExportError.failed("The clips could not be read.")
        }
        writer.startSession(atSourceTime: .zero)

        let total = max(timeline.duration, 0.001)
        let session = Session(reader: reader, writer: writer)
        await withTaskCancellationHandler {
            await withTaskGroup(of: Void.self) { group in
                for (i, pump) in pumps.enumerated() {
                    group.addTask { await pump.run { time in if i == 0 { progress(min(1, time / total)) } } }
                }
            }
        } onCancel: {
            session.reader.cancelReading()
        }

        if Task.isCancelled || reader.status == .cancelled {
            writer.cancelWriting()
            throw CancellationError()
        }
        if reader.status == .failed {
            writer.cancelWriting()
            throw reader.error ?? ExportError.failed("Reading the clips failed part-way.")
        }
        await session.writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? ExportError.failed("Writing the video failed.") }
        progress(1)
    }

    private struct Session: @unchecked Sendable {
        let reader: AVAssetReader
        let writer: AVAssetWriter
    }

    /// Moves samples from one reader output to one writer input until either side stops.
    private struct Pump: @unchecked Sendable {
        let input: AVAssetWriterInput
        let output: AVAssetReaderOutput

        func run(_ progress: @Sendable @escaping (Double) -> Void) async {
            let queue = DispatchQueue(label: "stitch.export")
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                nonisolated(unsafe) var finished = false
                input.requestMediaDataWhenReady(on: queue) {
                    while !finished && input.isReadyForMoreMediaData {
                        if let sample = output.copyNextSampleBuffer(), input.append(sample) {
                            progress(CMSampleBufferGetPresentationTimeStamp(sample).seconds)
                        } else {
                            finished = true
                            input.markAsFinished()
                            continuation.resume()
                        }
                    }
                }
            }
        }
    }
}
