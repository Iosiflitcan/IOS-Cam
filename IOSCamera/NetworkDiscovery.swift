import Foundation
import Network
import Darwin

enum NetworkDiscovery {
    static func addresses() -> [String] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var result = [String](), cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let p = cursor {
            let item = p.pointee; cursor = item.ifa_next
            guard let addr = item.ifa_addr, Int32(addr.pointee.sa_family) == AF_INET,
                  (item.ifa_flags & UInt32(IFF_UP)) != 0, (item.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            let name = String(cString: item.ifa_name)
            guard name.hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                let ip = String(cString: host)
                if isLocal(ip) && !result.contains(ip) { result.append(ip) }
            }
        }
        return result
    }

    static func isLocal(_ ip: String) -> Bool {
        let p = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard p.count == 4, p.allSatisfy({ if let n = Int($0) { return (0...255).contains(n) && String(n) == $0 }; return false }) else { return false }
        let n = p.compactMap { Int($0) }
        return n[0] == 10 || n[0] == 127 || (n[0] == 192 && n[1] == 168) ||
               (n[0] == 172 && (16...31).contains(n[1])) || (n[0] == 169 && n[1] == 254)
    }

    /// Bounded TCP discovery works without the restricted multicast entitlement.
    static func scan(completion: @escaping ([[String: Any]]) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let prefixes = Set(addresses().filter { !$0.hasPrefix("127.") }.map { $0.split(separator: ".").dropLast().joined(separator: ".") })
            let operations = OperationQueue(); operations.maxConcurrentOperationCount = 24
            let lock = NSLock(); var found = [[String: Any]]()
            for prefix in prefixes {
                for suffix in 1...254 {
                    let ip = "\(prefix).\(suffix)"
                    operations.addOperation {
                        let done = DispatchSemaphore(value: 0)
                        let probe = CameraProbe(ip: ip) { camera in
                            if let camera = camera { lock.lock(); found.append(camera); lock.unlock() }
                            done.signal()
                        }
                        probe.start(); done.wait()
                    }
                }
            }
            operations.waitUntilAllOperationsAreFinished()
            completion(found.sorted { ($0["ip"] as? String ?? "") < ($1["ip"] as? String ?? "") })
        }
    }
}

private final class CameraProbe {
    private static let queue = DispatchQueue(label: "ioscamera.probes")
    private let ip: String
    private let connection: NWConnection
    private let completion: ([String: Any]?) -> Void
    private var finished = false
    private var bytes = Data()
    init(ip: String, completion: @escaping ([String: Any]?) -> Void) {
        self.ip = ip; self.completion = completion
        connection = NWConnection(host: NWEndpoint.Host(ip), port: 8080, using: .tcp)
    }
    func start() {
        Self.queue.asyncAfter(deadline: .now() + 0.85) { self.finish(nil) }
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                let request = Data("GET / HTTP/1.1\r\nHost: \(self.ip):8080\r\nConnection: close\r\n\r\n".utf8)
                self.connection.send(content: request, completion: .contentProcessed { error in
                    if error != nil { self.finish(nil) } else { self.read() }
                })
            case .failed, .cancelled: self.finish(nil)
            default: break
            }
        }
        connection.start(queue: Self.queue)
    }
    private func read() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, complete, error in
            if let data = data { self.bytes.append(data) }
            let text = String(decoding: self.bytes, as: UTF8.self)
            if text.range(of: "IOS CAMERA", options: .caseInsensitive) != nil {
                self.finish(["ip":self.ip,"name":"IOS Camera","live":text.contains("X-Camera-Live: 1")]); return
            }
            if complete || error != nil || self.bytes.count >= 8192 { self.finish(nil) } else { self.read() }
        }
    }
    private func finish(_ camera: [String: Any]?) {
        guard !finished else { return }; finished = true
        connection.stateUpdateHandler = nil; connection.cancel(); completion(camera)
    }
}
