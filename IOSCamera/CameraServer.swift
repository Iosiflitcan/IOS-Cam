import Foundation
import Network

/// Keeps an initialization segment and the most recent independently decodable HLS fragment.
final class FrameHub {
    private let queue = DispatchQueue(label: "ioscamera.frames")
    private var initData: Data?
    private var latest: Data?
    private var codec = "avc1.42E01E"
    private var listeners = [UUID: (Data?) -> Void]()
    func push(_ data: Data, initialization: Bool) {
        queue.async {
            if initialization {
                self.initData = data
                if let r = data.range(of: Data("avcC".utf8)), r.upperBound + 3 < data.count {
                    let b = [UInt8](data)
                    self.codec = String(format: "avc1.%02X%02X%02X", b[r.upperBound+1], b[r.upperBound+2], b[r.upperBound+3])
                    if data.range(of: Data("mp4a".utf8)) != nil { self.codec += ",mp4a.40.2" }
                }
            } else {
                self.latest = data
                for callback in self.listeners.values { callback(data) }
            }
        }
    }
    func subscribe(_ callback: @escaping (Data?) -> Void) -> (UUID, Data, Data?, String)? {
        queue.sync {
            guard let initial = initData else { return nil }
            let id = UUID(); listeners[id] = callback
            return (id, initial, latest, codec)
        }
    }
    func remove(_ id: UUID) { queue.async { self.listeners.removeValue(forKey: id) } }
    func reset() {
        queue.async {
            self.initData = nil; self.latest = nil
            for callback in self.listeners.values { callback(nil) }
            self.listeners.removeAll()
        }
    }
}

final class CameraServer {
    fileprivate let queue = DispatchQueue(label: "ioscamera.http")
    private let engine: CameraEngine
    let pin = String(format: "%04d", Int.random(in: 0...9999))
    private var listener: NWListener?
    fileprivate var clients = [UUID: HTTPClient]()
    private var tickets = [String: Date]()
    private var failures = [Date]()
    private let files: [String: (String, String)] = ["/":("control.html","text/html"), "/player.js":("player.js","application/javascript"),
        "/logo.svg":("logo.svg","image/svg+xml"), "/screen":("screen.html","text/html"), "/viewer":("control.html","text/html")]
    init(engine: CameraEngine) { self.engine = engine }

    func start() {
        queue.async {
            guard self.listener == nil else { return }
            do {
                let listener = try NWListener(using: .tcp, on: 8080)
                listener.service = NWListener.Service(name: "IOS Camera", type: "_ioscamera._tcp")
                listener.newConnectionHandler = { [weak self] connection in
                    guard let self = self, self.clients.count < 64, Self.localPeer(connection.endpoint) else { connection.cancel(); return }
                    let client = HTTPClient(connection: connection, server: self)
                    self.clients[client.id] = client; client.start()
                }
                listener.stateUpdateHandler = { [weak self] state in
                    if case .failed = state { self?.listener?.cancel(); self?.listener = nil }
                }
                self.listener = listener; listener.start(queue: self.queue)
            } catch { self.listener = nil }
        }
    }
    func stop() {
        queue.async {
            self.listener?.cancel(); self.listener = nil
            for client in Array(self.clients.values) { client.close() }
            self.tickets.removeAll(); self.failures.removeAll()
        }
    }
    private static func localPeer(_ endpoint: NWEndpoint) -> Bool {
        guard case let .hostPort(host, _) = endpoint, case let .ipv4(address) = host else { return false }
        return NetworkDiscovery.isLocal(String(describing: address))
    }
    private func cors(_ origin: String?) -> String {
        guard let origin = origin else { return "" }
        if origin == "null" { return "Access-Control-Allow-Origin: null\r\nVary: Origin\r\n" }
        if let url = URL(string: origin), url.scheme == "http", url.port == 8080, let host = url.host,
           host == "localhost" || NetworkDiscovery.isLocal(host) {
            return "Access-Control-Allow-Origin: \(origin)\r\nVary: Origin\r\n"
        }
        return ""
    }
    fileprivate func handle(_ client: HTTPClient, method: String, path: String, headers: [String:String], body: Data) {
        let cross = cors(headers["origin"])
        if method == "OPTIONS", !cross.isEmpty, ["/api/pair", "/api/status", "/api/h264"].contains(path) {
            client.reply(204, "text/plain", Data(), cross + "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\nAccess-Control-Allow-Headers: Authorization\r\nAccess-Control-Allow-Private-Network: true\r\n"); return
        }
        if method == "GET", let (file, type) = files[path] {
            let parts = file.split(separator: ".")
            if parts.count == 2, let url = Bundle.main.url(forResource: String(parts[0]), withExtension: String(parts[1]), subdirectory: "Web"),
               let data = try? Data(contentsOf: url) {
                let live = engine.state.get()["direct"] as? Bool ?? false
                client.reply(200, type, data, cross + "X-Camera-Live: \(live ? 1 : 0)\r\n"); return
            }
            client.reply(404, "text/plain", Data()); return
        }
        if method == "GET", path == "/api/hello" {
            let live = engine.state.get()["direct"] as? Bool ?? false
            client.json(200, ["app":"ioscamera", "version":1, "port":8080, "name":"IOS Camera iPhone", "live":live], cross); return
        }
        let now = Date(); failures.removeAll { now.timeIntervalSince($0) >= 60 }; tickets = tickets.filter { $0.value > now }
        guard failures.count < 8 else { client.json(429, ["error":"Prea multe încercări. Așteaptă un minut."], cross); return }
        let auth = headers["authorization"] ?? ""
        let exchange = method == "POST" && path == "/api/pair/exchange"
        let authorized: Bool
        if exchange, auth.hasPrefix("Pair ") { authorized = tickets.removeValue(forKey: String(auth.dropFirst(5))) != nil }
        else { authorized = !exchange && auth == "Bearer " + pin }
        guard authorized else { failures.append(now); client.json(401, ["error":"Cod invalid."], cross); return }
        if exchange { client.json(200, ["token":pin], cross); return }
        if method == "POST", path == "/api/pair" {
            let ticket = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            if tickets.count >= 64 { tickets.removeAll() }
            tickets[ticket] = now.addingTimeInterval(30); client.json(200, ["ticket":ticket], cross); return
        }
        if method == "GET", path == "/api/status" { client.json(200, engine.state.get(), cross); return }
        if method == "GET", path == "/api/discover" {
            NetworkDiscovery.scan { [weak self, weak client] cameras in
                self?.queue.async { client?.json(200, ["cameras":cameras], cross) }
            }; return
        }
        if method == "GET", path == "/api/h264" {
            guard let subscription = engine.frames.subscribe({ [weak client] data in
                self.queue.async { if let data = data { client?.stream(data) } else { client?.close() } }
            }) else { client.json(503, ["error":"Pornește Camera IP și așteaptă encoderul."], cross); return }
            let (id, initial, latest, codec) = subscription
            client.subscription = id
            let header = "HTTP/1.1 200 OK\r\nContent-Type: video/mp4; codecs=\"\(codec)\"\r\nCache-Control: no-store\r\nConnection: close\r\n\(cross)\r\n"
            var first = Data(header.utf8); first.append(initial); if let latest = latest { first.append(latest) }
            client.stream(first); return
        }
        if method == "POST", path == "/api/command",
           let object = (try? JSONSerialization.jsonObject(with: body)) as? [String:Any], let action = object["action"] as? String {
            engine.command(action, object["body"] as? [String:Any] ?? [:]) { [weak self, weak client] error in
                self?.queue.async { client?.json(error == nil ? 200 : 400, ["ok":error == nil, "error":error ?? ""], cross) }
            }; return
        }
        client.json(404, ["error":"Endpoint necunoscut."], cross)
    }
    fileprivate func unsubscribe(_ id: UUID) { engine.frames.remove(id) }
}

private final class HTTPClient {
    let id = UUID()
    var subscription: UUID?
    private let connection: NWConnection
    private weak var server: CameraServer?
    private var buffer = Data(), closed = false, handled = false, pending = 0
    init(connection: NWConnection, server: CameraServer) { self.connection = connection; self.server = server }
    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state { case .ready: self?.receive(); case .failed, .cancelled: self?.close(); default: break }
        }
        if let queue = server?.queue {
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 8) { [weak self] in if self?.handled == false { self?.close() } }
        } else { close() }
    }
    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, complete, error in
            guard let self = self, !self.closed else { return }
            if let data = data { self.buffer.append(data) }
            guard self.buffer.count <= 32768 else { self.close(); return }
            if let end = self.buffer.range(of: Data("\r\n\r\n".utf8)) {
                let lines = String(decoding: self.buffer[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                let request = lines[0].split(separator: " ")
                guard request.count == 3 else { self.close(); return }
                var headers = [String:String]()
                for line in lines.dropFirst() {
                    if let colon = line.firstIndex(of: ":") { headers[String(line[..<colon]).lowercased()] = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces) }
                }
                let length = Int(headers["content-length"] ?? "0") ?? -1
                guard length >= 0, length <= 16384, headers["transfer-encoding"] == nil else { self.close(); return }
                if self.buffer.count >= end.upperBound + length {
                    let body = self.buffer.subdata(in: end.upperBound..<(end.upperBound + length))
                    self.handled = true
                    self.server?.handle(self, method: String(request[0]), path: String(request[1]), headers: headers, body: body); return
                }
            }
            if complete || error != nil { self.close() } else { self.receive() }
        }
    }
    func json(_ code: Int, _ object: [String:Any], _ extra: String = "") {
        let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
        reply(code, "application/json", data, extra)
    }
    func reply(_ code: Int, _ type: String, _ data: Data, _ extra: String = "") {
        guard !closed else { return }
        let head = "HTTP/1.1 \(code) Response\r\nContent-Type: \(type)\r\nContent-Length: \(data.count)\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nX-IOSCamera: 1\r\n\(extra)Connection: close\r\n\r\n"
        var packet = Data(head.utf8); packet.append(data)
        connection.send(content: packet, completion: .contentProcessed { [weak self] _ in self?.close() })
    }
    func stream(_ data: Data) {
        guard !closed else { return }
        pending += data.count
        if pending > 32_000_000 { close(); return }
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self = self else { return }; self.pending -= data.count
            if error != nil { self.close() }
        })
    }
    func close() {
        guard !closed else { return }; closed = true
        if let id = subscription { server?.unsubscribe(id) }
        connection.stateUpdateHandler = nil; connection.cancel(); server?.clients.removeValue(forKey: id)
    }
}
