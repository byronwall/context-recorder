import CoreGraphics

/// What a recording captures: an area of one display. Every target is a fixed area, whether it came from
/// a drag, "Record this display" or (later) a window or browser-viewport hint.
struct CaptureTarget: Equatable {
    var displayID: CGDirectDisplayID
    /// Display points, top-left origin, relative to the display's own top-left corner. nil = the whole display.
    var rect: CGRect?
}

/// One display's place in the global layout.
struct DisplayGeometry: Equatable {
    var id: CGDirectDisplayID
    /// CG global points: origin at the primary display's top-left corner, y grows down. Displays left of
    /// or above the primary display have negative coordinates.
    var bounds: CGRect
    /// Backing pixels per point.
    var scale: CGFloat
}

/// Coordinate math for capture targets. Three spaces are in play:
/// - AppKit global (NSScreen frames, NSEvent.mouseLocation): origin at the primary display's bottom-left, y up.
/// - CG global (CGDisplayBounds, Chrome's `screenX`/`screenY`, window bounds): origin at the primary
///   display's top-left, y down.
/// - Display-local (ScreenCaptureKit `sourceRect`): CG global minus the display's top-left corner.
enum CaptureGeometry {
    /// Flips a rect between a bottom-left and a top-left origin within a space of the given height. With
    /// the primary display's height this converts AppKit global ↔ CG global (it is its own inverse); with
    /// a view's height it converts view coordinates ↔ top-left local coordinates.
    static func flip(_ rect: CGRect, height: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }

    static func flip(_ point: CGPoint, height: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: height - point.y)
    }

    /// CG global → display-local points.
    static func local(_ rect: CGRect, in display: CGRect) -> CGRect {
        rect.offsetBy(dx: -display.minX, dy: -display.minY)
    }

    /// Display-local → CG global points.
    static func global(_ rect: CGRect, in display: CGRect) -> CGRect {
        rect.offsetBy(dx: display.minX, dy: display.minY)
    }

    /// The display that holds a CG global point, or nil when the point is on no display.
    static func display(at point: CGPoint, in displays: [DisplayGeometry]) -> DisplayGeometry? {
        displays.first { $0.bounds.contains(point) }
    }

    /// A drag from `start` to `end`, kept inside a space of `size` (a display, in its local points), with
    /// whole-point edges. A drag that runs past an edge stops at that edge.
    static func dragRect(from start: CGPoint, to end: CGPoint, within size: CGSize) -> CGRect {
        func clamp(_ p: CGPoint) -> CGPoint {
            CGPoint(x: min(max(p.x, 0), size.width), y: min(max(p.y, 0), size.height))
        }
        let a = clamp(start), b = clamp(end)
        let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
        return rect.integral.intersection(CGRect(origin: .zero, size: size))
    }

    /// The area a target records, in display-local points: its rect kept inside the display, or the whole
    /// display when the rect is nil or lies outside it.
    static func area(_ rect: CGRect?, displaySize: CGSize) -> CGRect {
        let full = CGRect(origin: .zero, size: displaySize)
        guard let rect else { return full }
        let kept = rect.intersection(full)
        return kept.isNull || kept.isEmpty ? full : kept
    }

    /// Video size for an area: its backing pixels, scaled down to at most `maxWidth` wide with the aspect
    /// kept, and both sides even (H.264 needs that).
    static func videoSize(for area: CGSize, scale: CGFloat, maxWidth: Int) -> (width: Int, height: Int) {
        let w = Double(area.width * scale), h = Double(area.height * scale)
        let s = min(1, Double(maxWidth) / w)
        return (max(2, Int(w * s) & ~1), max(2, Int(h * s) & ~1))
    }

    /// Where to draw the recording outline for `rect` on `display` (same space for both, either origin):
    /// `frame` is the outline window's frame and `hole` the part it leaves clear. The band between them is
    /// the outline. It sits just outside the rect; on any side where the display has no room for it, it
    /// moves just inside, so a whole-display target gets a border along the display's edge.
    static func outline(for rect: CGRect, on display: CGRect, width: CGFloat) -> (frame: CGRect, hole: CGRect) {
        let frame = rect.insetBy(dx: -width, dy: -width).intersection(display)
        var hole = rect
        if rect.minX - frame.minX < width { hole.origin.x += width; hole.size.width -= width }
        if frame.maxX - rect.maxX < width { hole.size.width -= width }
        if rect.minY - frame.minY < width { hole.origin.y += width; hole.size.height -= width }
        if frame.maxY - rect.maxY < width { hole.size.height -= width }
        return (frame, hole)
    }
}
