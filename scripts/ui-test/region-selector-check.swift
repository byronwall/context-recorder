import AppKit

/// Drives the production `TargetPicker` through its panels' `sendEvent`: the ⌃⌥S region selector on the
/// main display, and the Record target picker on the main display plus a simulated second display to its
/// right, with made-up windows and browser answers for its hover hints. Nothing is posted system-wide, captured or saved.
@main
struct RegionSelectorCheck {
    enum RegionGesture: String, CaseIterable {
        case escape, rightClick, fullScreen, region
    }

    enum PickerGesture: String, CaseIterable {
        case escape, rightClick, clickWithoutDrag, region, regionPastEdges, displayButton
    }

    static func require(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else {
            fputs("FAIL: \(message)\n", stderr)
            exit(1)
        }
    }

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        guard let previousApp = NSWorkspace.shared.frontmostApplication, let main = TargetPicker.displays().first else {
            fputs("A logged-in macOS desktop is required.\n", stderr)
            exit(1)
        }
        require(!app.isActive, "test executable activated during launch")
        require(previousApp.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                "check must start in the background")
        var activations = 0
        let notifications = NSWorkspace.shared.notificationCenter
        let observer = notifications.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                 object: nil, queue: .main) { _ in
            activations += 1
        }
        defer { notifications.removeObserver(observer) }
        let picker = TargetPicker()
        let primaryHeight = TargetPicker.primaryHeight

        func visiblePanels() -> [NSPanel] { app.windows.compactMap { $0.isVisible ? $0 as? NSPanel : nil } }

        func checkShown(_ panels: [NSPanel], _ name: String) {
            for panel in panels {
                require(panel.styleMask.contains(.nonactivatingPanel), "\(name): panel can activate the app")
                require(!panel.canBecomeMain, "\(name): panel can become the main window")
            }
            require(panels.contains { $0.isKeyWindow }, "\(name): no panel can receive Escape before a click")
            require(NSWorkspace.shared.frontmostApplication?.processIdentifier == previousApp.processIdentifier,
                    "\(name): showing the picker changed the foreground app")
            require(activations == 0, "\(name): showing the picker switched foreground apps")
        }

        func checkDismissed(_ name: String) {
            require(visiblePanels().isEmpty, "\(name): picker remained visible after dismissal")
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
            require(NSWorkspace.shared.frontmostApplication?.processIdentifier == previousApp.processIdentifier,
                    "\(name): dismissal changed the foreground app")
            require(activations == 0, "\(name): picker switched foreground apps")
        }

        func mouse(_ type: NSEvent.EventType, at point: NSPoint, in panel: NSPanel, post: Bool = false) {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: panel.windowNumber, context: nil,
                                           eventNumber: 0, clickCount: 1, pressure: 0)!
            if post { app.postEvent(event, atStart: false) } else { panel.sendEvent(event) }
        }

        func escape(_ panel: NSPanel) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: panel.windowNumber, context: nil,
                                         characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                         isARepeat: false, keyCode: 53)!
            panel.sendEvent(event)
        }

        func drag(from start: NSPoint, to end: NSPoint, in panel: NSPanel) {
            mouse(.leftMouseDown, at: start, in: panel)
            mouse(.leftMouseDragged, at: end, in: panel)
            mouse(.leftMouseUp, at: end, in: panel)
        }

        // ⌃⌥S region selector: one display, results in CG global points.
        for gesture in RegionGesture.allCases {
            let name = "region \(gesture.rawValue)"
            var completed = false
            var selection: CGRect?
            picker.pickRegion(on: main) {
                selection = $0
                completed = true
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            let panels = visiblePanels()
            require(panels.count == 1, "\(name): selector did not show one panel")
            let panel = panels[0]
            checkShown(panels, name)

            let start = NSPoint(x: 20, y: 30)
            var expected: CGRect?
            switch gesture {
            case .escape:
                escape(panel)
            case .rightClick:
                mouse(.rightMouseDown, at: start, in: panel)
            case .fullScreen:
                expected = main.bounds
                mouse(.leftMouseDown, at: start, in: panel)
                mouse(.leftMouseUp, at: start, in: panel)
            case .region:
                // View (20, 30)–(100, 90), bottom-left origin → top-left y = height − 90.
                expected = CGRect(x: main.bounds.minX + 20, y: main.bounds.minY + main.bounds.height - 90,
                                  width: 80, height: 60)
                drag(from: start, to: NSPoint(x: 100, y: 90), in: panel)
            }
            checkDismissed(name)
            require(completed, "\(name): completion did not run")
            require(selection == expected, "\(name): incorrect selection \(String(describing: selection))")
            print("PASS: \(name) preserves foreground app and selection")
        }

        // Record target picker: the real main display plus a simulated 1280 × 800 display to its right.
        let second = DisplayGeometry(id: 999_001, bounds: CGRect(x: main.bounds.maxX, y: main.bounds.minY,
                                                                 width: 1280, height: 800), scale: 1)
        let secondFrame = CaptureGeometry.flip(second.bounds, height: primaryHeight)
        for gesture in PickerGesture.allCases {
            let name = "picker \(gesture.rawValue)"
            var completed = false
            var target: CaptureTarget?
            picker.pickTarget(displays: [main, second], primaryHeight: primaryHeight, windows: { [] }) {
                target = $0
                completed = true
            }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            let panels = visiblePanels()
            require(panels.count == 2, "\(name): picker did not cover both displays (\(panels.count) panels)")
            checkShown(panels, name)
            guard let panel = panels.first(where: { $0.frame == secondFrame }),
                  let key = panels.first(where: { $0.isKeyWindow }) else {
                require(false, "\(name): no panel on the second display at \(secondFrame)")
                return
            }

            var expected: CaptureTarget?
            switch gesture {
            case .escape:
                escape(key)
            case .rightClick:
                mouse(.rightMouseDown, at: NSPoint(x: 20, y: 30), in: panel)
            case .clickWithoutDrag:
                // With no hover hint, a click picks nothing: the picker stays open until Esc.
                mouse(.leftMouseDown, at: NSPoint(x: 20, y: 30), in: panel)
                mouse(.leftMouseUp, at: NSPoint(x: 20, y: 30), in: panel)
                RunLoop.main.run(until: Date().addingTimeInterval(0.15))
                require(!completed && visiblePanels().count == 2, "\(name): a click without a drag closed the picker")
                escape(key)
            case .region:
                // View (20, 30)–(100, 90) on an 800-point-high display → local (20, 710, 80, 60).
                expected = CaptureTarget(displayID: second.id, rect: CGRect(x: 20, y: 710, width: 80, height: 60))
                drag(from: NSPoint(x: 20, y: 30), to: NSPoint(x: 100, y: 90), in: panel)
            case .regionPastEdges:
                // Start at view (50, 50) = local (50, 750); drag past the left and top edges → stops at (0, 0).
                expected = CaptureTarget(displayID: second.id, rect: CGRect(x: 0, y: 0, width: 50, height: 750))
                drag(from: NSPoint(x: 50, y: 50), to: NSPoint(x: -300, y: 900), in: panel)
            case .displayButton:
                expected = CaptureTarget(displayID: second.id, rect: nil)
                panel.contentView?.layoutSubtreeIfNeeded()
                guard let button = buttons(in: panel.contentView).first(where: { $0.title == "Record this display" }) else {
                    require(false, "\(name): no Record this display button")
                    return
                }
                let center = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
                mouse(.leftMouseDown, at: center, in: panel)
                mouse(.leftMouseUp, at: center, in: panel)
            }
            checkDismissed(name)
            require(completed, "\(name): completion did not run")
            require(target == expected, "\(name): incorrect target \(String(describing: target))")
            print("PASS: \(name) preserves foreground app and target")
        }

        // Hover hints: made-up windows on the simulated display, front to back. Chrome's page starts 87
        // points under its window's top edge. Rects below are local to the display (top-left origin).
        let origin = second.bounds.origin
        func onSecond(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
            CGRect(x: origin.x + x, y: origin.y + y, width: w, height: h)
        }
        let windows = [ScreenWindow(app: "Preview", frame: onSecond(1100, 100, 300, 200)),
                       ScreenWindow(app: "Notes", frame: onSecond(700, 400, 300, 300)),
                       ScreenWindow(app: "Google Chrome", frame: onSecond(100, 50, 900, 700), isBrowser: true)]
        let page = PageMetrics(screenX: origin.x + 100, screenY: origin.y + 50, outerWidth: 900, outerHeight: 700,
                               innerWidth: 900, innerHeight: 613, devicePixelRatio: 1)
        let answer = [BrowserWindow(left: origin.x + 100, top: origin.y + 50, width: 900, height: 700, metrics: page)]
        var reply: (([BrowserWindow]) -> Void)?
        picker.browserWindows = { reply = $0 }

        enum HintGesture: String, CaseIterable {
            case window, cutToDisplay, pageAfterLateAnswer, answerDuringClick, browserWithoutAnswer, dragFromWindow, otherDesktop
        }
        for gesture in HintGesture.allCases {
            let name = "hint \(gesture.rawValue)"
            var target: CaptureTarget?
            var desktop = windows
            reply = nil
            picker.pickTarget(displays: [main, second], primaryHeight: primaryHeight, windows: { desktop }) { target = $0 }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            let panels = visiblePanels()
            checkShown(panels, name)
            guard let panel = panels.first(where: { $0.frame == secondFrame }), reply != nil else {
                require(false, "\(name): no panel on the second display, or the browser was not asked")
                return
            }

            /// Moves the pointer to a local point, checks the highlight, and returns the point in the view.
            func hover(_ x: CGFloat, _ y: CGFloat, shows label: String, _ rect: CGRect) -> NSPoint {
                let point = NSPoint(x: x, y: 800 - y)
                mouse(.mouseMoved, at: point, in: panel)
                check(label, rect)
                return point
            }
            func check(_ label: String, _ rect: CGRect) {
                let expected = WindowHint(rect: CaptureGeometry.flip(rect, height: 800), label: label)
                require(picker.highlight == expected, "\(name): highlight \(String(describing: picker.highlight)), "
                        + "expected \(expected)")
            }
            func click(_ point: NSPoint) {
                mouse(.leftMouseDown, at: point, in: panel)
                mouse(.leftMouseUp, at: point, in: panel)
            }

            let chromeWindow = CGRect(x: 100, y: 50, width: 900, height: 700)
            let chromePage = CGRect(x: 100, y: 137, width: 900, height: 613)
            let expected: CGRect
            switch gesture {
            case .window:
                // Notes is in front of Chrome here.
                expected = CGRect(x: 700, y: 400, width: 300, height: 300)
                click(hover(800, 500, shows: "Notes", expected))
            case .cutToDisplay:
                // 300 wide from x 1100 on a 1280-wide display.
                expected = CGRect(x: 1100, y: 100, width: 180, height: 200)
                click(hover(1150, 150, shows: "Preview", expected))
            case .pageAfterLateAnswer:
                // Hovering the tab strip still means the page, once the answer is in.
                let point = hover(200, 70, shows: "Google Chrome", chromeWindow)
                reply?(answer)
                check("Chrome viewport", chromePage)
                expected = chromePage
                click(point)
            case .answerDuringClick:
                // The click records what was highlighted when the button went down.
                expected = chromeWindow
                let point = hover(200, 500, shows: "Google Chrome", chromeWindow)
                mouse(.leftMouseDown, at: point, in: panel)
                reply?(answer)
                check("Google Chrome", chromeWindow)
                mouse(.leftMouseUp, at: point, in: panel)
            case .otherDesktop:
                // The other desktop has only a Chrome window, with the same frame as the one here.
                let point = hover(800, 500, shows: "Notes", CGRect(x: 700, y: 400, width: 300, height: 300))
                let staleReply = reply
                desktop = [windows[2]]
                notifications.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: NSWorkspace.shared)
                check("Google Chrome", chromeWindow)
                staleReply?(answer)
                check("Google Chrome", chromeWindow)
                reply?(answer)
                check("Chrome viewport", chromePage)
                expected = chromePage
                click(point)
            case .browserWithoutAnswer:
                expected = chromeWindow
                click(hover(200, 500, shows: "Google Chrome", chromeWindow))
            case .dragFromWindow:
                reply?(answer)
                _ = hover(200, 600, shows: "Chrome viewport", chromePage)
                expected = CGRect(x: 200, y: 600, width: 100, height: 100)
                drag(from: NSPoint(x: 200, y: 200), to: NSPoint(x: 300, y: 100), in: panel)
            }
            checkDismissed(name)
            require(target == CaptureTarget(displayID: second.id, rect: expected),
                    "\(name): incorrect target \(String(describing: target))")
            print("PASS: \(name)")
        }

        // Displays rearranged with an overlay up: both modes close as if Esc was pressed. macOS posts the same
        // notification when nothing moved, and then they stay.
        var layout = [main, second]
        picker.layout = { layout }
        for name in ["layout change, region selector", "layout change, target picker"] {
            layout = [main, second]
            var cancelled = false
            if name.hasSuffix("selector") {
                picker.pickRegion(on: main) { cancelled = $0 == nil }
            } else {
                picker.pickTarget(displays: layout, primaryHeight: primaryHeight, windows: { windows }) { cancelled = $0 == nil }
            }
            func screensChanged() {
                NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: app)
            }
            screensChanged()
            require(picker.isOpen, "\(name): closed although no display changed")
            layout[1].bounds.origin.x = -1280
            screensChanged()
            require(!picker.isOpen, "\(name): still open on the old layout")
            checkDismissed(name)
            require(cancelled, "\(name): completion did not report a cancel")
            print("PASS: \(name)")
        }
    }

    static func buttons(in view: NSView?) -> [NSButton] {
        guard let view else { return [] }
        return (view as? NSButton).map { [$0] } ?? view.subviews.flatMap { buttons(in: $0) }
    }
}
