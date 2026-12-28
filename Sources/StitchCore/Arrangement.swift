import Foundation

public struct ClipGroup: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var clips: [String]

    public init(id: UUID = UUID(), clips: [String]) {
        self.id = id
        self.clips = clips
    }
}

/// Where a dragged item will land. Indexes count the gaps as they are before the item is lifted out.
public enum DropTarget: Equatable, Sendable {
    case intoGroup(UUID, index: Int)
    case betweenGroups(Int)
}

/// The user's ordering: groups in sequence, clips in order within each group.
public struct Arrangement: Codable, Equatable, Sendable {
    public var groups: [ClipGroup]

    public init(groups: [ClipGroup] = []) { self.groups = groups }
    public init(chunks: [[String]]) { groups = chunks.map { ClipGroup(clips: $0) } }

    public var sequence: [String] { groups.flatMap(\.clips) }

    public func group(_ id: UUID) -> ClipGroup? { groups.first { $0.id == id } }

    public func groupContaining(_ clip: String) -> ClipGroup? { groups.first { $0.clips.contains(clip) } }

    private func locate(_ clip: String) -> (group: Int, index: Int)? {
        for (g, group) in groups.enumerated() {
            if let i = group.clips.firstIndex(of: clip) { return (g, i) }
        }
        return nil
    }

    public mutating func moveClip(_ clip: String, to target: DropTarget) {
        guard let from = locate(clip) else { return }
        switch target {
        case .intoGroup(let id, var index):
            guard let destination = groups.firstIndex(where: { $0.id == id }) else { return }
            groups[from.group].clips.remove(at: from.index)
            if destination == from.group && from.index < index { index -= 1 }
            groups[destination].clips.insert(clip, at: min(max(index, 0), groups[destination].clips.count))
            groups.removeAll { $0.clips.isEmpty }
        case .betweenGroups(var index):
            // A clip that is already on its own keeps its group, so its identity survives the move.
            if groups[from.group].clips.count == 1 { return moveGroup(groups[from.group].id, to: index) }
            groups[from.group].clips.remove(at: from.index)
            index = min(max(index, 0), groups.count)
            groups.insert(ClipGroup(clips: [clip]), at: index)
        }
    }

    public mutating func moveGroup(_ id: UUID, to index: Int) {
        guard let from = groups.firstIndex(where: { $0.id == id }) else { return }
        let group = groups.remove(at: from)
        let adjusted = from < index ? index - 1 : index
        groups.insert(group, at: min(max(adjusted, 0), groups.count))
    }

    /// Puts all of `second` straight after `first`, as one group in `first`'s place.
    public mutating func join(_ first: UUID, _ second: UUID) {
        guard first != second, let tail = group(second), let i = groups.firstIndex(where: { $0.id == first }) else { return }
        groups[i].clips += tail.clips
        groups.removeAll { $0.id == second }
    }

    /// Cuts a group in two so that `clip` starts the second part.
    public mutating func split(before clip: String) {
        guard let at = locate(clip), at.index > 0 else { return }
        let rest = Array(groups[at.group].clips[at.index...])
        groups[at.group].clips.removeSubrange(at.index...)
        groups.insert(ClipGroup(clips: rest), at: at.group + 1)
    }

    /// Breaks a group into single clips, in place.
    public mutating func separate(_ id: UUID) {
        guard let i = groups.firstIndex(where: { $0.id == id }) else { return }
        groups.replaceSubrange(i...i, with: groups[i].clips.map { ClipGroup(clips: [$0]) })
    }

    public mutating func remove(_ clip: String) {
        guard let at = locate(clip) else { return }
        groups[at.group].clips.remove(at: at.index)
        groups.removeAll { $0.clips.isEmpty }
    }

    /// Fits a saved arrangement to the files that exist now: missing clips drop out, new ones go at the end.
    public func reconciled(with available: [String]) -> Arrangement {
        let known = Set(available)
        var seen = Set<String>()
        var result = groups.map { ClipGroup(id: $0.id, clips: $0.clips.filter { known.contains($0) && seen.insert($0).inserted }) }
        result.removeAll { $0.clips.isEmpty }
        result += available.filter { !seen.contains($0) }.map { ClipGroup(clips: [$0]) }
        return Arrangement(groups: result)
    }
}
