import AppKit
import AVFoundation
import Observation
import StitchCore
import UniformTypeIdentifiers

@MainActor @Observable
final class AppModel {
    enum Phase: Equatable {
        case empty
        case reading(done: Int, total: Int)
        case ready
    }

    enum PreviewMode: String, CaseIterable, Identifiable {
        case clip = "Clip", group = "Group", sequence = "Full sequence"
        var id: String { rawValue }
    }

    private(set) var phase = Phase.empty
    private(set) var clips: [String: AnalyzedClip] = [:]
    private(set) var match: MatchResult?
    private(set) var unreadable: [UnreadableClip] = []
    private(set) var arrangement = Arrangement()
    private(set) var recents = ProjectStore.recent()
    private(set) var title = "Stitch"
    var message: String?
    var isExporting = false

    var isReady: Bool { phase == .ready }

    // MARK: Opening

    private var roots: [String] = []
    private var openTask: Task<Void, Never>?

    func chooseFiles() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.movie, .video, .folder]
        panel.message = "Choose a folder of clips, or select the clips themselves."
        if panel.runModal() == .OK { open(panel.urls) }
    }

    func open(_ urls: [URL]) {
        let files = ClipFinder.videos(in: urls)
        guard !files.isEmpty else {
            message = "There are no video files directly inside that folder. If the clips are in subfolders, open one of those."
            return
        }
        openTask?.cancel()
        stopPreview()
        phase = .reading(done: 0, total: files.count)
        openTask = Task {
            let (analyzed, failed) = await ClipAnalyzer.analyze(files) { done in
                Task { @MainActor in
                    if case .reading(let shown, let total) = self.phase, done > shown { self.phase = .reading(done: done, total: total) }
                }
            }
            guard !Task.isCancelled else { return }
            let input = analyzed.map { (id: $0.clip.id, signature: $0.signature) }
            let result = await Task.detached(priority: .userInitiated) { MatchResult.match(input) }.value
            guard !Task.isCancelled else { return }
            finishOpening(urls, analyzed, failed, result)
        }
    }

    private func finishOpening(_ urls: [URL], _ analyzed: [AnalyzedClip], _ failed: [UnreadableClip], _ result: MatchResult) {
        unreadable = failed
        guard !analyzed.isEmpty else {
            phase = .empty
            message = "macOS couldn’t decode any of those \(failed.count) files. \(failed.first?.reason ?? "")"
            return
        }
        roots = urls.map(\.standardizedFileURL.path)
        clips = Dictionary(uniqueKeysWithValues: analyzed.map { ($0.clip.id, $0) })
        match = result
        undoStack = []
        redoStack = []
        if let saved = ProjectStore.load(roots) {
            arrangement = saved.arrangement.reconciled(with: analyzed.map(\.clip.id))
        } else {
            arrangement = Arrangement(chunks: result.chunks)
        }
        title = urls.count == 1 ? urls[0].lastPathComponent : "\(analyzed.count) clips"
        phase = .ready
        selectedClip = arrangement.sequence.first
        save()
        refreshPreview()
    }

    func close() {
        openTask?.cancel()
        stopPreview()
        phase = .empty
        clips = [:]
        match = nil
        title = "Stitch"
        recents = ProjectStore.recent()
    }

    // MARK: Arranging

    private var undoStack: [Arrangement] = []
    private var redoStack: [Arrangement] = []
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    func edit(_ change: (inout Arrangement) -> Void) {
        var next = arrangement
        change(&next)
        guard next != arrangement else { return }
        undoStack.append(arrangement)
        redoStack = []
        show(next)
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(arrangement)
        show(previous)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(arrangement)
        show(next)
    }

    private func show(_ next: Arrangement) {
        arrangement = next
        if let selected = selectedClip, next.groupContaining(selected) == nil { selectedClip = next.sequence.first }
        save()
        refreshPreview()
    }

    private func save() {
        do { try ProjectStore.save(arrangement, roots: roots) }
        catch { message = "Your arrangement could not be saved: \(error.localizedDescription)" }
    }

    /// Goes back to the order the matcher found. Can be undone.
    func rematch() {
        guard let match else { return }
        edit { $0 = Arrangement(chunks: match.chunks) }
    }

    /// Places `second` directly after `first`, bringing its whole group along when the ends line up.
    func join(_ first: String, _ second: String) {
        guard let a = arrangement.groupContaining(first), let b = arrangement.groupContaining(second) else { return }
        edit { arrangement in
            if a.id != b.id, a.clips.last == first, b.clips.first == second {
                arrangement.join(a.id, b.id)
            } else if a.id != b.id, b.clips.first == second, b.clips.count > 1 {
                // `first` is mid-group: slot the whole second group in after it.
                var index = a.clips.firstIndex(of: first)! + 1
                for clip in b.clips {
                    arrangement.moveClip(clip, to: .intoGroup(a.id, index: index))
                    index += 1
                }
            } else {
                arrangement.moveClip(second, to: .intoGroup(a.id, index: a.clips.firstIndex(of: first)! + 1))
            }
        }
    }

    func clip(_ id: String) -> Clip? { clips[id]?.clip }

    func duration(of ids: [String]) -> Double { ids.reduce(0) { $0 + (clip($1)?.duration ?? 0) } }

    func title(of group: ClipGroup) -> String {
        let first = clip(group.clips[0])?.name ?? ""
        guard group.clips.count > 1, let last = clip(group.clips[group.clips.count - 1])?.name else { return first }
        return "\(first) → \(last)"
    }

    // MARK: Previewing

    let player = AVPlayer()
    var selectedClip: String? { didSet { if selectedClip != oldValue { refreshPreview() } } }
    var previewMode = PreviewMode.clip { didSet { if previewMode != oldValue { refreshPreview() } } }
    private(set) var playingClip: String?
    private(set) var previewError: String?

    private let builder = TimelineBuilder()
    @ObservationIgnored private var timeline: Timeline?
    @ObservationIgnored private var loadedClips: [String] = []
    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var stopObserver: Any?

    var previewClips: [String] {
        guard let selected = selectedClip else { return [] }
        switch previewMode {
        case .clip: return [selected]
        case .group: return arrangement.groupContaining(selected)?.clips ?? []
        case .sequence: return arrangement.sequence
        }
    }

    func timeline(for ids: [String]) async throws -> Timeline {
        let match = match
        return try await builder.build(ids.compactMap { clip($0) }) { a, b in
            match?.join(from: a.id, to: b.id)?.overlapFrames ?? 0
        }
    }

    /// Loads whatever the preview mode calls for and moves to the selected clip.
    private func refreshPreview(then action: (@MainActor (Timeline) -> Void)? = nil) {
        guard isReady else { return }
        previewTask?.cancel()
        clearStop()
        let ids = previewClips
        guard !ids.isEmpty else { return stopPreview() }
        if ids == loadedClips, let timeline {
            if let action { action(timeline) } else if playingClip != selectedClip { seekToSelected(timeline) }
            return
        }
        let wasPlaying = player.rate > 0
        previewTask = Task {
            do {
                let built = try await timeline(for: ids)
                guard !Task.isCancelled else { return }
                let item = AVPlayerItem(asset: built.composition)
                if built.needsFitting { item.videoComposition = built.videoComposition }
                timeline = built
                loadedClips = ids
                previewError = nil
                player.replaceCurrentItem(with: item)
                observeTime()
                if let action { action(built) } else {
                    seekToSelected(built)
                    if wasPlaying { player.play() }
                }
            } catch is CancellationError {
            } catch {
                previewError = error.localizedDescription
            }
        }
    }

    private func seekToSelected(_ timeline: Timeline) {
        playingClip = selectedClip
        seek(to: timeline.segments.first { $0.clip == selectedClip }?.start ?? 0)
    }

    private func seek(to seconds: Double) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 90_000), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func observeTime() {
        guard timeObserver == nil else { return }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 15), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.player.rate > 0, let segment = self.timeline?.segment(at: time.seconds) else { return }
                if self.playingClip != segment.clip { self.playingClip = segment.clip }
            }
        }
    }

    private func stopPreview() {
        previewTask?.cancel()
        clearStop()
        player.pause()
        player.replaceCurrentItem(with: nil)
        timeline = nil
        loadedClips = []
        playingClip = nil
    }

    func togglePlay() {
        guard isReady else { return }
        clearStop()
        if player.rate > 0 { return player.pause() }
        if let duration = timeline?.duration, player.currentTime().seconds >= duration - 0.05 { seek(to: 0) }
        player.play()
    }

    /// Plays from the start of a clip, in whatever scope is being previewed.
    func play(_ clip: String) {
        selectedClip = clip
        refreshPreview { [weak self] timeline in
            self?.seekToSelected(timeline)
            self?.player.play()
        }
    }

    func playGroup(_ group: ClipGroup) {
        previewMode = .group
        play(group.clips[0])
    }

    /// Plays the second and a half either side of the cut into `clip`, to judge whether it flows.
    func playJoin(into clip: String) {
        if previewMode == .clip { previewMode = .group }
        selectedClip = clip
        refreshPreview { [weak self] timeline in
            guard let self, let cut = timeline.segments.first(where: { $0.clip == clip })?.start else { return }
            self.seek(to: max(0, cut - 1.5))
            let stop = CMTime(seconds: min(cut + 1.5, timeline.duration - 0.05), preferredTimescale: 90_000)
            self.stopObserver = self.player.addBoundaryTimeObserver(forTimes: [NSValue(time: stop)], queue: .main) { [weak self] in
                MainActor.assumeIsolated {
                    self?.player.pause()
                    self?.clearStop()
                }
            }
            self.player.play()
        }
    }

    private func clearStop() {
        if let stopObserver { player.removeTimeObserver(stopObserver) }
        stopObserver = nil
    }

    func step(_ offset: Int) {
        let order = arrangement.sequence
        guard let current = playingClip ?? selectedClip, let i = order.firstIndex(of: current), order.indices.contains(i + offset) else { return }
        selectedClip = order[i + offset]
        refreshPreview()
    }
}
