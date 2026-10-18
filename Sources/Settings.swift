import Foundation

enum LayoutMode: String {
    /// Thumbnails packed edge to edge, several per row.
    case grid
    /// One photo per row, spanning the full window width (or height).
    case flow
}

enum ScrollAxis: String {
    case vertical
    case horizontal
}

/// Rotates the whole gallery so a laptop can be turned on its side.
/// Named like Preview's Rotate Left / Rotate Right.
enum Rotation: String {
    case none
    case left   // content turned 90° counterclockwise
    case right  // content turned 90° clockwise
}

enum AutoScrollStyle: String {
    /// Glides steadily, like a hand on the scroll wheel.
    case continuous
    /// Moves to the next photo (Flow) or next screenful (Grid) at an interval.
    case stepped
}

/// Everything the user can change about how the gallery looks.
/// Persisted between launches, except rotation, which is situational.
struct ViewSettings: Equatable {
    var mode: LayoutMode = .grid
    var axis: ScrollAxis = .vertical
    /// Photos per row in Grid (per column when scrolling horizontally).
    var columns = 5
    /// Grid crops thumbnails to squares; off shows whole photos in justified rows.
    var squareThumbnails = true
    var rotation: Rotation = .none
    var includeSubfolders = false
    var autoScrollStyle: AutoScrollStyle = .continuous
    var autoScrollSpeed = 4

    static let columnRange = 1...12
    static let speedRange = 1...10

    /// Continuous auto-scroll speed, points per second, for speeds 1...10.
    var continuousSpeed: Double {
        [20, 35, 55, 85, 130, 200, 300, 450, 650, 900][autoScrollSpeed - 1]
    }

    /// Seconds between steps in stepped auto-scroll, for speeds 1...10.
    var stepInterval: Double {
        [10, 8, 6, 5, 4, 3, 2.5, 2, 1.5, 1][autoScrollSpeed - 1]
    }
}

extension ViewSettings {
    private enum Key {
        static let mode = "layoutMode"
        static let axis = "scrollAxis"
        static let columns = "gridColumns"
        static let square = "squareThumbnails"
        static let subfolders = "includeSubfolders"
        static let autoStyle = "autoScrollStyle"
        static let autoSpeed = "autoScrollSpeed"
    }

    static func load(from defaults: UserDefaults = .standard) -> ViewSettings {
        var s = ViewSettings()
        if let raw = defaults.string(forKey: Key.mode), let v = LayoutMode(rawValue: raw) { s.mode = v }
        if let raw = defaults.string(forKey: Key.axis), let v = ScrollAxis(rawValue: raw) { s.axis = v }
        if defaults.object(forKey: Key.columns) != nil {
            s.columns = defaults.integer(forKey: Key.columns).clamped(to: columnRange)
        }
        if defaults.object(forKey: Key.square) != nil { s.squareThumbnails = defaults.bool(forKey: Key.square) }
        s.includeSubfolders = defaults.bool(forKey: Key.subfolders)
        if let raw = defaults.string(forKey: Key.autoStyle), let v = AutoScrollStyle(rawValue: raw) { s.autoScrollStyle = v }
        if defaults.object(forKey: Key.autoSpeed) != nil {
            s.autoScrollSpeed = defaults.integer(forKey: Key.autoSpeed).clamped(to: speedRange)
        }
        return s
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: Key.mode)
        defaults.set(axis.rawValue, forKey: Key.axis)
        defaults.set(columns, forKey: Key.columns)
        defaults.set(squareThumbnails, forKey: Key.square)
        defaults.set(includeSubfolders, forKey: Key.subfolders)
        defaults.set(autoScrollStyle.rawValue, forKey: Key.autoStyle)
        defaults.set(autoScrollSpeed, forKey: Key.autoSpeed)
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}
