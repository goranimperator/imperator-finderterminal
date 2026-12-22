import Foundation

/// One edge being dragged: the way from what the mouse has moved to the extent the terminal gets.
///
/// Whole points only: fractional geometry leaves a blurred seam between the two windows, and
/// collapses a fullscreen space outright. What cannot be applied yet is kept for the rest of the
/// drag, both the fraction of a point, so a slow drag still tracks, and the way the mouse has gone
/// past the smallest or largest extent, so the edge meets the mouse again where it left it.
///
/// A new drag starts from a new value. A fraction left behind used to keep the follow tick awake,
/// asking Finder for its frame 62 times a second, and the way past a limit had to be dragged back
/// before the next drag moved anything.
struct EdgeDrag {
    /// The mouse has moved since `extent` was last asked for.
    private(set) var moved = false
    private var rest: CGFloat = 0

    mutating func add(_ delta: CGFloat) {
        rest += delta
        moved = true
    }

    /// The extent to take now, or nil when the edge stays where it is.
    mutating func extent(from current: CGFloat, atLeast smallest: CGFloat,
                         atMost largest: CGFloat) -> CGFloat? {
        guard moved else { return nil }
        moved = false
        let wanted = max(smallest, min(current + rest, largest)).rounded()
        guard wanted != current else { return nil }
        rest -= wanted - current
        return wanted
    }
}
