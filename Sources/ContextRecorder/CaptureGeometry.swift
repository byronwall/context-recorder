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

/// A page's window and viewport sizes as the page reports them: `window.screenX` and the rest.
struct PageMetrics: Equatable, Decodable {
    var screenX, screenY, outerWidth, outerHeight, innerWidth, innerHeight, devicePixelRatio: CGFloat
}

/// One browser window from the extension's `viewports` reply. `metrics` is nil when its page can't be asked.
struct BrowserWindow: Equatable, Decodable {
    var left, top, width, height: CGFloat
    var metrics: PageMetrics?
    var bounds: CGRect { CGRect(x: left, y: top, width: width, height: height) }
}

/// An on-screen window the picker can highlight, in CG global points.
struct ScreenWindow: Equatable {
    var app: String
    var frame: CGRect
    /// Chrome (or Chromium): the extension may know where its page is.
    var isBrowser = false
}

/// The area a click would record, and what the picker calls it.
struct WindowHint: Equatable {
    var rect: CGRect
    var label: String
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

    /// The page area of a browser window in CG global points, from the window geometry formula `page.js`
    /// uses (`viewportOrigin`): the browser's toolbars are above the page, which fills the window's width.
    /// Page zoom is `devicePixelRatio / displayScale`. nil when the page is not as wide as the window: a side
    /// panel or DevTools is on one side, and the sizes don't say which.
    static func viewportRect(metrics m: PageMetrics, displayScale: CGFloat) -> CGRect? {
        let zoom = m.devicePixelRatio / displayScale
        let width = m.innerWidth * zoom, height = m.innerHeight * zoom
        // Chrome reports whole CSS pixels, so a zoomed page can be off by one of them.
        guard abs(m.outerWidth - width) <= max(4, zoom) else { return nil }
        return CGRect(x: m.screenX + (m.outerWidth - width) / 2, y: m.screenY + m.outerHeight - height,
                      width: width, height: height)
    }

    /// The scale Chrome renders a window at: that of the display that holds most of it. nil without displays.
    static func scale(of window: CGRect, displays: [DisplayGeometry]) -> CGFloat? {
        func overlap(_ d: DisplayGeometry) -> CGFloat {
            let shared = d.bounds.intersection(window)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        return displays.max { overlap($0) < overlap($1) }?.scale
    }

    /// What a mark asks the extension with the pointer at `pointer` (CG global, the space of the page's
    /// `screenX`/`screenY`). `windowBounds` is the browser window it is about: the one under the pointer, or the
    /// front one when the pointer is on something else. `screenScale` is that window's scale, so the page can
    /// convert screen points to its own. A region request reuses this payload, so both read the page alike.
    /// `windows` is front to back.
    static func pagePayload(pointer: CGPoint?, windows: [ScreenWindow], displays: [DisplayGeometry]) -> [String: Any] {
        let under = pointer.flatMap { p in windows.first { $0.frame.contains(p) } }
        let window = under?.isBrowser == true ? under : windows.first(where: \.isBrowser)
        let scale = window.flatMap { scale(of: $0.frame, displays: displays) }
            ?? pointer.flatMap { display(at: $0, in: displays)?.scale } ?? displays.first?.scale ?? 2
        var payload: [String: Any] = ["screenScale": scale]
        if let pointer { payload["mouseScreen"] = ["x": pointer.x, "y": pointer.y] }
        if let f = window?.frame {
            payload["windowBounds"] = ["left": f.minX, "top": f.minY, "width": f.width, "height": f.height]
        }
        return payload
    }

    /// What to highlight with the pointer at `point` (CG global): the frontmost window under it, or that
    /// window's page when it is a browser the extension described. Cut to the display under the pointer,
    /// on whole points inside the area. `windows` is front to back; nil when no window is there.
    static func hint(at point: CGPoint, windows: [ScreenWindow], browser: [BrowserWindow],
                     displays: [DisplayGeometry]) -> WindowHint? {
        guard let display = display(at: point, in: displays),
              let window = windows.first(where: { $0.frame.contains(point) }) else { return nil }
        var hint = WindowHint(rect: window.frame, label: window.app)
        // The extension's window bounds and the window server's frame agree to within a few points.
        func distance(_ b: CGRect) -> CGFloat {
            let f = window.frame
            return max(abs(b.minX - f.minX), abs(b.minY - f.minY), abs(b.width - f.width), abs(b.height - f.height))
        }
        if window.isBrowser, let match = browser.min(by: { distance($0.bounds) < distance($1.bounds) }),
           distance(match.bounds) <= 4, let metrics = match.metrics {
            let scale = scale(of: window.frame, displays: displays) ?? display.scale
            // Inside its own window, whatever the page claims (DevTools device emulation changes the sizes).
            if let page = viewportRect(metrics: metrics, displayScale: scale)?.intersection(window.frame),
               !page.isEmpty { hint = WindowHint(rect: page, label: "Chrome viewport") }
        }
        let shown = hint.rect.intersection(display.bounds)
        // Chrome reports ratios like 2.4999949 for 125%: an edge that close to a whole point is on it.
        let slack = 0.01
        let minX = (shown.minX - slack).rounded(.up), minY = (shown.minY - slack).rounded(.up)
        let maxX = (shown.maxX + slack).rounded(.down), maxY = (shown.maxY + slack).rounded(.down)
        guard !shown.isNull, maxX - minX >= 4, maxY - minY >= 4 else { return nil }
        hint.rect = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        return hint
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
