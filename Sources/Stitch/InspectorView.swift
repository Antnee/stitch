import StitchCore
import SwiftUI

/// Details of the selected clip, and clips from what looks like the same scene for when nothing links outright.
struct InspectorView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            if let id = model.selectedClip, let clip = model.clip(id) {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(clip.name).font(.headline).lineLimit(2).textSelection(.enabled)
                        Text(details(clip)).font(.callout).foregroundStyle(.secondary)
                        if let original = model.match?.duplicates[id].flatMap({ model.clip($0) }) {
                            Label("Looks like a copy of \(original.name)", systemImage: "doc.on.doc").font(.callout).foregroundStyle(.orange)
                        }
                    }
                    suggestions("Might come next", for: id, after: true)
                    suggestions("Might come before", for: id, after: false)
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func details(_ clip: Clip) -> String {
        let fps = clip.fps.formatted(.number.precision(.fractionLength(0...2)))
        return "\(clip.codec), \(Int(clip.size.width))×\(Int(clip.size.height)), \(fps) fps, \(clip.duration.clock)\(clip.hasAudio ? "" : ", silent")"
    }

    @ViewBuilder private func suggestions(_ heading: String, for id: String, after: Bool) -> some View {
        let order = model.arrangement.groupContaining(id)?.clips ?? []
        let position = order.firstIndex(of: id) ?? 0
        let neighbour = after ? order.dropFirst(position + 1).first : order.prefix(position).last
        let all = (after ? model.match?.suggestions(after: id) : model.match?.suggestions(before: id)) ?? []
        // Clips left out of the sequence can't be joined to anything.
        let present = Set(model.arrangement.sequence)
        let candidates = all.filter { $0.clip != neighbour && present.contains($0.clip) }

        VStack(alignment: .leading, spacing: 8) {
            Text(heading).font(.subheadline.weight(.semibold))
            if let neighbour, model.match?.join(from: after ? id : neighbour, to: after ? neighbour : id)?.isConfident == true {
                Text("Linked to \(model.clip(neighbour)?.name ?? "")").font(.callout).foregroundStyle(.secondary)
            } else if candidates.isEmpty {
                Text("Nothing here looks like the same scene.").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(candidates) { candidate in
                    HStack(spacing: 8) {
                        // The two frames that would meet at the cut.
                        HStack(spacing: 1) {
                            FrameImage(image: model.clips[after ? id : candidate.clip]?.lastFrame)
                            FrameImage(image: model.clips[after ? candidate.clip : id]?.firstFrame)
                        }
                        .frame(width: 108, height: 40).clipShape(.rect(cornerRadius: 4))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(model.clip(candidate.clip)?.name ?? "").lineLimit(1).truncationMode(.middle)
                            Text(candidate.join.isConfident ? "Continues" : candidate.join.look < 0.35 ? "Very similar scene" : "Similar scene")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Button("Join") {
                            if after { model.join(id, candidate.clip) } else { model.join(candidate.clip, id) }
                        }
                        .controlSize(.small)
                    }
                    .contentShape(.rect)
                }
            }
        }
    }
}
