import CoreGraphics
import Foundation
import JavaScriptCore
import Testing
@testable import ContextRecorder

// A 1512×982 ＠2x built-in display (primary, menu bar) plus a 2560×1440 ＠1x display placed three ways.
// Expected values follow the macOS rules: the primary display's top-left is (0, 0) in CG global points,
// y grows down, and AppKit global y = primary height − (CG y + height). They are worked out by hand here,
// not taken from the code under test.
private let primaryHeight: CGFloat = 982
private let mainCG = CGRect(x: 0, y: 0, width: 1512, height: 982)
private let mainAppKit = CGRect(x: 0, y: 0, width: 1512, height: 982)
// Right of the main display, top edges aligned.
private let rightCG = CGRect(x: 1512, y: 0, width: 2560, height: 1440)
private let rightAppKit = CGRect(x: 1512, y: -458, width: 2560, height: 1440)
// Left of the main display, bottom edges aligned: negative x, and negative y because it is taller.
private let leftCG = CGRect(x: -2560, y: -458, width: 2560, height: 1440)
private let leftAppKit = CGRect(x: -2560, y: 0, width: 2560, height: 1440)
// Above the main display, centred on it: negative y in CG, above 982 in AppKit.
private let aboveCG = CGRect(x: -524, y: -1440, width: 2560, height: 1440)
private let aboveAppKit = CGRect(x: -524, y: 982, width: 2560, height: 1440)

@Suite struct CaptureGeometryTests {
    @Test(arguments: [(mainAppKit, mainCG), (rightAppKit, rightCG), (leftAppKit, leftCG), (aboveAppKit, aboveCG)])
    func screenFramesFlipToDisplayBounds(appKit: CGRect, cg: CGRect) {
        #expect(CaptureGeometry.flip(appKit, height: primaryHeight) == cg)
        #expect(CaptureGeometry.flip(cg, height: primaryHeight) == appKit)
    }

    @Test func pointerOnMainDisplayKeepsTodaysNumbers() {
        // Today's payload is (x − frame.minX, frame.maxY − y) on the main screen: (100, 982 − 900).
        #expect(CaptureGeometry.flip(CGPoint(x: 100, y: 900), height: primaryHeight) == CGPoint(x: 100, y: 82))
    }

    @Test func pointerOnOtherDisplaysIsGlobal() {
        let displays = [DisplayGeometry(id: 1, bounds: mainCG, scale: 2),
                        DisplayGeometry(id: 2, bounds: aboveCG, scale: 1),
                        DisplayGeometry(id: 3, bounds: leftCG, scale: 1)]
        // 18 points below the top of the display above, 1000 points from the left of the main display.
        let above = CaptureGeometry.flip(CGPoint(x: 1000, y: 2404), height: primaryHeight)
        #expect(above == CGPoint(x: 1000, y: -1422))
        #expect(CaptureGeometry.display(at: above, in: displays)?.id == 2)
        // Bottom-left corner area of the left display.
        let left = CaptureGeometry.flip(CGPoint(x: -2550, y: 10), height: primaryHeight)
        #expect(left == CGPoint(x: -2550, y: 972))
        #expect(CaptureGeometry.display(at: left, in: displays)?.id == 3)
        #expect(CaptureGeometry.display(at: CGPoint(x: 5000, y: 0), in: displays) == nil)
    }

    @Test func regionsMoveBetweenGlobalAndLocal() {
        let region = CGRect(x: -2000, y: -400, width: 800, height: 600)
        let local = CGRect(x: 560, y: 58, width: 800, height: 600)
        #expect(CaptureGeometry.local(region, in: leftCG) == local)
        #expect(CaptureGeometry.global(local, in: leftCG) == region)
        #expect(CaptureGeometry.local(CGRect(x: 1600, y: 20, width: 10, height: 10), in: rightCG)
                == CGRect(x: 88, y: 20, width: 10, height: 10))
        #expect(CaptureGeometry.local(CGRect(x: 0, y: -1440, width: 10, height: 10), in: aboveCG)
                == CGRect(x: 524, y: 0, width: 10, height: 10))
    }

    @Test func dragStaysOnItsDisplay() {
        let size = rightCG.size
        // Dragged up-left past the left edge (onto the main display) and down past the bottom.
        #expect(CaptureGeometry.dragRect(from: CGPoint(x: 100, y: 50), to: CGPoint(x: -40, y: 2000), within: size)
                == CGRect(x: 0, y: 50, width: 100, height: 1390))
        // Fractional points round outward to whole points.
        #expect(CaptureGeometry.dragRect(from: CGPoint(x: 10.4, y: 20.6), to: CGPoint(x: 30.2, y: 40.5), within: size)
                == CGRect(x: 10, y: 20, width: 21, height: 21))
    }

    @Test func areaFallsBackToTheWholeDisplay() {
        let size = mainCG.size
        #expect(CaptureGeometry.area(nil, displaySize: size) == mainCG)
        #expect(CaptureGeometry.area(CGRect(x: 1400, y: 900, width: 300, height: 300), displaySize: size)
                == CGRect(x: 1400, y: 900, width: 112, height: 82))
        #expect(CaptureGeometry.area(CGRect(x: 3000, y: 0, width: 10, height: 10), displaySize: size) == mainCG)
    }

    @Test func videoSizeIsEvenAndAtMost1920Wide() {
        // Whole ＠2x display: 3024 × 1964 px, scaled by 1920/3024 → 1920 × 1246.98 → 1920 × 1246.
        #expect(CaptureGeometry.videoSize(for: mainCG.size, scale: 2, maxWidth: 1920) == (1920, 1246))
        // Whole ＠1x 2560 × 1440 display → 1920 × 1080.
        #expect(CaptureGeometry.videoSize(for: rightCG.size, scale: 1, maxWidth: 1920) == (1920, 1080))
        // A small region keeps full sharpness: 300 × 200 points ＠2x → 600 × 400 px.
        #expect(CaptureGeometry.videoSize(for: CGSize(width: 300, height: 200), scale: 2, maxWidth: 1920) == (600, 400))
        // Odd pixel sizes round down to even.
        #expect(CaptureGeometry.videoSize(for: CGSize(width: 801, height: 601), scale: 1, maxWidth: 1920) == (800, 600))
    }

    /// Page sizes as Chrome reports them: window numbers in points, page numbers in CSS px (smaller when
    /// zoomed). Expected rects: zoom = dpr / display scale; size = inner × zoom; centred in the outer width
    /// and flush with the outer bottom.
    @Test(arguments: [
        // ＠2x, 100%: 813 px page under 87 points of toolbar.
        (PageMetrics(screenX: 100, screenY: 50, outerWidth: 1200, outerHeight: 900, innerWidth: 1200,
                     innerHeight: 813, devicePixelRatio: 2), CGFloat(2), CGRect(x: 100, y: 137, width: 1200, height: 813)),
        // ＠2x, 125%: 960 × 650 CSS px is 1200 × 812.5 points.
        (PageMetrics(screenX: 100, screenY: 50, outerWidth: 1200, outerHeight: 900, innerWidth: 960,
                     innerHeight: 650, devicePixelRatio: 2.5), 2, CGRect(x: 100, y: 137.5, width: 1200, height: 812.5)),
        // ＠1x, 100%, on the display left of the main one.
        (PageMetrics(screenX: -2360, screenY: -358, outerWidth: 1400, outerHeight: 1000, innerWidth: 1400,
                     innerHeight: 913, devicePixelRatio: 1), 1, CGRect(x: -2360, y: -271, width: 1400, height: 913)),
        // ＠1x, 125%: 1120 × 730 CSS px is 1400 × 912.5 points.
        (PageMetrics(screenX: -2360, screenY: -358, outerWidth: 1400, outerHeight: 1000, innerWidth: 1120,
                     innerHeight: 730, devicePixelRatio: 1.25), 1, CGRect(x: -2360, y: -270.5, width: 1400, height: 912.5)),
    ])
    func viewportSitsUnderTheToolbar(metrics: PageMetrics, scale: CGFloat, expected: CGRect) {
        #expect(CaptureGeometry.viewportRect(metrics: metrics, displayScale: scale) == expected)
    }

    @Test func hintTakesThePageOfTheMatchingBrowserWindow() {
        let displays = [DisplayGeometry(id: 1, bounds: mainCG, scale: 2),
                        DisplayGeometry(id: 2, bounds: rightCG, scale: 1)]
        // A maximized editor sits behind Chrome with the very same frame.
        let frame = CGRect(x: 1600, y: 100, width: 1200, height: 900)
        let windows = [ScreenWindow(app: "Google Chrome", frame: frame, isBrowser: true),
                       ScreenWindow(app: "Code", frame: frame)]
        // Chrome's bounds can differ from the window server's by a point or two.
        // 125% zoom as Chrome really reports it, a hair under 1.25.
        let page = PageMetrics(screenX: 1600, screenY: 100, outerWidth: 1200, outerHeight: 900, innerWidth: 960,
                               innerHeight: 650, devicePixelRatio: 1.249997496604919)
        let chrome = [BrowserWindow(left: 10, top: 40, width: 800, height: 600, metrics: nil),
                      BrowserWindow(left: 1601, top: 100, width: 1200, height: 899, metrics: page)]
        let point = CGPoint(x: 1700, y: 120)   // on the tab strip
        func hint(_ windows: [ScreenWindow], _ browser: [BrowserWindow]) -> WindowHint? {
            CaptureGeometry.hint(at: point, windows: windows, browser: browser, displays: displays)
        }
        // 812.5 points of page start at y 187.5; the hint stays on whole points inside the page.
        #expect(hint(windows, chrome) == WindowHint(rect: CGRect(x: 1600, y: 188, width: 1200, height: 812),
                                                    label: "Chrome viewport"))
        // No answer, or a page that can't be asked: the window itself.
        #expect(hint(windows, []) == WindowHint(rect: frame, label: "Google Chrome"))
        #expect(hint(windows, [BrowserWindow(left: 1600, top: 100, width: 1200, height: 900, metrics: nil)])
                == WindowHint(rect: frame, label: "Google Chrome"))
        // Another app in front is never given Chrome's page.
        #expect(hint(Array(windows.reversed()), chrome) == WindowHint(rect: frame, label: "Code"))
        #expect(CaptureGeometry.hint(at: CGPoint(x: 50, y: 50), windows: windows, browser: chrome,
                                     displays: displays) == nil)
    }

    /// Hint, point hit and region must read one Chrome window at one scale: that of the display holding most of it.
    @Test(arguments: [
        // 900 of 1300 points on ＠2x, pointer on the ＠1x display to the right; then to the left; then above.
        ([rightCG], CGRect(x: 612, y: 150, width: 1300, height: 700), CGPoint(x: 1712, y: 537), CGFloat(2)),
        ([leftCG], CGRect(x: -400, y: 150, width: 1300, height: 700), CGPoint(x: -200, y: 537), 2),
        ([aboveCG], CGRect(x: 150, y: -300, width: 1000, height: 900), CGPoint(x: 650, y: -150), 2),
        // Most of it on the ＠1x display, pointer on the ＠2x one.
        ([rightCG], CGRect(x: 1112, y: 150, width: 1300, height: 700), CGPoint(x: 1312, y: 537), 1),
        // One display: always that display's scale.
        ([], CGRect(x: 100, y: 50, width: 1200, height: 900), CGPoint(x: 700, y: 400), 2),
    ])
    func markUsesTheHintsScale(others: [CGRect], frame: CGRect, pointer: CGPoint, scale: CGFloat) {
        let displays = [DisplayGeometry(id: 1, bounds: mainCG, scale: 2)]
            + others.map { DisplayGeometry(id: 2, bounds: $0, scale: 1) }
        let windows = [ScreenWindow(app: "Google Chrome", frame: frame, isBrowser: true)]
        let payload = CaptureGeometry.pagePayload(pointer: pointer, windows: windows, displays: displays)
        #expect(payload["screenScale"] as? CGFloat == scale)
        // A 100% page under 87 points of toolbar, as Chrome reports it at that scale.
        let page = PageMetrics(screenX: frame.minX, screenY: frame.minY, outerWidth: frame.width, outerHeight: frame.height,
                               innerWidth: frame.width, innerHeight: frame.height - 87, devicePixelRatio: scale)
        let browser = [BrowserWindow(left: frame.minX, top: frame.minY, width: frame.width, height: frame.height, metrics: page)]
        let under = CaptureGeometry.display(at: pointer, in: displays)!.bounds
        let shown = CGRect(x: frame.minX, y: frame.minY + 87, width: frame.width, height: frame.height - 87).intersection(under)
        #expect(CaptureGeometry.hint(at: pointer, windows: windows, browser: browser, displays: displays)
                == WindowHint(rect: shown, label: "Chrome viewport"))
    }

    @Test func markIsAboutTheBrowserWindowUnderThePointer() {
        let displays = [DisplayGeometry(id: 1, bounds: mainCG, scale: 2)]
        let front = CGRect(x: 0, y: 40, width: 700, height: 900), back = CGRect(x: 750, y: 40, width: 700, height: 900)
        let windows = [ScreenWindow(app: "Google Chrome", frame: front, isBrowser: true),
                       ScreenWindow(app: "Notes", frame: CGRect(x: 1200, y: 40, width: 300, height: 300)),
                       ScreenWindow(app: "Google Chrome", frame: back, isBrowser: true)]
        func bounds(_ x: CGFloat, _ y: CGFloat) -> [String: CGFloat]? {
            CaptureGeometry.pagePayload(pointer: CGPoint(x: x, y: y), windows: windows, displays: displays)["windowBounds"]
                as? [String: CGFloat]
        }
        let backBounds: [String: CGFloat] = ["left": 750, "top": 40, "width": 700, "height": 900]
        let frontBounds: [String: CGFloat] = ["left": 0, "top": 40, "width": 700, "height": 900]
        #expect(bounds(800, 500) == backBounds)
        #expect(bounds(100, 500) == frontBounds)
        // On another app's window, or on none: the front Chrome window.
        #expect(bounds(1250, 100) == frontBounds)
        #expect(bounds(720, 10) == frontBounds)
    }

    @Test func pageBesideASidePanelGivesTheWindow() {
        let frame = CGRect(x: 100, y: 50, width: 1200, height: 900)
        func hint(innerWidth: CGFloat) -> WindowHint? {
            let page = PageMetrics(screenX: 100, screenY: 50, outerWidth: 1200, outerHeight: 900, innerWidth: innerWidth,
                                   innerHeight: 813, devicePixelRatio: 2)
            return CaptureGeometry.hint(at: CGPoint(x: 500, y: 500),
                                        windows: [ScreenWindow(app: "Google Chrome", frame: frame, isBrowser: true)],
                                        browser: [BrowserWindow(left: 100, top: 50, width: 1200, height: 900, metrics: page)],
                                        displays: [DisplayGeometry(id: 1, bounds: mainCG, scale: 2)])
        }
        #expect(hint(innerWidth: 880) == WindowHint(rect: frame, label: "Google Chrome"))
        #expect(hint(innerWidth: 1200)?.label == "Chrome viewport")
    }

    /// The whole of the real `extension/page.js`, with a stand-in DOM: a 1400 pt Chrome window at (100, 50)
    /// with an 87 pt toolbar and a 320 pt side panel, and a pointer move over page point (500, 300).
    @Test(arguments: [(panelLeft: 0.0, panelRight: 320.0, zoom: 1.0), (320, 0, 1), (0, 320, 1.25)])
    func markBesideASidePanelNamesTheElementUnderThePointer(panelLeft: Double, panelRight: Double, zoom: Double) throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../..")
        let page = try String(contentsOf: repo.appendingPathComponent("extension/page.js"), encoding: .utf8)
        let js = try #require(JSContext())
        js.exceptionHandler = { _, error in Issue.record("page.js: \(error!)") }
        js.evaluateScript("""
        var window = this, on = {}, hit;
        function addEventListener(type, f) { (on[type] = on[type] || []).push(f); }
        function emit(type, e) { (on[type] || []).forEach((f) => f(e)); }
        function Element() {} function XMLHttpRequest() {}
        var document = { addEventListener, elementFromPoint: (x, y) => { hit = [x, y]; return null; } };
        var history = {}, location = { href: "https://example.test/" }, console = {};
        function postMessage() {} function getSelection() { return ""; }
        var screenX = 100, screenY = 50, outerWidth = 1400, outerHeight = 900, scrollX = 0, scrollY = 0;
        var devicePixelRatio = \(2 * zoom);
        var innerWidth = \((1400 - panelLeft - panelRight) / zoom), innerHeight = \(813 / zoom);
        """)
        js.evaluateScript(page)
        let x = 100 + panelLeft + 500 * zoom, y = 50 + 87 + 300 * zoom
        js.evaluateScript("""
        emit("pointermove", { isTrusted: true, clientX: 500, clientY: 300, screenX: \(x), screenY: \(y) });
        emit("message", { source: window, data: { source: "context-recorder:relay", type: "snapshot",
                                                  payload: { mouseScreen: { x: \(x), y: \(y) }, screenScale: 2 } } });
        """)
        #expect(js.objectForKeyedSubscript("hit").toArray() as? [Double] == [500, 300])
    }

    @Test func outlineSitsOutsideTheRect() {
        let rect = CGRect(x: 100, y: 100, width: 200, height: 100)
        let o = CaptureGeometry.outline(for: rect, on: mainCG, width: 2)
        #expect(o.frame == CGRect(x: 98, y: 98, width: 204, height: 104))
        #expect(o.hole == rect)
    }

    @Test func outlineMovesInsideAtDisplayEdges() {
        let whole = CaptureGeometry.outline(for: rightCG, on: rightCG, width: 2)
        #expect(whole.frame == rightCG)
        #expect(whole.hole == CGRect(x: 1514, y: 2, width: 2556, height: 1436))
        // Touching the left edge only: outside on three sides, inside on the left.
        let edge = CaptureGeometry.outline(for: CGRect(x: 0, y: 10, width: 100, height: 100), on: mainCG, width: 2)
        #expect(edge.frame == CGRect(x: 0, y: 8, width: 102, height: 104))
        #expect(edge.hole == CGRect(x: 2, y: 10, width: 98, height: 100))
    }
}
