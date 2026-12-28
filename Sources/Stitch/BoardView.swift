import StitchCore
import SwiftUI

private enum Metrics {
    static let boardPadding: CGFloat = 22
    static let cardSpacing: CGFloat = 26
    static let cardPadding: CGFloat = 10
    static let tileSpacing: CGFloat = 14
}

enum DragItem: Equatable {
    case clip(String)
    case group(UUID)
}

/// Where everything is on screen. A plain class, because recording a frame must not trigger another layout.
@MainActor private final class FrameStore {
    var cards: [UUID: CGRect] = [:]
    var tiles: [String: CGRect] = [:]

    func resolver(_ arrangement: Arrangement) -> DropResolver {
        DropResolver(cards: arrangement.groups.compactMap { group in
            cards[group.id].map { DropResolver.Card(group: group.id, frame: $0, tiles: group.clips.compactMap { tiles[$0] }) }
        })
    }
}

struct BoardView: View {
    @Environment(AppModel.self) private var model
    let thumbnailHeight: CGFloat

    @State private var frames = FrameStore()
    @State private var dragged: DragItem?
    @State private var pointer = CGPoint.zero          // in the visible area
    @State private var target: DropTarget?
    @State private var scroll = ScrollPosition()
    @State private var visible = CGRect.zero           // in the scrolled content
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            FlowLayout(spacing: Metrics.cardSpacing, lineSpacing: 20) {
                ForEach(model.arrangement.groups) { group in
                    GroupCard(
                        group: group, thumbnailHeight: thumbnailHeight, dragged: dragged, isTarget: isTarget(group),
                        onDrag: drag, onDrop: drop, onTileFrame: { frames.tiles[$0] = $1 })
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("board")) } action: { frames.cards[group.id] = $0 }
                }
            }
            .padding(Metrics.boardPadding)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .overlay(alignment: .topLeading) { insertionMark }
            .coordinateSpace(.named("board"))
        }
        .scrollPosition($scroll)
        .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { visible = $1 }
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { contentHeight = $1 }
        .coordinateSpace(.named("viewport"))
        #if DEBUG
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { DebugDriver.viewport = $0 }
        .onAppear {
            DebugDriver.locate = { item in
                let frame = switch item {
                case .clip(let id): frames.tiles[id]
                case .group(let id): frames.cards[id]
                }
                return frame?.offsetBy(dx: -visible.minX, dy: -visible.minY)
            }
        }
        #endif
        .overlay(alignment: .topLeading) { ghost }
        .background(Color(nsColor: .underPageBackgroundColor))
        .task(id: dragged) { await autoscroll() }
    }

    // MARK: Dragging

    private var contentPoint: CGPoint { CGPoint(x: pointer.x + visible.minX, y: pointer.y + visible.minY) }

    private func drag(_ item: DragItem, _ value: DragGesture.Value) {
        dragged = item
        pointer = value.location
        updateTarget()
    }

    private func updateTarget() {
        let resolver = frames.resolver(model.arrangement)
        switch dragged {
        case .clip: target = resolver.targetForClip(at: contentPoint)
        case .group: target = resolver.targetForGroup(at: contentPoint)
        case nil: target = nil
        }
    }

    private func drop() {
        defer { dragged = nil; target = nil }
        // Letting go outside the board cancels.
        guard let target, let dragged, CGRect(origin: .zero, size: visible.size).insetBy(dx: -8, dy: -8).contains(pointer) else { return }
        withAnimation(.snappy(duration: 0.25)) {
            model.edit { arrangement in
                switch (dragged, target) {
                case (.clip(let id), _): arrangement.moveClip(id, to: target)
                case (.group(let id), .betweenGroups(let index)): arrangement.moveGroup(id, to: index)
                case (.group, .intoGroup): break
                }
            }
        }
    }

    /// Scrolls while an item is held near the top or bottom edge, faster the closer it gets.
    private func autoscroll() async {
        guard dragged != nil else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(16))
            let edge: CGFloat = 48
            let pull = pointer.y < edge ? pointer.y - edge : max(0, pointer.y - (visible.height - edge))
            let limit = max(0, contentHeight - visible.height)
            let y = min(max(visible.minY + min(max(pull, -edge), edge) * 0.35, 0), limit)
            if pull != 0, abs(y - visible.minY) > 0.1 {
                scroll.scrollTo(y: y)
                updateTarget()
            }
        }
    }

    private func isTarget(_ group: ClipGroup) -> Bool {
        if case .intoGroup(let id, _) = target { return id == group.id }
        return false
    }

    /// The bar showing where the item will land.
    @ViewBuilder private var insertionMark: some View {
        if let mark = markFrame {
            Capsule().fill(Color.accentColor)
                .frame(width: 4, height: mark.height)
                .offset(x: mark.midX - 2, y: mark.minY)
                .allowsHitTesting(false)
        }
    }

    private var markFrame: CGRect? {
        let groups = model.arrangement.groups
        func bar(before: CGRect?, after: CGRect?, gap: CGFloat) -> CGRect? {
            // At a row break the gap has two ends. Show the one nearer the pointer.
            let options = [
                before.map { CGRect(x: $0.minX - gap / 2, y: $0.minY, width: 0, height: $0.height) },
                after.map { CGRect(x: $0.maxX + gap / 2, y: $0.minY, width: 0, height: $0.height) },
            ].compactMap { $0 }
            return options.min { abs($0.midY - contentPoint.y) < abs($1.midY - contentPoint.y) }
        }
        switch target {
        case .intoGroup(let id, let index):
            guard let clips = model.arrangement.group(id)?.clips else { return nil }
            return bar(
                before: index < clips.count ? frames.tiles[clips[index]] : nil,
                after: index > 0 ? frames.tiles[clips[index - 1]] : nil, gap: Metrics.tileSpacing)
        case .betweenGroups(let index):
            return bar(
                before: index < groups.count ? frames.cards[groups[index].id] : nil,
                after: index > 0 ? frames.cards[groups[index - 1].id] : nil, gap: Metrics.cardSpacing)
        case nil: return nil
        }
    }

    /// The item under the pointer while dragging.
    @ViewBuilder private var ghost: some View {
        if let dragged {
            Group {
                switch dragged {
                case .clip(let id): ClipThumbnails(id: id, height: thumbnailHeight * 0.8)
                case .group(let id):
                    if let group = model.arrangement.group(id) {
                        VStack(alignment: .leading, spacing: 5) {
                            ClipThumbnails(id: group.clips[0], height: thumbnailHeight * 0.8)
                            Text("\(model.title(of: group)), \(group.clips.count) clips").font(.caption).lineLimit(1)
                        }
                        .padding(7).background(.regularMaterial, in: .rect(cornerRadius: 8))
                    }
                }
            }
            .shadow(radius: 8, y: 3).opacity(0.92)
            .offset(x: pointer.x + 10, y: pointer.y + 8)
            .allowsHitTesting(false)
        }
    }
}

// MARK: - Cards and tiles

private struct GroupCard: View {
    @Environment(AppModel.self) private var model
    let group: ClipGroup
    let thumbnailHeight: CGFloat
    let dragged: DragItem?
    let isTarget: Bool
    let onDrag: (DragItem, DragGesture.Value) -> Void
    let onDrop: () -> Void
    let onTileFrame: (String, CGRect) -> Void

    private var isGroup: Bool { group.clips.count > 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if isGroup { header }
            FlowLayout(spacing: Metrics.tileSpacing, lineSpacing: 10) {
                ForEach(Array(group.clips.enumerated()), id: \.element) { index, id in
                    ClipTile(id: id, group: group, thumbnailHeight: thumbnailHeight, isDragged: dragged == .clip(id))
                        .overlay(alignment: .leading) {
                            if index > 0 { JoinBadge(from: group.clips[index - 1], to: id).offset(x: -(Metrics.tileSpacing / 2 + 10), y: -9) }
                        }
                        .gesture(dragGesture(.clip(id)))
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("board")) } action: { onTileFrame(id, $0) }
                }
            }
        }
        .padding(Metrics.cardPadding)
        .background {
            RoundedRectangle(cornerRadius: 10)
                .fill(isGroup ? AnyShapeStyle(Color(nsColor: .controlBackgroundColor)) : AnyShapeStyle(.clear))
                .shadow(color: .black.opacity(isGroup ? 0.12 : 0), radius: 2, y: 1)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isTarget ? Color.accentColor : Color.primary.opacity(isGroup ? 0.12 : 0), lineWidth: isTarget ? 2 : 1)
        }
        .contentShape(.rect(cornerRadius: 10))
        // The whole card is a handle for the group; tiles inside take the drag first.
        .gesture(dragGesture(isGroup ? .group(group.id) : .clip(group.clips[0])))
        .opacity(dragged == .group(group.id) ? 0.35 : 1)
    }

    private func dragGesture(_ item: DragItem) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named("viewport"))
            .onChanged { onDrag(item, $0) }
            .onEnded { _ in onDrop() }
    }

    private var header: some View {
        HStack(spacing: 7) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
            Text(model.title(of: group)).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
            Text("\(group.clips.count) clips, \(model.duration(of: group.clips).clock)").foregroundStyle(.secondary).monospacedDigit().fixedSize()
            Button("Play group", systemImage: "play.fill") { model.playGroup(group) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help("Play this group")
        }
        .font(.callout)
        .frame(maxWidth: (thumbnailHeight * 8 / 3) * 2 + Metrics.tileSpacing, alignment: .leading)
        .fixedSize(horizontal: true, vertical: false)
        .contextMenu {
            Button("Play Group") { model.playGroup(group) }
            Button("Join with Next Group") { joinWithNext() }.disabled(model.arrangement.groups.last?.id == group.id)
            Button("Separate into Single Clips") { model.edit { $0.separate(group.id) } }
        }
    }

    private func joinWithNext() {
        let groups = model.arrangement.groups
        guard let i = groups.firstIndex(where: { $0.id == group.id }), i + 1 < groups.count else { return }
        model.edit { $0.join(group.id, groups[i + 1].id) }
    }
}

private struct ClipTile: View {
    @Environment(AppModel.self) private var model
    let id: String
    let group: ClipGroup
    let thumbnailHeight: CGFloat
    let isDragged: Bool

    var body: some View {
        let clip = model.clip(id)
        let isPlaying = model.playingClip == id
        VStack(alignment: .leading, spacing: 4) {
            ClipThumbnails(id: id, height: thumbnailHeight)
                .overlay {
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(Color.accentColor, lineWidth: model.selectedClip == id ? 3 : isPlaying ? 1.5 : 0)
                }
            HStack(spacing: 4) {
                if isPlaying { Image(systemName: "play.fill").font(.system(size: 8)).foregroundStyle(Color.accentColor) }
                Text(clip?.name ?? "").lineLimit(1).truncationMode(.middle)
                if model.match?.duplicates[id] != nil {
                    Image(systemName: "doc.on.doc").foregroundStyle(.orange).help("Looks like a copy of another clip")
                }
                Spacer(minLength: 4)
                Text(clip?.duration.clock ?? "").foregroundStyle(.secondary).monospacedDigit()
            }
            .font(.caption)
        }
        .frame(width: ClipThumbnails.width(model.clips[id], height: thumbnailHeight))
        .contentShape(.rect)
        .opacity(isDragged ? 0.3 : 1)
        .onTapGesture {
            if NSApp.currentEvent?.clickCount == 2 { model.play(id) } else { model.selectedClip = id }
        }
        .help("First frame on the left, last frame on the right. Double-click to play.")
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .contextMenu { menu }
    }

    @ViewBuilder private var menu: some View {
        Button("Play") { model.play(id) }
        if group.clips.count > 1 {
            Divider()
            Button("Move Out of Group") {
                model.edit { arrangement in
                    guard let i = arrangement.groups.firstIndex(where: { $0.id == group.id }) else { return }
                    arrangement.moveClip(id, to: .betweenGroups(i + 1))
                }
            }
            Button("Split Group Before This Clip") { model.edit { $0.split(before: id) } }.disabled(group.clips.first == id)
        }
        Divider()
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: id)]) }
        Button("Leave Out of Sequence") { model.edit { $0.remove(id) } }
    }
}

/// A clip's first and last frames side by side, so neighbouring tiles show the two pictures that meet at the cut.
struct ClipThumbnails: View {
    @Environment(AppModel.self) private var model
    let id: String
    let height: CGFloat

    static func width(_ clip: AnalyzedClip?, height: CGFloat) -> CGFloat {
        guard let size = clip?.clip.size, size.height > 0 else { return height * 8 / 3 }
        return (height * min(max(size.width / size.height, 0.5), 2.4) * 2).rounded() + 1
    }

    var body: some View {
        let clip = model.clips[id]
        HStack(spacing: 1) {
            FrameImage(image: clip?.firstFrame)
            FrameImage(image: clip?.lastFrame)
        }
        .frame(width: Self.width(clip, height: height), height: height)
        .clipShape(.rect(cornerRadius: 5))
    }
}

struct FrameImage: View {
    let image: CGImage?

    var body: some View {
        Color.black.overlay {
            if let image { Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fill) }
        }
        .clipped()
    }
}

/// Marks a cut inside a group: found by the matcher, or put there by hand. Click to watch the cut.
private struct JoinBadge: View {
    @Environment(AppModel.self) private var model
    let from: String, to: String

    var body: some View {
        let linked = model.match?.join(from: from, to: to)?.isConfident == true
        Button { model.playJoin(into: to) } label: {
            Image(systemName: linked ? "link" : "hand.draw")
                .font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(linked ? Color.green.mix(with: .black, by: 0.25) : Color.orange.mix(with: .black, by: 0.15), in: .circle)
                .overlay { Circle().strokeBorder(Color(nsColor: .controlBackgroundColor), lineWidth: 1.5) }
        }
        .buttonStyle(.plain)
        .help(linked ? "The picture continues across this cut. Click to watch it." : "Placed by hand; the picture doesn’t clearly continue. Click to watch the cut.")
        .accessibilityLabel(linked ? "Matched cut. Play it." : "Cut placed by hand. Play it.")
    }
}
