import Foundation
import Network

/// Local WebSocket server the Chrome extension connects to (ws://127.0.0.1:47823).
///
/// Extension → app:  {"type":"hello", "version"}                 on connect: the extension's manifest version
///                   {"type":"event", "event":{...}}            streamed page events (clicks, nav, errors, failed requests)
///                   {"type":"result", "id", "data"}            reply to a request; for viewports, data is
///                       {"windows":[{"id","left","top","width","height","metrics"?}]}, one per normal browser
///                       window (last-focused first), where metrics holds the active page's screenX, screenY,
///                       outerWidth, outerHeight, innerWidth, innerHeight and devicePixelRatio
///                   {"type":"page-capture", "id", "data"}      base64 MHTML of the page, after a snapshot with capturePage
/// App → extension:  {"type":"snapshot", "id", "payload", "capturePage"}  "what's under the mouse right now?" (+ save the page)
///                       payload: `CaptureGeometry.pagePayload`; its windowBounds picks the browser window
///                   {"type":"region", "id", "payload"}         "which elements are inside this screen rectangle?"
///                       payload: the snapshot's, with rect and the tabId from the snapshot's reply
///                   {"type":"viewports", "id"}                 "where are the browser windows and their pages?"
///                   {"type":"reload"}                          reload from disk (the app installed newer files)
///
/// Only connections whose Origin is a chrome-extension:// URL are accepted, so web pages can't connect.
final class BrowserBridge {
    static let port: UInt16 = 47823

    var onEvent: ((JSONValue) -> Void)?          // main queue
    var onConnectionsChanged: ((Int) -> Void)?   // main queue
    var onHello: ((String) -> Void)?             // main queue; the extension's version
    enum PageCapture { case success(Data), failure(String) }
    var onPageCapture: ((String, PageCapture) -> Void)? // bridge queue; (request id, MHTML bytes or error)

    private let queue = DispatchQueue(label: "context-recorder.bridge")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var pending: [String: (JSONValue?) -> Void] = [:]

    func start() {
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = 128 * 1024 * 1024 // MHTML page captures can be large
        ws.setClientRequestHandler(queue) { _, headers in
            let origin = headers.first { $0.name.lowercased() == "origin" }?.value ?? ""
            let allowed = origin.isEmpty || origin.hasPrefix("chrome-extension://")
            if !allowed { NSLog("ContextRecorder: rejected browser bridge connection from origin \(origin)") }
            return NWProtocolWebSocket.Response(status: allowed ? .accept : .reject, subprotocol: nil, additionalHeaders: nil)
        }
        let params = NWParameters(tls: nil, tcp: NWProtocolTCP.Options())
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
        params.allowLocalEndpointReuse = true
        do {
            let listener = try NWListener(using: params)
            listener.newConnectionHandler = { [weak self] conn in self?.accept(conn) }
            listener.stateUpdateHandler = { state in
                if case .failed(let error) = state { NSLog("ContextRecorder: browser bridge failed: \(error)") }
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            NSLog("ContextRecorder: could not start browser bridge: \(error)")
        }
    }

    /// Send a request to the extension. Completes on main with nil if no extension answers in time.
    func request(_ type: String, id: String = String(UUID().uuidString.prefix(8)).lowercased(),
                 payload: [String: Any]? = nil, capturePage: Bool = false, timeout: TimeInterval = 1.5,
                 completion: @escaping (JSONValue?) -> Void) {
        queue.async {
            guard !self.connections.isEmpty else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            self.pending[id] = { value in DispatchQueue.main.async { completion(value) } }
            var message: [String: Any] = ["type": type, "id": id, "capturePage": capturePage]
            if let payload { message["payload"] = payload }
            // Only the first connection: multiple Chrome profiles would otherwise race.
            if let conn = self.connections.values.first { self.send(message, on: conn) }
            self.queue.asyncAfter(deadline: .now() + timeout) {
                self.pending.removeValue(forKey: id)?(nil)
            }
        }
    }

    /// The browser's windows and page sizes, for the target picker's hints. Empty when no extension answers
    /// within 300 ms.
    func viewports(completion: @escaping ([BrowserWindow]) -> Void) {
        struct Reply: Decodable { var windows: [BrowserWindow] }
        request("viewports", timeout: 0.3) { data in
            let reply = data.flatMap { try? JSONDecoder().decode(Reply.self, from: JSONEncoder().encode($0)) }
            completion(reply?.windows ?? [])
        }
    }

    /// Ask every connected extension to reload itself from disk.
    func reloadExtensions() {
        queue.async {
            for conn in self.connections.values { self.send(["type": "reload"], on: conn) }
        }
    }

    // MARK: Connections

    private func accept(_ conn: NWConnection) {
        let key = ObjectIdentifier(conn)
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.connections[key] = conn
                self.notifyCount()
            case .failed, .cancelled:
                if self.connections.removeValue(forKey: key) != nil { self.notifyCount() }
            default:
                break
            }
        }
        conn.start(queue: queue)
        receive(on: conn)
    }

    private func receive(on conn: NWConnection) {
        conn.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, !data.isEmpty { self.handle(data) }
            if error == nil { self.receive(on: conn) } else { conn.cancel() }
        }
    }

    private func handle(_ data: Data) {
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: data) else { return }
        switch message["type"]?.stringValue {
        case "event":
            if let event = message["event"] { DispatchQueue.main.async { self.onEvent?(event) } }
        case "result":
            if let id = message["id"]?.stringValue, let callback = pending.removeValue(forKey: id) {
                callback(message["data"])
            }
        case "page-capture":
            guard let id = message["id"]?.stringValue else { break }
            if let b64 = message["data"]?.stringValue, let bytes = Data(base64Encoded: b64) {
                onPageCapture?(id, .success(bytes))
            } else {
                let error = message["error"]?.stringValue ?? "capture arrived without data"
                NSLog("ContextRecorder: page capture \(id) failed: \(error)")
                onPageCapture?(id, .failure(error))
            }
        case "hello":
            if let version = message["version"]?.stringValue { DispatchQueue.main.async { self.onHello?(version) } }
        default:
            break // ping
        }
    }

    private func send(_ object: [String: Any], on conn: NWConnection) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "message", metadata: [meta])
        conn.send(content: data, contentContext: context, isComplete: true, completion: .idempotent)
    }

    private func notifyCount() {
        let count = connections.count
        DispatchQueue.main.async { self.onConnectionsChanged?(count) }
    }
}
