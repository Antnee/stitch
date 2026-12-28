import Foundation
import StitchCore
import StitchDemo

// Command-line access to the same engine the app uses:
//   stitch-cli match  <folder or files…>            print the groups it finds
//   stitch-cli render <folder> <output.mp4> [hevc]  render the automatic order
//   stitch-cli demo   <folder>                      write synthetic clips to try the app with

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func load(_ paths: [String]) async -> (clips: [AnalyzedClip], match: MatchResult) {
    let files = ClipFinder.videos(in: paths.map { URL(fileURLWithPath: $0) })
    guard !files.isEmpty else { fail("No video files found there.") }
    let (clips, unreadable) = await ClipAnalyzer.analyze(files)
    for file in unreadable { print("Skipped \(file.url.lastPathComponent): \(file.reason)") }
    return (clips, MatchResult.match(clips.map { ($0.clip.id, $0.signature) }))
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch (arguments.first, arguments.count) {
case ("match", 2...):
    let started = Date()
    let (clips, match) = await load(Array(arguments.dropFirst()))
    let names = Dictionary(uniqueKeysWithValues: clips.map { ($0.clip.id, $0.clip.name) })
    let groups = match.chunks.filter { $0.count > 1 }
    print("\(clips.count) clips, \(groups.count) groups, \(match.chunks.count - groups.count) unlinked (\(String(format: "%.1f", Date().timeIntervalSince(started))) s)")
    for group in groups {
        var line = names[group[0]]!
        for (a, b) in zip(group, group.dropFirst()) {
            let join = match.join(from: a, to: b)!
            line += String(format: "  →(%.1f%@)  ", join.distance, join.overlapFrames > 0 ? ", \(join.overlapFrames) repeated frames" : "") + names[b]!
        }
        print("  " + line)
    }
    for (copy, original) in match.duplicates.sorted(by: { $0.key < $1.key }) { print("  \(names[copy]!) is a copy of \(names[original]!)") }

case ("render", 3...4):
    let (clips, match) = await load([arguments[1]])
    let byID = Dictionary(uniqueKeysWithValues: clips.map { ($0.clip.id, $0.clip) })
    let order = match.chunks.flatMap { $0 }.map { byID[$0]! }
    let settings = ExportSettings(codec: arguments.count > 3 && arguments[3] == "hevc" ? .hevc : .h264)
    do {
        let timeline = try await TimelineBuilder().build(order) { match.join(from: $0.id, to: $1.id)?.overlapFrames ?? 0 }
        try await Exporter.export(timeline, clips: order, settings: settings, to: URL(fileURLWithPath: arguments[2]))
        print(String(format: "Rendered %d clips, %.2f s, %.0f×%.0f", order.count, timeline.duration, timeline.renderSize.width, timeline.renderSize.height))
    } catch { fail("Render failed: \(error.localizedDescription)") }

case ("demo", 2):
    do { try await DemoClips.write(to: URL(fileURLWithPath: arguments[1])) }
    catch { fail("Could not write demo clips: \(error.localizedDescription)") }

default:
    fail("Usage: stitch-cli match <folder> | render <folder> <output.mp4> [hevc] | demo <folder>")
}
