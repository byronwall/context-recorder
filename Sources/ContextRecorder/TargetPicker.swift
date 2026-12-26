import AppKit

/// Full-screen overlays for choosing an area, in two modes:
/// - `pickTarget`: what to record. One overlay per display: the window (or browser page) under the pointer
///   is highlighted and a click takes it; or drag an area (kept on the display where the drag started), or
///   click "Record this display" on that display's bar. Esc or a right-click cancels.
/// - `pickRegion`: a ⌘⇧4-style region shot on one display. A click without a drag takes the whole display.
/// The overlays never activate the app, so the app you were in keeps focus.
final class TargetPicker {
    /// Asks the browser where its pages are, when the picker opens. The answer can arrive after the overlays
    /// are up (or never, and then a browser window is highlighted like any other).
    var browserWindows: ((@escaping ([BrowserWindow]) -> Void) -> Void)?
    /// The connected displays now, to notice when they change under an open picker.
    var layout: () -> [DisplayGeometry] = TargetPicker.displays
    /// The windows under the overlays, front to back, and what the browser said about its own.
    private var readWindows: () -> [ScreenWindow] = { [] }
    private var windows: [ScreenWindow] = []
    private var browser: [BrowserWindow] = []
    /// Counts the hint reads, so only the answer to the latest one is used.
    private var hintRead = 0
    private var openedLayout: [DisplayGeometry] = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    private var panels: [PickerPanel] = []
    private var finish: ((Result?) -> Void)?

    private enum Result {
        case target(CaptureTarget)
        case region(CGRect)
    }

    var isOpen: Bool { !panels.isEmpty }

    /// The highlight now on screen, in its overlay's view coordinates (for the UI check).
    var highlight: WindowHint? { panels.lazy.compactMap { ($0.contentView as? SelectionView)?.highlight }.first }

    /// Covers every display; completion gets the picked target, or nil when cancelled. `windows` are the
    /// ones the pointer can highlight.
    func pickTarget(displays: [DisplayGeometry] = TargetPicker.displays(),
                    primaryHeight: CGFloat = TargetPicker.primaryHeight,
                    windows: @escaping () -> [ScreenWindow] = TargetPicker.onScreenWindows,
                    completion: @escaping (CaptureTarget?) -> Void) {
        guard panels.isEmpty else { return completion(nil) }
        readWindows = windows
        // The first highlight, for a pointer that is already on a window, needs the windows.
        self.windows = windows()
        browser = []
        open(displays, primaryHeight: primaryHeight, mode: .target) {
            if case .target(let t)? = $0 { completion(t) } else { completion(nil) }
        }
        guard isOpen else { return }
        askBrowser()
        // The overlays stay up on every desktop (Space); the windows under them don't.
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.activeSpaceDidChangeNotification) { [weak self] in
            guard let self else { return }
            self.windows = readWindows()
            browser = []
            refreshHighlights()
            askBrowser()
        }
    }

    private func askBrowser() {
        hintRead += 1
        let read = hintRead
        browserWindows? { [weak self] answer in
            guard let self, isOpen, hintRead == read else { return }
            browser = answer
            refreshHighlights()
        }
    }

    private func refreshHighlights() {
        for panel in panels { (panel.contentView as? SelectionView)?.refreshHighlight() }
    }

    /// Runs `react` on each notification until the picker closes.
    private func observe(_ center: NotificationCenter, _ name: Notification.Name, react: @escaping () -> Void) {
        observers.append((center, center.addObserver(forName: name, object: nil, queue: .main) { _ in react() }))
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
        openedLayout = layout()
        // The overlays and their coordinates belong to the layout they opened on. macOS also posts this when
        // the layout is the same (Dock size, brightness).
        observe(.default, NSApplication.didChangeScreenParametersNotification) { [weak self] in
            guard let self, layout() != openedLayout else { return }
            cancel()
        }
        panels = displays.map { display in
            let frame = CaptureGeometry.flip(display.bounds, height: primaryHeight)
            let panel = PickerPanel(frame: frame)
            let view = SelectionView(frame: NSRect(origin: .zero, size: frame.size), mode: mode)
            view.onDone = { [weak self] outcome in self?.handle(outcome, on: display) }
            if mode == .target {
                view.hover = { [weak self] viewPoint in
                    let local = CaptureGeometry.flip(viewPoint, height: frame.height)
                    let point = CGPoint(x: display.bounds.minX + local.x, y: display.bounds.minY + local.y)
                    guard let self, var hint = CaptureGeometry.hint(at: point, windows: windows, browser: browser,
                                                                    displays: displays) else { return nil }
                    hint.rect = CaptureGeometry.flip(CaptureGeometry.local(hint.rect, in: display.bounds),
                                                     height: frame.height)
                    return hint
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
        // A window can be under the pointer before it ever moves.
        if key.frame.contains(mouse) {
            (key.contentView as? SelectionView)?.point(at: NSPoint(x: mouse.x - key.frame.minX,
                                                                  y: mouse.y - key.frame.minY))
        }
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
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        NSCursor.pop()
        for panel in panels { panel.orderOut(nil) }
        panels = []
        // Let the overlays leave the screen before anything captures it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { finish(result) }
    }

    // MARK: Windows

    /// Every app's ordinary windows on screen (layer 0) except ours, front to back, in CG global points.
    static func onScreenWindows() -> [ScreenWindow] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        let own = ProcessInfo.processInfo.processIdentifier
        return list.compactMap { info in
            guard info[kCGWindowLayer as String] as? Int == 0,
                  info[kCGWindowAlpha as String] as? Double ?? 1 > 0,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != own,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  // Apps keep slivers and helper windows on screen that nobody means to record.
                  frame.width >= 40, frame.height >= 40 else { return nil }
            let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier?.lowercased() ?? ""
            return ScreenWindow(app: info[kCGWindowOwnerName as String] as? String ?? "Window", frame: frame,
                                isBrowser: id.hasPrefix("com.google.chrome") || id.hasPrefix("org.chromium."))
        }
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
    /// View point → what to highlight there (view coordinates).
    var hover: ((NSPoint) -> WindowHint?)?
    private var start: NSPoint?
    private var current: NSPoint?
    private(set) var highlight: WindowHint?
    /// Where the pointer last was on this display; nil once it leaves.
    private var pointer: NSPoint?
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
        addTrackingArea(NSTrackingArea(rect: bounds,
                                       options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    /// The pointer is at `point`: highlight what is there.
    func point(at point: NSPoint?) {
        pointer = point
        refreshHighlight()
    }

    /// From mouse-down to mouse-up the highlight stays as it was: a click records what it was made on.
    func refreshHighlight() {
        guard start == nil else { return }
        let hint = pointer.flatMap { hover?($0) }
        if hint != highlight { highlight = hint; needsDisplay = true }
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
        guard start == nil else { return }
        point(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        guard start == nil else { return }
        point(at: nil)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        // A click on the bar's background (not its button) is not the start of a drag.
        if let bar, bar.frame.contains(point) { return }
        // The click takes what is under this point, whether or not the pointer was seen moving here.
        self.point(at: point)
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
        case .target: if let highlight { done(.area(highlight.rect, .target)) }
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
            if let highlight { show(highlight) }
            if mode == .region {
                hint("Drag to capture a region · click for full screen · Esc to cancel",
                     at: NSPoint(x: bounds.midX, y: bounds.midY))
            }
            return
        }
        clear(rect, label: "\(Int(rect.width)) × \(Int(rect.height))")
    }

    private func show(_ hint: WindowHint) {
        NSColor.clear.setFill()
        hint.rect.fill(using: .copy)
        NSColor.controlAccentColor.setStroke()
        let border = NSBezierPath(rect: hint.rect.insetBy(dx: 1.5, dy: 1.5))
        border.lineWidth = 3
        border.stroke()
        // In the middle, where neither the menu bar nor the bar can cover it.
        self.hint(hint.label, at: NSPoint(x: hint.rect.midX, y: hint.rect.midY))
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
