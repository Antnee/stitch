import AppKit
import StitchCore
import SwiftUI
import UniformTypeIdentifiers

struct ExportView: View {
    enum Scope: Hashable { case sequence, group, eachGroup }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var scope = Scope.sequence
    @State private var settings = ExportSettings()
    @State private var progress: Double?
    @State private var task: Task<Void, Never>?
    @State private var error: String?
    @State private var finished: [URL] = []

    private var selectedGroup: ClipGroup? { model.selectedClip.flatMap { model.arrangement.groupContaining($0) } }
    private var linkedGroups: [ClipGroup] { model.arrangement.groups.filter { $0.clips.count > 1 } }

    /// One entry per file to write.
    private var jobs: [(name: String, clips: [Clip])] {
        func resolve(_ ids: [String]) -> [Clip] { ids.compactMap { model.clip($0) } }
        switch scope {
        case .sequence: return [("\(model.title) – full sequence", resolve(model.arrangement.sequence))]
        case .group: return selectedGroup.map { [(name($0), resolve($0.clips))] } ?? []
        case .eachGroup: return linkedGroups.enumerated().map { ("\($0 + 1). \(name($1))", resolve($1.clips)) }
        }
    }

    private func name(_ group: ClipGroup) -> String {
        model.title(of: group).replacingOccurrences(of: " → ", with: " to ").replacingOccurrences(of: "/", with: "-")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(finished.isEmpty ? "Export" : "Export finished").font(.title3.weight(.semibold))
            if !finished.isEmpty {
                Text(finished.count == 1 ? finished[0].lastPathComponent : "\(finished.count) files written").textSelection(.enabled)
                HStack {
                    Spacer()
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(finished) }
                    Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
                }
            } else if let progress {
                ProgressView(value: progress) { Text("Rendering \(Int(progress * 100))%").monospacedDigit() }
                HStack {
                    Spacer()
                    Button("Cancel") { task?.cancel() }.keyboardShortcut(.cancelAction)
                }
            } else {
                options
                HStack {
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Choose Where to Save…") { start() }.keyboardShortcut(.defaultAction).disabled(jobs.isEmpty)
                }
            }
        }
        .padding(20).frame(width: 460)
        .interactiveDismissDisabled(progress != nil)
    }

    @ViewBuilder private var options: some View {
        Form {
            Picker("Export", selection: $scope) {
                Text("Full sequence").tag(Scope.sequence)
                if let group = selectedGroup, group.clips.count > 1 { Text("Selected group (\(model.title(of: group)))").tag(Scope.group) }
                if !linkedGroups.isEmpty { Text("Each group as its own file (\(linkedGroups.count))").tag(Scope.eachGroup) }
            }
            Picker("Format", selection: $settings.codec) {
                Text("H.264, plays everywhere").tag(ExportSettings.Codec.h264)
                Text("HEVC, smaller files").tag(ExportSettings.Codec.hevc)
            }
            Picker("Quality", selection: $settings.quality) {
                Text("Standard").tag(ExportSettings.Quality.standard)
                Text("High").tag(ExportSettings.Quality.high)
                Text("Maximum").tag(ExportSettings.Quality.maximum)
            }
        }
        Text(summary).font(.callout).foregroundStyle(.secondary)
        if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout) }
    }

    private var summary: String {
        let clips = jobs.flatMap(\.clips)
        guard !clips.isEmpty else { return "" }
        let size = TimelineBuilder.commonSize(clips)
        let fps = (1 / TimelineBuilder.commonFrameDuration(clips).seconds).formatted(.number.precision(.fractionLength(0...2)))
        let bytes = jobs.reduce(Int64(0)) { $0 + settings.estimatedBytes(for: $1.clips) }
        var text = "\(Int(size.width))×\(Int(size.height)) at \(fps) fps, the same as the originals. \(model.duration(of: clips.map(\.id)).clock) long, about \(bytes.formatted(.byteCount(style: .file)))."
        let odd = clips.filter { $0.size != size }.count
        if odd > 0 { text += " \(odd) clips of a different size will be fitted to this frame." }
        return text
    }

    private func chooseFile(named name: String) -> URL? {
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["STITCH_EXPORT_TO"] { return URL(fileURLWithPath: path) }
        #endif
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = name
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func start() {
        let jobs = jobs, settings = settings
        var destinations: [URL] = []
        if scope == .eachGroup {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = "Export Here"
            guard panel.runModal() == .OK, let folder = panel.url else { return }
            destinations = jobs.map { folder.appendingPathComponent($0.name + ".mp4") }
            // Unlike the save panel, a folder picker doesn't ask before replacing files.
            if let clash = destinations.first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                error = "“\(clash.lastPathComponent)” already exists in that folder. Choose an empty folder."
                return
            }
        } else {
            guard let url = chooseFile(named: jobs[0].name + ".mp4") else { return }
            destinations = [url]
        }
        error = nil
        progress = 0
        let total = jobs.reduce(0) { $0 + model.duration(of: $1.clips.map(\.id)) }
        task = Task {
            var done = 0.0
            var written: [URL] = []
            do {
                for (job, destination) in zip(jobs, destinations) {
                    let base = done, share = model.duration(of: job.clips.map(\.id))
                    let timeline = try await model.timeline(for: job.clips.map(\.id))
                    try await Exporter.export(timeline, clips: job.clips, settings: settings, to: destination) { fraction in
                        Task { @MainActor in if progress != nil { progress = (base + fraction * share) / max(total, 0.001) } }
                    }
                    written.append(destination)
                    done += share
                }
                finished = written
            } catch is CancellationError {
                if !written.isEmpty { error = "Cancelled. \(written.count) finished files were kept." }
            } catch {
                self.error = error.localizedDescription
            }
            progress = nil
        }
    }
}
