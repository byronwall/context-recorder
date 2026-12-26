import AppKit

/// A thin coloured border around the area being recorded, from start to Stop. The window ignores the
/// mouse, never activates, and stays out of the video because the capture filter leaves out our own
/// windows.
@MainActor
final class RecordingOutline {
    static let width: CGFloat = 2
    private var window: NSWindow?
    private var shown: (frame: CGRect, hole: CGRect)?

    /// `area` and the display bounds are in CG global points.
    func show(area: CGRect, on display: DisplayGeometry, primaryHeight: CGFloat = TargetPicker.primaryHeight) {
        let outline = CaptureGeometry.outline(for: area, on: display.bounds, width: Self.width)
        let frame = CaptureGeometry.flip(outline.frame, height: primaryHeight)
        // The view's own coordinates: bottom-left origin at the window's corner.
        let hole = CaptureGeometry.flip(CaptureGeometry.local(outline.hole, in: outline.frame), height: frame.height)
        if let shown, shown == (frame, hole) { return }
        hide()

        let window = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.level = .screenSaver
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.hidesOnDeactivate = false
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        window.contentView = OutlineView(frame: NSRect(origin: .zero, size: frame.size), hole: hole)
        window.setFrame(frame, display: false)
        window.orderFrontRegardless()
        self.window = window
        shown = (frame, hole)
    }

    func hide() {
        window?.orderOut(nil)
        window = nil
        shown = nil
    }
}

private final class OutlineView: NSView {
    private let hole: NSRect

    init(frame: NSRect, hole: NSRect) {
        self.hole = hole
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let band = NSBezierPath(rect: bounds)
        band.append(NSBezierPath(rect: hole))
        band.windingRule = .evenOdd
        NSColor.systemRed.setFill()
        band.fill()
    }
}
