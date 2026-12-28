import AVFoundation
import Testing
@testable import StitchCore
import StitchDemo

/// Runs the real pipeline on synthetic clips whose correct order is known.
@Suite(.serialized) struct PipelineTests {
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("stitch-tests-\(UUID().uuidString)")

    static let prepared = Task { () -> (files: [String: URL], clips: [AnalyzedClip], match: MatchResult) in
        let files = try await DemoClips.write(to: folder)
        let (clips, unreadable) = await ClipAnalyzer.analyze(ClipFinder.videos(in: [folder]))
        #expect(unreadable.isEmpty)
        return (files, clips, MatchResult.match(clips.map { ($0.clip.id, $0.signature) }))
    }

    @Test func findsTheTrueOrder() async throws {
        let (files, clips, match) = try await Self.prepared.value
        let labels = Dictionary(uniqueKeysWithValues: files.map { ($1.standardizedFileURL.path, $0) })
        #expect(clips.count == DemoClips.pieces.count)
        let chunks = Set(match.chunks.map { $0.map { labels[$0]! } })
        #expect(chunks == [["A1", "A2", "A3", "A4"], ["B1", "B2", "B3"], ["C1"], ["C3"], ["D1"], ["E1"], ["A2 copy"]])
        #expect(match.duplicates.map { [labels[$0]!, labels[$1]!] } == [["A2 copy", "A2"]])
    }

    @Test func detectsRepeatedFrames() async throws {
        let (files, _, match) = try await Self.prepared.value
        func overlap(_ a: String, _ b: String) -> Int? {
            match.join(from: files[a]!.standardizedFileURL.path, to: files[b]!.standardizedFileURL.path)?.overlapFrames
        }
        #expect(overlap("B1", "B2") == 12)
        #expect(overlap("B2", "B3") == 12)
        #expect(overlap("A1", "A2") == 0)
    }

    @Test func suggestsSameScene() async throws {
        let (files, _, match) = try await Self.prepared.value
        let suggestions = match.suggestions(after: files["C1"]!.standardizedFileURL.path)
        #expect(suggestions.first?.clip == files["C3"]!.standardizedFileURL.path)
        #expect(suggestions.first?.join.isConfident == false)
        let afterBlack = match.suggestions(after: files["D1"]!.standardizedFileURL.path)
        #expect(afterBlack.isEmpty, "Black frames match each other but are not evidence")
    }

    @Test(arguments: ExportSettings.Codec.allCases)
    func rendersAtOriginalSizeAndLength(codec: ExportSettings.Codec) async throws {
        let (files, clips, match) = try await Self.prepared.value
        let order = ["B1", "B2", "B3"].map { label in clips.first { $0.clip.url == files[label]!.standardizedFileURL }!.clip }
        let timeline = try await TimelineBuilder().build(order) { match.join(from: $0.id, to: $1.id)?.overlapFrames ?? 0 }
        #expect(abs(timeline.duration - 246.0 / 30) < 0.05, "Repeated frames are dropped")

        let output = Self.folder.appendingPathComponent("out-\(codec.rawValue).mp4")
        try await Exporter.export(timeline, clips: order, settings: ExportSettings(codec: codec), to: output)
        let asset = AVURLAsset(url: output)
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        #expect(try await track.load(.naturalSize) == DemoClips.size)
        #expect(abs(Double(try await track.load(.nominalFrameRate)) - 30) < 0.1)
        #expect(abs(try await asset.load(.duration).seconds - 246.0 / 30) < 0.1)
        #expect(try await asset.loadTracks(withMediaType: .audio).count == 1)
    }

    @Test func cancellingLeavesNothingBehind() async throws {
        let (_, clips, _) = try await Self.prepared.value
        let folder = Self.folder.appendingPathComponent("cancelled", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let all = clips.map(\.clip)
        let timeline = try await TimelineBuilder().build(all)
        let export = Task {
            try await Exporter.export(timeline, clips: all, settings: ExportSettings(), to: folder.appendingPathComponent("out.mp4"))
        }
        try await Task.sleep(for: .milliseconds(60))
        export.cancel()
        await #expect(throws: CancellationError.self) { try await export.value }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func fitsClipsOfAnotherShape() async throws {
        let (files, clips, _) = try await Self.prepared.value
        let extra = Self.folder.appendingPathComponent("extra", isDirectory: true)
        try FileManager.default.createDirectory(at: extra, withIntermediateDirectories: true)
        let portraitFile = extra.appendingPathComponent("portrait.mp4")
        try await DemoClips.writePortrait(to: portraitFile)
        let landscape = clips.first { $0.clip.url == files["A1"]!.standardizedFileURL }!.clip
        let portrait = try await ClipAnalyzer.analyze(portraitFile).clip
        #expect(portrait.size == CGSize(width: 240, height: 320))

        let timeline = try await TimelineBuilder().build([landscape, portrait])
        #expect(timeline.needsFitting)
        #expect(timeline.renderSize == DemoClips.size, "The size with the most running time wins")
        let output = extra.appendingPathComponent("mixed.mp4")
        try await Exporter.export(timeline, clips: [landscape, portrait], settings: ExportSettings(), to: output)
        let result = try await ClipAnalyzer.analyze(output)
        #expect(result.clip.size == DemoClips.size)
        #expect(abs(result.clip.duration - 5.4) < 0.1)

        // The portrait clip should sit in the middle with black bars either side, not stretched.
        let last = result.signature.tail.last!.rgb
        func brightness(_ x: Int) -> Int { let i = (15 * FrameGrid.width + x) * 3; return Int(last[i]) + Int(last[i + 1]) + Int(last[i + 2]) }
        #expect(brightness(3) < 60 && brightness(36) < 60)
        #expect(brightness(20) > 200)
    }

    @Test func refusesToOverwriteAnOriginal() async throws {
        let (_, clips, _) = try await Self.prepared.value
        let clip = clips[0].clip
        let before = try Data(contentsOf: clip.url)
        let timeline = try await TimelineBuilder().build([clip])
        await #expect(throws: ExportError.self) {
            try await Exporter.export(timeline, clips: [clip], settings: ExportSettings(), to: clip.url)
        }
        #expect(try Data(contentsOf: clip.url) == before)
    }
}
