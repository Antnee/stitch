import SwiftUI

/// Lays views out like words on a page. Rows align along the bottom, so tiles line up even when one card has a header.
struct FlowLayout: Layout {
    var spacing: CGFloat
    var lineSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, arrange(subviews, width: bounds.width).frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var row = 0..<0
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0

        func finishRow() {
            for i in row { frames[i].origin.y = y + rowHeight - frames[i].height }
            y += rowHeight
        }

        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
            // Half a point of tolerance, so rounding never pushes the last tile onto a new row.
            if x > 0 && x + size.width > width + 0.5 {
                finishRow()
                y += lineSpacing
                row = frames.count..<frames.count
                x = 0
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: 0), size: size))
            row = row.lowerBound..<frames.count
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x + size.width)
            x += size.width + spacing
        }
        finishRow()
        return (frames, CGSize(width: widest, height: y))
    }
}
