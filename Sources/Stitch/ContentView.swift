import AVKit
import StitchCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Group {
            switch model.phase {
            case .empty: EmptyStateView()
            case .reading(let done, let total): ReadingView(done: done, total: total)
            case .ready: WorkspaceView()
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.open(urls)
            return true
        }
        .navigationTitle(model.title)
        .sheet(isPresented: $model.isExporting) { ExportView() }
        .alert("Stitch", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
        } message: { Text(model.message ?? "") }
    }
}

private struct EmptyStateView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "film.stack").font(.system(size: 52, weight: .light)).foregroundStyle(.secondary)
            VStack(spacing: 6) {
                Text("Drop a folder of clips here").font(.title2.weight(.semibold))
                Text("Stitch compares how each clip ends with how the others begin, and links the ones that continue. Nothing leaves this Mac.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
            }
            Button("Open Videos…") { model.chooseFiles() }.controlSize(.large).buttonStyle(.borderedProminent)
            if !model.recents.isEmpty {
                VStack(spacing: 4) {
                    Text("Recent").font(.caption).foregroundStyle(.secondary)
                    ForEach(model.recents) { project in
                        Button(project.title) { model.open(project.roots.map { URL(fileURLWithPath: $0) }) }
                            .buttonStyle(.link).help(project.roots.joined(separator: "\n"))
                    }
                }
                .padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct ReadingView: View {
    let done: Int, total: Int

    var body: some View {
        VStack(spacing: 10) {
            ProgressView(value: Double(done), total: Double(max(total, 1))).frame(width: 280)
            Text(done < total ? "Reading clip \(done + 1) of \(total)" : "Comparing clips").foregroundStyle(.secondary).monospacedDigit()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct WorkspaceView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("thumbnailHeight") private var thumbnailHeight = 58.0

    var body: some View {
        @Bindable var model = model
        VSplitView {
            HSplitView {
                PlayerPane().frame(minWidth: 420, maxWidth: .infinity, minHeight: 220, maxHeight: .infinity)
                InspectorView().frame(minWidth: 270, idealWidth: 310, maxWidth: 400, maxHeight: .infinity)
            }
            .frame(minHeight: 220, idealHeight: 380)
            VStack(spacing: 0) {
                StatusBar(thumbnailHeight: $thumbnailHeight)
                Divider()
                BoardView(thumbnailHeight: thumbnailHeight)
            }
            .frame(minHeight: 200, idealHeight: 460, maxHeight: .infinity)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button("Close", systemImage: "chevron.left") { model.close() }.help("Back to the start. Your arrangement is saved.")
            }
            ToolbarItem(placement: .principal) {
                Picker("Preview", selection: $model.previewMode) {
                    ForEach(AppModel.PreviewMode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).help("What the player shows")
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Undo", systemImage: "arrow.uturn.backward") { model.undo() }.disabled(!model.canUndo)
                Button("Match again", systemImage: "wand.and.stars") { model.rematch() }
                    .help("Go back to the order Stitch worked out. You can undo this.")
                Button("Export…", systemImage: "square.and.arrow.up") { model.isExporting = true }.help("Render to a new video file")
            }
        }
    }
}

private struct StatusBar: View {
    @Environment(AppModel.self) private var model
    @Binding var thumbnailHeight: Double
    @State private var showsUnreadable = false

    var body: some View {
        let groups = model.arrangement.groups
        let linked = groups.filter { $0.clips.count > 1 }
        HStack(spacing: 14) {
            Text("\(model.arrangement.sequence.count) clips · \(linked.count) groups · \(groups.count - linked.count) on their own · \(model.duration(of: model.arrangement.sequence).clock)")
                .monospacedDigit()
            if !model.unreadable.isEmpty {
                Button("\(model.unreadable.count) couldn’t be read", systemImage: "exclamationmark.triangle") { showsUnreadable = true }
                    .buttonStyle(.link)
                    .popover(isPresented: $showsUnreadable) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(model.unreadable) { file in
                                    VStack(alignment: .leading) {
                                        Text(file.url.lastPathComponent)
                                        Text(file.reason).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .padding()
                        }
                        .frame(width: 320).frame(maxHeight: 300)
                    }
            }
            Spacer()
            Text("Drag clips or groups to rearrange. The board reads left to right, top to bottom.").foregroundStyle(.secondary).lineLimit(1)
            Slider(value: $thumbnailHeight, in: 40...130) { Text("Thumbnail size") }.labelsHidden().frame(width: 110).help("Thumbnail size")
        }
        .font(.callout).padding(.horizontal, 14).padding(.vertical, 7)
    }
}

private struct PlayerPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                PlayerView(player: model.player)
                if let error = model.previewError { Text(error).padding().background(.regularMaterial, in: .rect(cornerRadius: 8)) }
            }
            HStack {
                Text(caption).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(model.duration(of: model.previewClips).clock).foregroundStyle(.secondary).monospacedDigit()
            }
            .font(.callout).padding(.horizontal, 14).padding(.vertical, 7)
        }
    }

    private var caption: String {
        let scope = model.previewClips
        guard let id = model.playingClip ?? model.selectedClip, let name = model.clip(id)?.name else { return "" }
        guard scope.count > 1, let i = scope.firstIndex(of: id) else { return name }
        return "\(name)  (clip \(i + 1) of \(scope.count))"
    }
}

private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .inline
        view.showsSharingServiceButton = false
        view.allowsPictureInPicturePlayback = false
        // Keeps clip playback out of Control Center and the lock screen.
        view.updatesNowPlayingInfoCenter = false
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}
}

extension Double {
    /// 75.2 → "1:15"
    var clock: String {
        let total = Int(rounded())
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}
