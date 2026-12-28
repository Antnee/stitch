import CryptoKit
import Foundation
import StitchCore

/// Remembers the arrangement for each set of opened files, in Application Support on this Mac.
/// Holds file paths and their order only: no frames, no footage.
enum ProjectStore {
    struct Project: Codable, Identifiable {
        var id: String { roots.joined(separator: "\n") }
        var roots: [String]
        var arrangement: Arrangement
        var saved: Date

        var title: String {
            let first = URL(fileURLWithPath: roots[0]).lastPathComponent
            return roots.count == 1 ? first : "\(first) and \(roots.count - 1) more"
        }
    }

    private static var folder: URL {
        #if DEBUG
        // UI checks keep their projects away from real ones.
        if let path = ProcessInfo.processInfo.environment["STITCH_STORE"] { return URL(fileURLWithPath: path, isDirectory: true) }
        #endif
        return URL.applicationSupportDirectory.appending(path: "Stitch/Projects", directoryHint: .isDirectory)
    }

    private static func file(for roots: [String]) -> URL {
        let digest = SHA256.hash(data: Data(roots.sorted().joined(separator: "\n").utf8))
        return folder.appending(path: digest.map { String(format: "%02x", $0) }.joined() + ".json")
    }

    static func load(_ roots: [String]) -> Project? {
        (try? Data(contentsOf: file(for: roots))).flatMap { try? JSONDecoder().decode(Project.self, from: $0) }
    }

    static func save(_ arrangement: Arrangement, roots: [String]) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let project = Project(roots: roots, arrangement: arrangement, saved: .now)
        try JSONEncoder().encode(project).write(to: file(for: roots), options: .atomic)
    }

    static func recent(limit: Int = 5) -> [Project] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files
            .compactMap { try? JSONDecoder().decode(Project.self, from: Data(contentsOf: $0)) }
            .filter { project in project.roots.contains { FileManager.default.fileExists(atPath: $0) } }
            .sorted { $0.saved > $1.saved }
            .prefix(limit).map { $0 }
    }
}
