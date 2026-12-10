import AppKit

/// Full-screen overlays for choosing an area, in two modes:
/// - `pickTarget`: what to record. One overlay per display: drag an area (kept on the display where the
///   drag started), or click "Record this display" on that display's bar. Esc or a right-click cancels.
/// - `pickRegion`: a ⌘⇧4-style region shot on one display. A click without a drag takes the whole display.
/// The overlays never activate the app, so the app you were in keeps focus.
final class TargetPicker {
    /// Hover hint hook (window and browser-viewport hints come later): given the pointer in CG global
    /// points, the area to highlight in CG global points, or nil. A click without a drag records it.
    var hoverArea: ((CGPoint) -> CGRect?)?

    private var panels: [PickerPanel] = []
    private var finish: ((Result?) -> Void)?

    private enum Result {
        case target(CaptureTarget)
        case region(CGRect)
    }

    var isOpen: Bool { !panels.isEmpty }

    /// Covers every display; completion gets the picked target, or nil when cancelled.
    func pickTarget(displays: [DisplayGeometry] = TargetPicker.displays(),
                    primaryHeight: CGFloat = TargetPicker.primaryHeight,
                    completion: @escaping (CaptureTarget?) -> Void) {
        open(displays, primaryHeight: primaryHeight, mode: .target) {
            if case .target(let t)? = $0 { completion(t) } else { completion(nil) }
        }
    }

    /// Region shot on one display; completion gets the region in CG global points (the whole display for
    /// a click), or nil when cancelled.
    func pickRegion(on display: DisplayGeometry, primaryHeight: CGFloat = TargetPicker.primaryHeight,
                    completion: @escaping (CGRect?) -> Void) {
        open([display], primaryHeight: primaryHeight, mode: .region) {
            if case .region(let r)? = $0 { completion(r) } else { completion(nil) }
        }
    }

    /// Closes the overlays as if Esc was pressed.
    func cancel() { done(nil) }

    private func open(_ displays: [DisplayGeometry], primaryHeight: CGFloat, mode: SelectionView.Mode,
                      completion: @escaping (Result?) -> Void) {
        guard panels.isEmpty, !displays.isEmpty else { completion(nil); return }
        finish = completion
        panels = displays.map { display in
            let frame = CaptureGeometry.flip(display.bounds, height: primaryHeight)
            let panel = PickerPanel(frame: frame)
            let view = SelectionView(frame: NSRect(origin: .zero, size: frame.size), mode: mode)
            view.onDone = { [weak self] outcome in self?.handle(outcome, on: display) }
            if mode == .target, hoverArea != nil {
                view.hover = { [weak self] viewPoint in
                    let global = CaptureGeometry.global(
                        CGRect(origin: CaptureGeometry.flip(viewPoint, height: frame.height), size: .zero),
                        in: display.bounds).origin
                    guard let area = self?.hoverArea?(global) else { return nil }
                    let local = CaptureGeometry.local(area, in: display.bounds)
                        .intersection(CGRect(origin: .zero, size: display.bounds.size))
                    return local.isEmpty ? nil : CaptureGeometry.flip(local, height: frame.height)
                }
            }
            panel.contentView = view
            return panel
        }
        // Escape goes to the overlay under the pointer.
        let mouse = NSEvent.mouseLocation
        let key = panels.first { $0.frame.contains(mouse) } ?? panels[0]
        for panel in panels where panel !== key { panel.orderFrontRegardless() }
        key.makeKeyAndOrderFront(nil)
        NSCursor.crosshair.push()
    }

    /// `outcome` is in the view's coordinates (bottom-left origin); nil cancels.
    private func handle(_ outcome: SelectionView.Outcome?, on display: DisplayGeometry) {
        let size = display.bounds.size
        switch outcome {
        case nil:
            done(nil)
        case .display:
            done(.target(CaptureTarget(displayID: display.id, rect: nil)))
        case .area(let viewRect, let mode):
            let local = CaptureGeometry.flip(viewRect, height: size.height)
            switch mode {
            case .target:
                done(.target(CaptureTarget(displayID: display.id, rect: local.size == size ? nil : local)))
            case .region:
                done(.region(CaptureGeometry.global(local, in: display.bounds)))
            }
        }
    }

    private func done(_ result: Result?) {
        guard let finish else { return }
        self.finish = nil
        NSCursor.pop()
        for panel in panels { panel.orderOut(nil) }
        panels = []
        // Let the overlays leave the screen before anything captures it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { finish(result) }
    }

    // MARK: Displays

    /// Height of the primary display (the one with the menu bar), which anchors both global spaces.
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    /// The connected displays, in CG global points.
    static func displays() -> [DisplayGeometry] {
        let height = primaryHeight
        return NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            else { return nil }
            return DisplayGeometry(id: id, bounds: CaptureGeometry.flip(screen.frame, height: height),
                                   scale: screen.backingScaleFactor)
        }
    }

    static func display(_ id: CGDirectDisplayID) -> DisplayGeometry? { displays().first { $0.id == id } }
}

private final class PickerPanel: NSPanel {
    init(frame: NSRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        title = "Choose what to record"
        setFrame(frame, display: false)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The overlay on another display is not the key window: its button must take the first click.
private final class FirstClickButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private final class SelectionView: NSView {
    enum Mode { case target, region }
    enum Outcome {
        case area(NSRect, Mode)   // view coordinates
        case display
    }

    let mode: Mode
    var onDone: ((Outcome?) -> Void)?
    /// View point → area to highlight (view coordinates).
    var hover: ((NSPoint) -> NSRect?)?
    private var start: NSPoint?
    private var current: NSPoint?
    private var highlight: NSRect?
    private var finished = false
    private var bar: NSView?

    init(frame: NSRect, mode: Mode) {
        self.mode = mode
        super.init(frame: frame)
        if mode == .target { addBar() }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func viewDidMoveToWindow() { window?.makeFirstResponder(self) }
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
        if let bar { addCursorRect(bar.frame, cursor: .arrow) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .activeAlways, .inVisibleRect], owner: self))
    }

    /// The drag so far, kept inside this display, in view coordinates.
    private var selection: NSRect? {
        guard let start, let current else { return nil }
        let h = bounds.height
        let local = CaptureGeometry.dragRect(from: CaptureGeometry.flip(start, height: h),
                                             to: CaptureGeometry.flip(current, height: h), within: bounds.size)
        return CaptureGeometry.flip(local, height: h)
    }

    override func mouseMoved(with event: NSEvent) {
        guard let hover, start == nil else { return }
        let area = hover(convert(event.locationInWindow, from: nil))
        if area != highlight { highlight = area; needsDisplay = true }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        // A click on the bar's background (not its button) is not the start of a drag.
        if let bar, bar.frame.contains(point) { return }
        start = point
        current = start
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard start != nil else { return }
        current = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        current = convert(event.locationInWindow, from: nil)
        let rect = selection
        start = nil
        current = nil
        needsDisplay = true
        if let rect, rect.width >= 4, rect.height >= 4 { return done(.area(rect, mode)) }
        // A click, not a drag.
        switch mode {
        case .region: done(.area(bounds, .region))
        case .target: if let highlight { done(.area(highlight, .target)) }
        }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { done(nil) } // Esc
    }

    override func rightMouseDown(with event: NSEvent) { done(nil) }

    @objc private func recordDisplay() { done(.display) }

    private func done(_ outcome: Outcome?) {
        guard !finished else { return }
        finished = true
        onDone?(outcome)
    }

    // MARK: Bar

    private func addBar() {
        let label = NSTextField(labelWithString: "Drag to record an area · Esc to cancel")
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        let button = FirstClickButton(title: "Record this display", target: self, action: #selector(recordDisplay))
        button.bezelStyle = .push
        button.controlSize = .large
        button.keyEquivalent = "\r"
        button.setAccessibilityIdentifier("record-this-display")
        let stack = NSStackView(views: [label, button])
        stack.orientation = .horizontal
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 8, right: 10)
        stack.wantsLayer = true
        stack.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.72).cgColor
        stack.layer?.cornerRadius = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            // Below the menu bar.
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 56),
        ])
        bar = stack
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(mode == .target ? 0.18 : 0.3).setFill()
        bounds.fill()

        guard let rect = selection, rect.width > 0, rect.height > 0 else {
            if let highlight { clear(highlight, label: nil) }
            if mode == .region {
                hint("Drag to capture a region · click for full screen · Esc to cancel",
                     at: NSPoint(x: bounds.midX, y: bounds.midY))
            }
            return
        }
        clear(rect, label: "\(Int(rect.width)) × \(Int(rect.height))")
    }

    private func clear(_ rect: NSRect, label: String?) {
        NSColor.clear.setFill()
        rect.fill(using: .copy)
        NSColor.white.setStroke()
        let border = NSBezierPath(rect: rect.insetBy(dx: -0.5, dy: -0.5))
        border.lineWidth = 1
        border.stroke()
        if let label { hint(label, at: NSPoint(x: rect.maxX, y: rect.minY - 14)) }
    }

    private func hint(_ text: String, at point: NSPoint) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white,
            .backgroundColor: NSColor.black.withAlphaComponent(0.6),
        ]
        let s = NSAttributedString(string: " \(text) ", attributes: attrs)
        let size = s.size()
        s.draw(at: NSPoint(x: min(max(4, point.x - size.width / 2), bounds.maxX - size.width - 4),
                           y: min(max(4, point.y - size.height / 2), bounds.maxY - size.height - 4)))
    }
}
