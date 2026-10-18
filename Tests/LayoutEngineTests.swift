import CoreGraphics
import Foundation

// Invariant tests for LayoutEngine. Run with `make test`.
// Plain executable instead of XCTest so it works with Command Line Tools alone.

@main
struct LayoutEngineTests {
    static var failures = 0
    static var checks = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: @autoclosure () -> String) {
        checks += 1
        if !condition() {
            failures += 1
            if failures <= 25 { print("FAIL: \(message())") }
        }
    }

    static let aspectSamples: [CGFloat] = [1.5, 0.667, 1.333, 0.75, 1.778, 0.5625, 1, 4, 0.333, 1.25, 13.3, 0.08]

    static func aspects(_ count: Int, seed: Int) -> [CGFloat] {
        var rng = SplitMix(seed: UInt64(seed))
        return (0..<count).map { _ in aspectSamples[Int(rng.next() % UInt64(aspectSamples.count))] }
    }

    static func main() {
        testEmptyAndTiny()
        for vertical in [true, false] {
            for scale in [1.0, 2.0] as [CGFloat] {
                for size in [CGSize(width: 1100, height: 760), CGSize(width: 487, height: 311), CGSize(width: 2560, height: 1400)] {
                    for columns in [1, 2, 3, 5, 12] {
                        let a = aspects(503, seed: columns * 31 + Int(size.width))
                        checkSquare(a, columns: columns, vertical: vertical, viewport: size, scale: scale)
                        checkJustified(a, columns: columns, vertical: vertical, viewport: size, scale: scale)
                    }
                    checkFlow(aspects(200, seed: Int(size.height)), vertical: vertical, viewport: size, scale: scale)
                }
            }
        }
        testIndexRange()
        print(failures == 0 ? "PASS: \(checks) checks" : "FAILED: \(failures) of \(checks) checks")
        exit(failures == 0 ? 0 : 1)
    }

    static func run(_ a: [CGFloat], _ style: LayoutStyle, _ vertical: Bool, _ viewport: CGSize, _ scale: CGFloat, gap: CGFloat) -> LayoutResult {
        LayoutEngine.layout(aspects: a, style: style, vertical: vertical, viewport: viewport, spacing: gap, scale: scale)
    }

    static func cross(_ r: CGRect, _ vertical: Bool) -> (CGFloat, CGFloat) { vertical ? (r.minX, r.maxX) : (r.minY, r.maxY) }
    static func along(_ r: CGRect, _ vertical: Bool) -> (CGFloat, CGFloat) { vertical ? (r.minY, r.maxY) : (r.minX, r.maxX) }

    static func checkCommon(_ r: LayoutResult, count: Int, vertical: Bool, viewport: CGSize, scale: CGFloat, label: String) {
        expect(r.frames.count == count, "\(label): frame count \(r.frames.count) != \(count)")
        let crossLength = vertical ? viewport.width : viewport.height
        let contentCross = vertical ? r.contentSize.width : r.contentSize.height
        let contentAlong = vertical ? r.contentSize.height : r.contentSize.width
        expect(abs(contentCross - crossLength) < 0.001, "\(label): content cross \(contentCross) != viewport \(crossLength)")
        var lastStart: CGFloat = -1, lastEnd: CGFloat = -1
        for (i, f) in r.frames.enumerated() {
            expect(f.width > 0 && f.height > 0, "\(label): item \(i) empty \(f)")
            let (c0, c1) = cross(f, vertical)
            expect(c0 >= -0.001 && c1 <= crossLength + 0.001, "\(label): item \(i) outside cross bounds \(f)")
            let (s, e) = along(f, vertical)
            expect(e <= contentAlong + 0.001, "\(label): item \(i) beyond content end")
            expect(s >= lastStart - 0.001 && e >= lastEnd - 0.001, "\(label): item \(i) not sorted")
            lastStart = s; lastEnd = e
            for v in [f.minX, f.minY, f.maxX, f.maxY] {
                expect(abs((v * scale).rounded() - v * scale) < 0.001, "\(label): item \(i) edge \(v) off pixel grid")
            }
        }
        // No overlaps between neighbours (checking a window is enough: frames are sorted).
        for i in 0..<r.frames.count {
            for j in (i + 1)..<min(i + 30, r.frames.count) {
                let inter = r.frames[i].intersection(r.frames[j])
                expect(inter.isNull || inter.width * inter.height < 0.0001, "\(label): items \(i) and \(j) overlap")
            }
        }
    }

    static func checkSquare(_ a: [CGFloat], columns: Int, vertical: Bool, viewport: CGSize, scale: CGFloat) {
        let label = "square c\(columns) v\(vertical) s\(scale) \(viewport)"
        let r = run(a, .squareGrid(columns: columns), vertical, viewport, scale, gap: 2)
        checkCommon(r, count: a.count, vertical: vertical, viewport: viewport, scale: scale, label: label)
        let first = r.frames[0]
        for (i, f) in r.frames.enumerated() {
            expect(abs(f.width - first.width) <= 1.01 && abs(f.height - first.height) <= 1.01, "\(label): item \(i) not uniform \(f) vs \(first)")
            expect(abs(f.width - f.height) <= 1.01, "\(label): item \(i) not square \(f)")
        }
        // Each full row spans the whole cross axis.
        let crossLength = vertical ? viewport.width : viewport.height
        for i in stride(from: columns - 1, to: r.frames.count, by: columns) {
            expect(abs(cross(r.frames[i], vertical).1 - crossLength) < 0.001, "\(label): row ending at \(i) does not reach edge")
        }
    }

    static func checkJustified(_ a: [CGFloat], columns: Int, vertical: Bool, viewport: CGSize, scale: CGFloat) {
        let label = "justified c\(columns) v\(vertical) s\(scale) \(viewport)"
        let r = run(a, .justifiedGrid(columns: columns), vertical, viewport, scale, gap: 2)
        checkCommon(r, count: a.count, vertical: vertical, viewport: viewport, scale: scale, label: label)
        let crossLength = vertical ? viewport.width : viewport.height
        // Group into rows by start position; every row but the last fills the cross axis.
        var rows: [[Int]] = []
        for (i, f) in r.frames.enumerated() {
            if let last = rows.last?.last, along(r.frames[last], vertical).0 == along(f, vertical).0 {
                rows[rows.count - 1].append(i)
            } else {
                rows.append([i])
            }
        }
        for (k, row) in rows.enumerated() {
            let lengths = row.map { along(r.frames[$0], vertical) }
            expect(Set(lengths.map { $0.1 }).count == 1, "\(label): row \(k) uneven")
            if k < rows.count - 1 {
                expect(abs(cross(r.frames[row.last!], vertical).1 - crossLength) < 0.001, "\(label): row \(k) does not fill")
            }
            // Photos keep their aspect ratio (within rounding).
            for i in row {
                let f = r.frames[i]
                let shown = f.width / f.height
                let want = min(max(a[i], 1 / 50), 50)
                let slack = 2 / min(f.width, f.height) + 0.02
                expect(abs(shown / want - 1) < slack, "\(label): item \(i) aspect \(shown) vs \(want)")
            }
        }
    }

    static func checkFlow(_ a: [CGFloat], vertical: Bool, viewport: CGSize, scale: CGFloat) {
        let label = "flow v\(vertical) s\(scale) \(viewport)"
        let r = run(a, .flow, vertical, viewport, scale, gap: 0)
        checkCommon(r, count: a.count, vertical: vertical, viewport: viewport, scale: scale, label: label)
        let crossLength = vertical ? viewport.width : viewport.height
        for i in 1..<r.frames.count {
            expect(along(r.frames[i], vertical).0 == along(r.frames[i - 1], vertical).1, "\(label): gap or overlap before \(i)")
        }
        for (i, f) in r.frames.enumerated() {
            let (c0, c1) = cross(f, vertical)
            expect(c0 == 0 && abs(c1 - crossLength) < 0.001, "\(label): item \(i) not full width")
        }
    }

    static func testEmptyAndTiny() {
        let empty = LayoutEngine.layout(aspects: [], style: .flow, vertical: true, viewport: CGSize(width: 500, height: 400), spacing: 0, scale: 2)
        expect(empty.frames.isEmpty && empty.contentSize.height == 0, "empty layout")
        let zero = LayoutEngine.layout(aspects: [1, 2], style: .squareGrid(columns: 3), vertical: true, viewport: .zero, spacing: 2, scale: 2)
        expect(zero.frames.isEmpty, "zero viewport yields no frames")
        let bad = LayoutEngine.layout(aspects: [0, .nan, .infinity, -3], style: .justifiedGrid(columns: 3), vertical: true, viewport: CGSize(width: 600, height: 400), spacing: 2, scale: 2)
        expect(bad.frames.count == 4 && bad.frames.allSatisfy { $0.width > 0 && $0.height > 0 }, "degenerate aspects handled")
        let one = LayoutEngine.layout(aspects: [20], style: .justifiedGrid(columns: 4), vertical: true, viewport: CGSize(width: 800, height: 600), spacing: 2, scale: 2)
        expect(one.frames[0].width <= 800, "single panorama fits width")
    }

    static func testIndexRange() {
        let a = aspects(1000, seed: 7)
        for vertical in [true, false] {
            let r = LayoutEngine.layout(aspects: a, style: .justifiedGrid(columns: 4), vertical: vertical, viewport: CGSize(width: 900, height: 700), spacing: 2, scale: 2)
            let length = vertical ? r.contentSize.height : r.contentSize.width
            var rng = SplitMix(seed: 99)
            for _ in 0..<200 {
                let start = CGFloat(rng.next() % UInt64(max(Int(length), 1)))
                let end = start + 700
                let got = LayoutEngine.indexRange(frames: r.frames, vertical: vertical, from: start, to: end)
                let want = r.frames.indices.filter { i in
                    let (s, e) = along(r.frames[i], vertical)
                    return e > start && s < end
                }
                expect(Array(got) == want, "indexRange v\(vertical) [\(start), \(end)) got \(got) want \(want.first ?? -1)...\(want.last ?? -1)")
            }
        }
    }
}

struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
