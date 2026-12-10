import Foundation

struct Mark: Codable {
    var index: Int
    var kind: String          // "mark" (context only; frame pulled from video later) or "screenshot" (region still)
    var offsetSeconds: Double // seconds into recording.mp4
    var wallTime: String      // ISO-8601
    var screenshot: String?   // relative path within the session folder
    var region: [String: Double]? // screenshot area in display points, top-left origin (x, y, width, height)
    var context: MarkContext
    var browser: JSONValue?   // page snapshot from the Chrome extension (element under mouse, recent events)
}

/// What a session recorded: `session.json`'s `capture`. `rect` is in CG global points (top-left origin
/// at the primary display, the space of Chrome's `screenX`/`screenY`); `scale` is the display's pixels per point.
struct CaptureInfo: Codable, Equatable {
    var display: UInt32
    var rect: [String: Double]
    var scale: Double

    init(target: CaptureTarget, display: DisplayGeometry) {
        let local = CaptureGeometry.area(target.rect, displaySize: display.bounds.size)
        let r = CaptureGeometry.global(local, in: display.bounds)
        self.display = display.id
        rect = ["x": r.minX, "y": r.minY, "width": r.width, "height": r.height]
        scale = display.scale
    }
}

/// A recording session on disk. Marks are appended to marks.jsonl as they happen so nothing is lost on a crash.
final class Session {
    let folder: URL
    let startedAt = Date()
    private(set) var marks: [Mark] = []
    private let iso = ISO8601DateFormatter()

    var videoURL: URL { folder.appendingPathComponent("recording.mp4") }
    var marksURL: URL { folder.appendingPathComponent("marks.jsonl") }
    var browserURL: URL { folder.appendingPathComponent("browser.jsonl") }
    var screenshotsDir: URL { folder.appendingPathComponent("screenshots") }
    /// The recorded area, written at start; processing copies it into `session.json` as `capture`.
    var captureURL: URL { folder.appendingPathComponent("capture.json") }

    static var root: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/ContextRecorder")
    }

    init(root: URL = Session.root, capture: CaptureInfo) throws {
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        folder = root.appendingPathComponent(fmt.string(from: Date()))
        try FileManager.default.createDirectory(at: screenshotsDir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: marksURL.path, contents: nil)
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .prettyPrinted]
        try enc.encode(capture).write(to: captureURL)
    }

    func nextIndex() -> Int { marks.count + 1 }

    func add(_ mark: Mark) {
        marks.append(mark)
        Self.appendLine(mark, to: marksURL)
    }

    /// Streamed page event from the Chrome extension, stamped with its offset into the recording.
    func addBrowserEvent(_ event: JSONValue, offset: Double) {
        Self.appendLine(BrowserEvent(offsetSeconds: offset, event: event), to: browserURL)
    }

    private struct BrowserEvent: Encodable {
        var offsetSeconds: Double
        var event: JSONValue
    }

    static func appendLine<T: Encodable>(_ value: T, to url: URL) {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard var line = try? enc.encode(value) else { return }
        line.append(0x0A)
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(line)
            try? handle.close()
        }
    }

    func timestamp() -> String { iso.string(from: Date()) }
}
