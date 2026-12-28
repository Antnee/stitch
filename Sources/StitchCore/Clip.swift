import Foundation
import CoreGraphics
import UniformTypeIdentifiers

/// One source video file. Source files are only ever read.
public struct Clip: Identifiable, Hashable, Sendable {
    /// The file path, which is unique and stable between launches.
    public var id: String { url.path }
    public let url: URL
    public let duration: Double
    /// Size as displayed, after any rotation flag is applied.
    public let size: CGSize
    public let fps: Double
    public let videoBitrate: Double
    public let codec: String
    public let hasAudio: Bool

    public var name: String { url.deletingPathExtension().lastPathComponent }

    public init(url: URL, duration: Double, size: CGSize, fps: Double, videoBitrate: Double, codec: String, hasAudio: Bool) {
        self.url = url
        self.duration = duration
        self.size = size
        self.fps = fps
        self.videoBitrate = videoBitrate
        self.codec = codec
        self.hasAudio = hasAudio
    }
}

public enum ClipFinder {
    /// Expands folders (top level only, so separate collections never get mixed) into video files, in Finder order.
    public static func videos(in urls: [URL]) -> [URL] {
        let fm = FileManager.default
        var found: [URL] = []
        for url in urls {
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
            if isDirectory.boolValue {
                let contents = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
                found += contents.filter(isVideo)
            } else if isVideo(url) {
                found.append(url)
            }
        }
        var seen = Set<String>()
        return found
            .map(\.standardizedFileURL)
            .filter { seen.insert($0.path).inserted }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func isVideo(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .movie) || type.conforms(to: .video)
    }
}
