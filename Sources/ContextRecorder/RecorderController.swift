import AppKit
import Observation

/// The one place recording state lives. The menu bar, the recording HUD and the Sessions window all
/// read from it and call its actions, so they can never disagree about what's happening.
@MainActor @Observable
final class RecorderController {
    enum Phase: Equatable {
        case idle
        case starting     // asked ScreenCaptureKit to start; no frame yet
        case recording
        case stopping     // finishing the .mp4
    }

    private(set) var phase: Phase = .idle
    /// Seconds into the recording, refreshed twice a second while recording.
    private(set) var elapsed: TimeInterval = 0
    /// Marks made so far in the current recording, newest last.
    private(set) var liveMarks: [Mark] = []
    /// Region marks whose PNG has been written (the thumbnail can load).
    private(set) var capturedShots: Set<Int> = []
    /// The session folder being recorded (or finished) right now.
    private(set) var recordingFolder: URL?
    /// Session folders whose post-processing is running, and ones where it failed.
    private(set) var processing: Set<URL> = []
    private(set) var failed: Set<URL> = []
    private(set) var chromeConnected = false
    /// The connected extension's version, from its hello.
    private(set) var chromeExtensionVersion: String?
    var recordMicrophone: Bool = UserDefaults.standard.object(forKey: "recordMicrophone") as? Bool ?? true {
        didSet { UserDefaults.standard.set(recordMicrophone, forKey: "recordMicrophone") }
    }
    /// Whether the recording in progress captures the microphone (fixed when it starts).
    private(set) var recordingMic = false
    /// Recent microphone loudness, 0…1, oldest first: `Recorder.levelsPerSecond` values a second, the last
    /// few seconds. Only the level meters read it, so it can change often without redrawing anything else.
    private(set) var micLevels: [Float] = []
    static let micHistory = 48
    /// The mic should be recording but no audio has arrived for a couple of seconds (permission, a
    /// disconnected device): the meters say so instead of looking like a quiet room.
    private(set) var micStalled = false
    @ObservationIgnored private var lastAudio = Date.distantPast
    /// false for `--library` dev runs: the UI shows, but nothing records.
    let canRecord: Bool
    /// `--library … --capture`: sessions go here instead of ~/Movies, with no microphone or Chrome bridge.
    let isolatedRoot: URL?
    /// Our windows that belong in the recording (the Sessions window). Everything else of ours stays out.
    @ObservationIgnored var recordedWindows: () -> Set<CGWindowID> = { [] }

    var isRecording: Bool { phase == .starting || phase == .recording }
    /// The target picker or the region selector is up.
    var isPicking: Bool { picker.isOpen }
    var isBusy: Bool { phase == .starting || phase == .stopping }

    /// The recording was saved and processing has started. The library opens it.
    @ObservationIgnored var onFinished: ((URL) -> Void)?
    /// Processing ended (`ok` false when it failed).
    @ObservationIgnored var onProcessed: ((URL, Bool) -> Void)?
    /// A short confirmation for the menu-bar title, e.g. "Marked #3".
    @ObservationIgnored var onFlash: ((String) -> Void)?

    @ObservationIgnored private let recorder = Recorder()
    @ObservationIgnored private let bridge = BrowserBridge()
    @ObservationIgnored private var reloadRequested: Set<String> = []
    @ObservationIgnored private let picker = TargetPicker()
    @ObservationIgnored private let outline = RecordingOutline()
    /// What is being recorded. Look its display up by ID when you need it: the layout can change meanwhile.
    @ObservationIgnored private var target: CaptureTarget?
    @ObservationIgnored private var session: Session?
    @ObservationIgnored private var activity: ActivityLog?
    @ObservationIgnored private var timer: Timer?
    /// Where MHTML page captures land. Kept after stop so captures that arrive late still get saved.
    @ObservationIgnored private var pageCaptureFolder: URL?

    init(canRecord: Bool, isolatedRoot: URL? = nil) {
        self.canRecord = canRecord
        self.isolatedRoot = isolatedRoot
        guard canRecord else { return }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.phase == .recording { self?.showOutline() } }
        }
        recorder.onError = { [weak self] error in self?.handleError(error) }
        recorder.onAudioLevel = { [weak self] level in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.addMicLevel(level) } } }
        guard isolatedRoot == nil else { return }
        picker.browserWindows = { [bridge] in bridge.viewports(completion: $0) }
        bridge.onEvent = { [weak self] event in
            guard let self, let session = self.session, let offset = self.recorder.currentOffset() else { return }
            session.addBrowserEvent(event, offset: offset)
        }
        bridge.onConnectionsChanged = { [weak self] count in
            self?.chromeConnected = count > 0
            if count == 0 { self?.chromeExtensionVersion = nil }
        }
        bridge.onHello = { [weak self] version in
            guard let self else { return }
            chromeExtensionVersion = version
            // The installed folder already holds this build's files; an older extension only needs a reload.
            // Once per version, so a copy loaded from somewhere else can't reload in a loop.
            if ChromeExtension.isOlder(version), reloadRequested.insert(version).inserted { bridge.reloadExtensions() }
        }
        bridge.onPageCapture = { [weak self] id, capture in
            DispatchQueue.main.async {
                guard let folder = self?.pageCaptureFolder?.appendingPathComponent("pages") else { return }
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                switch capture {
                case .success(let bytes):
                    try? bytes.write(to: folder.appendingPathComponent("\(id).mhtml"))
                case .failure(let error):
                    // Leave a note so the processor/viewer can say why the saved page is missing.
                    try? error.write(to: folder.appendingPathComponent("\(id).error.txt"), atomically: true, encoding: .utf8)
                }
            }
        }
        bridge.start()
    }

    // MARK: Recording

    func toggle() {
        guard !isBusy else { return }
        // ⌃⌥R while choosing what to record closes the picker; while recording it stops, as before.
        if isRecording { stop() } else if picker.isOpen { picker.cancel() } else { start() }
    }

    /// Asks what to record (an area or a whole display, on any display), then records it. Cancelling the
    /// picker records nothing.
    func start() {
        guard canRecord, phase == .idle, !picker.isOpen else { return }
        picker.pickTarget { [weak self] target in
            guard let self, let target else { return }
            start(target: target)
        }
    }

    /// Records `target` without asking (the picker's choice, or `--capture-target` in dev runs).
    func start(target: CaptureTarget) {
        guard canRecord, phase == .idle else { return }
        guard let display = TargetPicker.display(target.displayID) else {
            handleError(Recorder.displayGone)
            return
        }
        do {
            let session = try Session(root: isolatedRoot ?? Session.root,
                                      capture: CaptureInfo(target: target, display: display))
            self.target = target
            self.session = session
            pageCaptureFolder = session.folder
            recordingFolder = session.folder
            liveMarks = []
            capturedShots = []
            elapsed = 0
            recordingMic = recordMicrophone && isolatedRoot == nil
            micLevels = []
            micStalled = false
            lastAudio = Date()
            phase = .starting
            Task { @MainActor in
                do {
                    recorder.recordedOwnWindows = recordedWindows()
                    try await recorder.start(outputURL: session.videoURL, target: target, recordMicrophone: recordingMic)
                    showOutline()
                    let activity = ActivityLog(url: session.folder.appendingPathComponent("activity.jsonl")) { [weak self] in
                        self?.recorder.currentOffset()
                    }
                    activity.start()
                    self.activity = activity
                    phase = .recording
                    timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                        MainActor.assumeIsolated { self?.tick() }
                    }
                    NSSound(named: "Tink")?.play()
                } catch {
                    handleError(error)
                }
            }
        } catch {
            handleError(error)
        }
    }

    /// Outlines the recorded area where its display is now.
    private func showOutline() {
        guard let target, let display = TargetPicker.display(target.displayID) else { return outline.hide() }
        let area = CaptureGeometry.area(target.rect, displaySize: display.bounds.size)
        outline.show(area: CaptureGeometry.global(area, in: display.bounds), on: display)
    }

    /// Finishes the video, then starts processing and hands the folder to `onFinished`.
    func stop() {
        guard phase == .recording, let session else { return }
        phase = .stopping
        picker.cancel() // a region selector belongs to its recording
        self.session = nil
        timer?.invalidate()
        timer = nil
        micStalled = false
        activity?.stop()
        activity = nil
        outline.hide()
        Task { @MainActor in
            await recorder.stop()
            NSSound(named: "Pop")?.play()
            phase = .idle
            process(session.folder)
            onFinished?(session.folder)
        }
    }

    /// Stop for quitting: finish the .mp4 so it's playable, start processing (it outlives the app), done.
    func stopForQuit() async {
        guard isRecording, let session else { return }
        picker.cancel()
        self.session = nil
        timer?.invalidate()
        activity?.stop()
        outline.hide()
        await recorder.stop()
        phase = .idle
        process(session.folder)
    }

    /// Re-applies the capture filter, e.g. once the Sessions window opens mid-recording.
    func refreshCaptureFilter() {
        guard phase == .recording else { return }
        recorder.recordedOwnWindows = recordedWindows()
        Task { await recorder.refreshFilter() }
    }

    private func tick() {
        let stalled = recordingMic && Date().timeIntervalSince(lastAudio) > 2
        if stalled != micStalled { micStalled = stalled }
        guard let offset = recorder.currentOffset() else { return }
        elapsed = offset
    }

    private func addMicLevel(_ level: Float) {
        guard isRecording else { return }
        lastAudio = Date()
        micLevels.append(level)
        if micLevels.count > Self.micHistory { micLevels.removeFirst(micLevels.count - Self.micHistory) }
        if micStalled { micStalled = false }
    }

    // MARK: Marks

    func mark() { addMark(screenshot: false) }
    func screenshot() { addMark(screenshot: true) }

    private func addMark(screenshot: Bool) {
        guard let session, let offset = recorder.currentOffset() else { NSSound.beep(); return }
        // Capture time + context at the keypress, before the region overlay takes focus.
        let context = ContextProbe.capture()
        let wallTime = session.timestamp()

        // Ask the extension what's under the mouse *now* (only meaningful when Chrome is in front).
        let snapshotReady = DispatchGroup()
        var browser: JSONValue?
        let inChrome = context.bundleID.map(ContextProbe.chromeBundleIDs.contains) ?? false
        if inChrome {
            snapshotReady.enter()
            let id = "m\(session.nextIndex())-\(Int(offset))"
            bridge.request("snapshot", id: id, payload: Self.pointerPayload(context: context), capturePage: true) { result in
                browser = result
                if let result, result["error"] == nil {
                    browser = result.setting("pageFile", .string("pages/\(id).mhtml"))
                }
                snapshotReady.leave()
            }
        }

        guard screenshot else {
            snapshotReady.notify(queue: .main) { [weak self] in
                let mark = Mark(index: session.nextIndex(), kind: "mark", offsetSeconds: offset, wallTime: wallTime,
                                screenshot: nil, region: nil, context: context, browser: browser)
                session.add(mark)
                NSSound(named: "Tink")?.play()
                self?.didAdd(mark, to: session)
                self?.onFlash?("Marked #\(mark.index)")
            }
            return
        }
        guard let display = target.flatMap({ TargetPicker.display($0.displayID) }) else { NSSound.beep(); return }
        picker.pickRegion(on: display) { [weak self] selection in
            guard let self, let selection, self.session === session else { return }
            snapshotReady.notify(queue: .main) {
                // The screenshot crop, in the recorded display's own points; nil = the whole display.
                let local = CaptureGeometry.local(selection, in: display.bounds)
                let region = local.size == display.bounds.size ? nil : local
                guard let snapshot = browser, snapshot["error"] == nil else {
                    self.addRegionMark(session: session, offset: offset, wallTime: wallTime, region: region,
                                       context: context, browser: browser)
                    return
                }
                // Ask the page which elements sit inside the selected rectangle.
                var payload = Self.regionPayload(region: selection, display: display, context: context)
                // Pointer position the page saw at keypress (the overlay may since have hidden it from the page).
                if case .number(let cx)? = snapshot["mouse"]?["clientX"], case .number(let cy)? = snapshot["mouse"]?["clientY"] {
                    payload["mouseClient"] = ["clientX": cx, "clientY": cy]
                }
                self.bridge.request("region", payload: payload) { result in
                    let merged = result.map { snapshot.setting("region", $0) } ?? snapshot
                    self.addRegionMark(session: session, offset: offset, wallTime: wallTime, region: region,
                                       context: context, browser: merged)
                }
            }
        }
    }

    private func addRegionMark(session: Session, offset: Double, wallTime: String, region: CGRect?,
                               context: MarkContext, browser: JSONValue?) {
        let index = session.nextIndex()
        let name = String(format: "screenshots/%03d.png", index)
        let mark = Mark(index: index, kind: "screenshot", offsetSeconds: offset, wallTime: wallTime,
                        screenshot: name, region: region.map {
                            ["x": $0.minX, "y": $0.minY, "width": $0.width, "height": $0.height]
                        }, context: context, browser: browser)
        session.add(mark)
        didAdd(mark, to: session)
        NSSound(named: "Glass")?.play()
        onFlash?("Captured #\(index)")
        Task { @MainActor in
            do {
                try await recorder.screenshot(to: session.folder.appendingPathComponent(name), rect: region)
                if self.recordingFolder == session.folder { self.capturedShots.insert(index) }
            } catch {
                NSLog("ContextRecorder: screenshot failed: \(error)")
            }
        }
    }

    private func didAdd(_ mark: Mark, to session: Session) {
        guard session === self.session else { return }
        liveMarks = session.marks
    }

    /// Region in CG global points (top-left origin at the primary display, the space of the page's
    /// `screenX`/`screenY`) + pointer position in the same space, so the page can line up screen and
    /// viewport coordinates. The scale is the recorded display's, where the region is.
    private static func regionPayload(region: CGRect, display: DisplayGeometry, context: MarkContext) -> [String: Any] {
        var payload = pointerPayload(context: context)
        payload["rect"] = ["x": region.minX, "y": region.minY, "width": region.width, "height": region.height]
        payload["screenScale"] = display.scale
        return payload
    }

    /// Pointer position at keypress in CG global points + the backing scale of the display under it, so
    /// the page can find the element under the real pointer and convert screen coordinates to viewport
    /// coordinates. On the primary display these are the same numbers as display points.
    private static func pointerPayload(context: MarkContext) -> [String: Any] {
        let displays = TargetPicker.displays()
        var payload: [String: Any] = ["screenScale": displays.first?.scale ?? 2]
        if let m = context.mouse, let x = m["x"], let y = m["y"] {
            let p = CaptureGeometry.flip(CGPoint(x: x, y: y), height: TargetPicker.primaryHeight)
            payload["mouseScreen"] = ["x": p.x, "y": p.y]
            if let display = CaptureGeometry.display(at: p, in: displays) { payload["screenScale"] = display.scale }
        }
        return payload
    }

    // MARK: Processing

    /// Runs scripts/process_session.py (transcribe + frames + session.json). Also used to re-process a session.
    func process(_ folder: URL) {
        guard !processing.contains(folder) else { return }
        failed.remove(folder)
        guard let script = Self.processScriptURL() else {
            NSLog("ContextRecorder: process_session.py not found; skipping post-processing")
            failed.insert(folder)
            onProcessed?(folder, false)
            return
        }
        processing.insert(folder)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        // Login shell so PATH includes uv / parakeet-mlx / ffmpeg.
        process.arguments = ["-lc", "python3 \"$0\" \"$1\" >> \"$1/process.log\" 2>&1", script.path, folder.path]
        process.terminationHandler = { p in
            let ok = p.terminationStatus == 0
            DispatchQueue.main.async { [weak self] in self?.finishProcessing(folder, ok: ok) }
        }
        do { try process.run() } catch {
            NSLog("ContextRecorder: \(error)")
            finishProcessing(folder, ok: false)
        }
    }

    private func finishProcessing(_ folder: URL, ok: Bool) {
        processing.remove(folder)
        let done = ok && FileManager.default.fileExists(atPath: folder.appendingPathComponent("session.json").path)
        if !done { failed.insert(folder) }
        onProcessed?(folder, done)
    }

    nonisolated static func processScriptURL() -> URL? {
        let fm = FileManager.default
        if let env = ProcessInfo.processInfo.environment["CONTEXT_RECORDER_SCRIPT"], fm.fileExists(atPath: env) {
            return URL(fileURLWithPath: env)
        }
        if let bundled = Bundle.main.url(forResource: "process_session", withExtension: "py") { return bundled }
        // Dev fallback: running the bare binary from the repo.
        let repo = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("scripts/process_session.py")
        if fm.fileExists(atPath: repo.path) { return repo }
        return nil
    }

    // MARK: Errors

    @ObservationIgnored private var showingError = false

    private func handleError(_ error: Error) {
        NSLog("ContextRecorder error: \(error)")
        // A failing writer reports on every frame; one alert is enough.
        guard !showingError else { return }
        showingError = true
        defer { showingError = false }
        // The overlays would cover the alert.
        picker.cancel()
        let wasRecording = isRecording
        if phase == .starting {
            // Never got going: drop the empty folder so it doesn't litter the library.
            timer?.invalidate()
            timer = nil
            activity?.stop()
            activity = nil
            outline.hide()
            if let folder = session?.folder, liveMarks.isEmpty { try? FileManager.default.removeItem(at: folder) }
            session = nil
            recordingFolder = nil
            phase = .idle
        }
        let alert = NSAlert()
        alert.messageText = wasRecording ? "Recording stopped" : "Couldn't start recording"
        alert.informativeText = error.localizedDescription
        if !CGPreflightScreenCaptureAccess() {
            alert.informativeText += "\n\nContext Recorder needs Screen Recording permission. Turn it on in System Settings → Privacy & Security → Screen & System Audio Recording."
            alert.addButton(withTitle: "Open System Settings")
            alert.addButton(withTitle: "OK")
        }
        NSApp.activate()
        let response = alert.runModal()
        if alert.buttons.count > 1, response == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        if isRecording { stop() }
    }

    // MARK: Demo (dev runs only)

    /// `--demo recording` in a `--library` dev run fakes a recording so the live views can be worked on.
    /// `mic`: "live" fakes narration on the level meters, "stalled" a mic that delivers nothing, "off" a silent recording.
    func demoRecording(in folder: URL, mic: String = "live") {
        recordingFolder = folder
        phase = .recording
        elapsed = 83
        recordingMic = mic != "off"
        micStalled = mic == "stalled"
        if mic == "live" {
            // Speech-like: words of rising and falling loudness with short pauses between them.
            var t = 0.0
            timer = Timer.scheduledTimer(withTimeInterval: 1 / Recorder.levelsPerSecond, repeats: true) { [weak self] _ in
                t += 1 / Recorder.levelsPerSecond
                let word = max(0, sin(t * 5.3)) * (0.55 + 0.35 * sin(t * 1.7)) * (sin(t * 0.6) > -0.6 ? 1 : 0.1)
                let level = Float(min(0.9, 0.08 + word * 0.85 + Double.random(in: 0...0.1)))
                MainActor.assumeIsolated { self?.addMicLevel(level) }
            }
        }
        let ctx = MarkContext(appName: "Google Chrome", bundleID: "com.google.Chrome", windowTitle: "Pull request #42 · Checkout flow")
        liveMarks = [
            Mark(index: 1, kind: "mark", offsetSeconds: 12.4, wallTime: "", context: ctx),
            Mark(index: 2, kind: "screenshot", offsetSeconds: 41.0, wallTime: "", screenshot: "screenshots/002.png",
                 context: MarkContext(appName: "Xcode", bundleID: "com.apple.dt.Xcode", windowTitle: "SessionView.swift")),
            Mark(index: 3, kind: "mark", offsetSeconds: 77.9, wallTime: "", context: ctx),
        ]
    }

    /// `--demo processing` / `--demo failed`: show a session's pending states without running anything.
    func demoPending(_ folder: URL, failed isFailed: Bool) {
        if isFailed { failed.insert(folder) } else { processing.insert(folder) }
    }
}

/// Re-runs `apply` whenever any observable value it read changes. For AppKit views that mirror
/// `@Observable` state (menu-bar title, HUD panel sizing).
@MainActor
func observeContinuously(_ apply: @escaping @MainActor () -> Void) {
    withObservationTracking { apply() } onChange: {
        Task { @MainActor in observeContinuously(apply) }
    }
}
