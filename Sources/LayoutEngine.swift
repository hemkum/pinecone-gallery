import CoreGraphics
import Foundation

/// Pure geometry for every gallery layout. No AppKit, so it is unit-testable.
///
/// All layouts are computed as if scrolling vertically. A horizontal layout is
/// the vertical layout of the transposed problem (swap width/height, invert
/// aspect ratios), transposed back. Frames come out sorted along the scroll
/// axis, which lets visible-range queries use binary search.
enum LayoutStyle: Equatable {
    /// Square cells, `columns` per row.
    case squareGrid(columns: Int)
    /// Uncropped photos in rows of equal height that exactly fill the width.
    /// `columns` sets the target row height (as if photos were square).
    case justifiedGrid(columns: Int)
    /// One photo per row at full width.
    case flow
}

struct LayoutResult {
    var frames: [CGRect] = []
    var contentSize: CGSize = .zero
}

enum LayoutEngine {
    /// - Parameters:
    ///   - aspects: width / height of each photo, in display order.
    ///   - viewport: visible size of the scroll view.
    ///   - spacing: gap between photos, in points.
    ///   - scale: backing scale factor; edges are snapped to device pixels so
    ///     neighbouring photos never show seams or overlap.
    static func layout(
        aspects: [CGFloat], style: LayoutStyle, vertical: Bool,
        viewport: CGSize, spacing: CGFloat, scale: CGFloat
    ) -> LayoutResult {
        let cross = vertical ? viewport.width : viewport.height
        guard cross > 0, !aspects.isEmpty else {
            return LayoutResult(frames: [], contentSize: vertical
                ? CGSize(width: max(viewport.width, 0), height: 0)
                : CGSize(width: 0, height: max(viewport.height, 0)))
        }
        let oriented = vertical ? aspects : aspects.map { 1 / sanitize($0) }
        let snap = Snapper(scale: max(scale, 1))
        var result: LayoutResult
        switch style {
        case .squareGrid(let columns):
            result = squareGrid(count: oriented.count, columns: max(columns, 1), width: cross, gap: spacing, snap: snap)
        case .justifiedGrid(let columns):
            result = justified(aspects: oriented, columns: max(columns, 1), width: cross, gap: spacing, snap: snap)
        case .flow:
            result = flow(aspects: oriented, width: cross, gap: spacing, snap: snap)
        }
        if !vertical {
            result.frames = result.frames.map { CGRect(x: $0.minY, y: $0.minX, width: $0.height, height: $0.width) }
            result.contentSize = CGSize(width: result.contentSize.height, height: result.contentSize.width)
        }
        return result
    }

    /// Indexes of frames intersecting `range` along the scroll axis.
    /// Relies on frames being sorted, with ends never decreasing.
    static func indexRange(frames: [CGRect], vertical: Bool, from start: CGFloat, to end: CGFloat) -> Range<Int> {
        let lo = firstIndex(frames.count) { (vertical ? frames[$0].maxY : frames[$0].maxX) > start }
        let hi = firstIndex(frames.count) { (vertical ? frames[$0].minY : frames[$0].minX) >= end }
        return lo < hi ? lo..<hi : lo..<lo
    }

    // MARK: - Layouts (vertical scrolling)

    private static func squareGrid(count: Int, columns: Int, width: CGFloat, gap: CGFloat, snap: Snapper) -> LayoutResult {
        let n = CGFloat(columns)
        let side = max((width - gap * (n - 1)) / n, 1)
        var frames = [CGRect]()
        frames.reserveCapacity(count)
        for i in 0..<count {
            let col = CGFloat(i % columns)
            let row = CGFloat(i / columns)
            let x0 = snap(col * (side + gap))
            let x1 = (i % columns == columns - 1) ? width : snap(col * (side + gap) + side)
            let y0 = snap(row * (side + gap))
            let y1 = snap(row * (side + gap) + side)
            frames.append(CGRect(x: x0, y: y0, width: max(x1 - x0, 0), height: y1 - y0))
        }
        let rows = CGFloat((count + columns - 1) / columns)
        return LayoutResult(frames: frames, contentSize: CGSize(width: width, height: snap(rows * (side + gap) - gap)))
    }

    private static func justified(aspects: [CGFloat], columns: Int, width: CGFloat, gap: CGFloat, snap: Snapper) -> LayoutResult {
        let n = CGFloat(columns)
        let target = max((width - gap * (n - 1)) / n, 1)
        var frames = [CGRect](repeating: .zero, count: aspects.count)
        var y: CGFloat = 0
        var start = 0
        while start < aspects.count {
            var end = start
            var sum: CGFloat = 0
            var height = target
            var full = false
            while end < aspects.count {
                let a = sanitize(aspects[end])
                let items = CGFloat(end - start + 1)
                if (sum + a) * target + gap * (items - 1) < width {
                    sum += a
                    end += 1
                    continue
                }
                // Adding this photo fills the row. Keep it, or stop just
                // before it, whichever leaves the row closer to the target height.
                let withIt = (width - gap * (items - 1)) / (sum + a)
                if end > start {
                    let without = (width - gap * (items - 2)) / sum
                    if without <= 2 * target, abs(log(without / target)) < abs(log(withIt / target)) {
                        height = without
                        full = true
                        break
                    }
                }
                sum += a
                end += 1
                height = withIt
                full = true
                break
            }
            if !full {
                // Last, partial row: keep the target height, unless even that overflows.
                let natural = sum * target + gap * CGFloat(end - start - 1)
                height = natural > width ? (width - gap * CGFloat(end - start - 1)) / sum : target
            }
            let y0 = snap(y)
            let y1 = snap(y + height)
            var x: CGFloat = 0
            for i in start..<end {
                let w = sanitize(aspects[i]) * height
                let x0 = snap(x)
                let x1 = (full && i == end - 1) ? width : snap(x + w)
                frames[i] = CGRect(x: x0, y: y0, width: max(x1 - x0, 0), height: y1 - y0)
                x += w + gap
            }
            y += height + gap
            start = end
        }
        return LayoutResult(frames: frames, contentSize: CGSize(width: width, height: snap(max(y - gap, 0))))
    }

    private static func flow(aspects: [CGFloat], width: CGFloat, gap: CGFloat, snap: Snapper) -> LayoutResult {
        var frames = [CGRect]()
        frames.reserveCapacity(aspects.count)
        var y: CGFloat = 0
        for a in aspects {
            let h = width / sanitize(a)
            let y0 = snap(y)
            let y1 = max(snap(y + h), y0 + 1 / snap.scale)
            frames.append(CGRect(x: 0, y: y0, width: width, height: y1 - y0))
            y += h + gap
        }
        return LayoutResult(frames: frames, contentSize: CGSize(width: width, height: snap(max(y - gap, 0))))
    }

    // MARK: - Helpers

    /// Keeps absurd or missing dimensions from producing zero or infinite sizes.
    private static func sanitize(_ aspect: CGFloat) -> CGFloat {
        guard aspect.isFinite, aspect > 0 else { return 1 }
        return min(max(aspect, 1 / 50), 50)
    }

    private static func firstIndex(_ count: Int, where predicate: (Int) -> Bool) -> Int {
        var lo = 0, hi = count
        while lo < hi {
            let mid = (lo + hi) / 2
            if predicate(mid) { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }

    private struct Snapper {
        let scale: CGFloat
        func callAsFunction(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
    }
}
