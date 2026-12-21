import AppKit

/// The app's glyph, used by the menu bar item and by the panel header.
///
/// The frame is Imperator WidgetClock's, drawn with its formula (16 x 12 pt at
/// (1, 3) on an 18 pt canvas, 1.125 pt stroke, 1.7 pt outer radius), the same one
/// Imperator HotCorners uses, so the three icons share one silhouette. Inside it
/// sits a `>_` prompt in the top left corner, stroked at the frame's own width.
/// Brandbook 8.1: 18 x 18 pt, template, `.squareLength` item.
///
/// `nonisolated`: AppKit may call an image's drawing handler on any thread, and
/// a handler isolated to the main actor would stop the app there.
///
/// Drawn rather than an SF Symbol: this is the app's own mark, in the menu bar and the
/// panel header, and it has to read as this app at a glance (brandbook 8.1). The nearest
/// symbol, `terminal`, would make it look like Terminal itself (D-88, Goran 2026-12-21).
nonisolated enum StatusItemIcon {
    /// The frame's outer edge, WidgetClock's formula snapped to whole points.
    static func frameRect(size: CGFloat) -> NSRect {
        NSRect(x: ((size - size * (16 / 18)) / 2).rounded(),
               y: ((size - size * (12 / 18)) / 2).rounded(),
               width: (size * (16 / 18)).rounded(),
               height: (size * (12 / 18)).rounded())
    }

    /// The frame's stroke: 1.125 pt at 18 pt, as WidgetClock draws it.
    static func borderWidth(size: CGFloat) -> CGFloat { size * (1.125 / 18) }

    static func make(size: CGFloat = 18) -> NSImage {
        let scale = size / 18
        let ink = frameRect(size: size)
        let line = borderWidth(size: size)
        // A stroked path is drawn on its centreline, so the radius asked for is
        // half a stroke smaller than the outer one.
        let radius = size * (1.7 / 18) - line / 2

        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
            NSColor.black.setStroke()
            let outline = NSBezierPath(roundedRect: ink.insetBy(dx: line / 2, dy: line / 2),
                                       xRadius: radius, yRadius: radius)
            outline.lineWidth = line
            outline.lineJoinStyle = .round
            outline.stroke()

            // The prompt: a chevron and an underscore, 1.75 pt clear of the frame's
            // inner edge on the top and left.
            let clear = (1.75 * scale)
            let left = ink.minX + line + clear + line / 2
            let top = ink.maxY - line - clear - line / 2
            let half = 2.25 * scale          // chevron half height
            let depth = 3.0 * scale          // chevron width
            let midY = top - half
            let baseY = midY - half

            let prompt = NSBezierPath()
            prompt.lineWidth = line
            prompt.lineCapStyle = .round
            prompt.lineJoinStyle = .round
            prompt.move(to: NSPoint(x: left, y: midY + half))
            prompt.line(to: NSPoint(x: left + depth, y: midY))
            prompt.line(to: NSPoint(x: left, y: baseY))
            let underscoreStart = left + depth + 1.5 * scale
            prompt.move(to: NSPoint(x: underscoreStart, y: baseY))
            prompt.line(to: NSPoint(x: underscoreStart + 3.5 * scale, y: baseY))
            prompt.stroke()
            return true
        }
        // Template, so macOS inverts it for light and dark menu bars.
        image.isTemplate = true
        return image
    }
}
