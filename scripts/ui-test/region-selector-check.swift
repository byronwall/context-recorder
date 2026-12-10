import AppKit

/// Drives the production `TargetPicker` through its panels' `sendEvent`: the ⌃⌥S region selector on the
/// main display, and the Record target picker on the main display plus a simulated second display to its
/// right. Nothing is posted system-wide, captured or saved.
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
            picker.pickTarget(displays: [main, second], primaryHeight: primaryHeight) {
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
    }

    static func buttons(in view: NSView?) -> [NSButton] {
        guard let view else { return [] }
        return (view as? NSButton).map { [$0] } ?? view.subviews.flatMap { buttons(in: $0) }
    }
}
