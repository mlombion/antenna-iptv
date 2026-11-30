import Foundation

/// While a movie plays on an LG TV: a small web server on this device, on the home network.
/// - `/<token>/report?s=<json>`: the TV says what it's doing every 2 seconds (state, position, tracks); the answer
///   carries the remote's button presses waiting for it (`{"cmds":[{"action":"pause"}]}`). An LG TV has no
///   listener of its own to send them to, so they ride back on its reports.
/// - `/<token>/media/<name>`: the video, relayed from somewhere only this device can read: the torrent engine's
///   loopback server, or a source that needs its own request headers.
/// - `/p/<pair key>/torrent?d=<json>`: the TV asks this device to stream a torrent picked on the TV (a TV app can't
///   download torrents). The pair key is this device's own, kept for good, and reaches the TV with every request
///   this device sends it.
/// Every address carries a random token that changes with each movie, so nothing else on the network can use it.
final class PhoneLink: @unchecked Sendable {
    static let shared = PhoneLink()

    private let lock = NSLock()
    private var listener: Int32 = -1
    private var port: UInt16 = 0
    private var token = ""
    private var media: URL?
    private var mediaHeaders: [String: String] = [:]
    private var pending: [[String: Any]] = []
    private var reportHandler: (@Sendable ([String: Any]) -> Void)?
    /// A torrent picked on the TV: answers `["ok": true]` or `["ok": false, "error": …]`. Runs off the main thread.
    var torrentRequestHandler: (@Sendable ([String: Any]) -> [String: Any])?
    /// What an LG TV is playing (every few seconds while it plays anything): answers with the remote's presses for it.
    var stateHandler: (@Sendable ([String: Any]) -> [[String: Any]])?

    /// Listens from launch on, so a TV that is already playing finds this device as soon as Antenna opens.
    func startListening() { try? listen() }
    private let pairKey: String = {
        if let k = UserDefaults.standard.string(forKey: "phoneLinkPairKey"), k.count >= 32 { return k }
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let k = bytes.map { String(format: "%02x", $0) }.joined()
        UserDefaults.standard.set(k, forKey: "phoneLinkPairKey")
        return k
    }()

    /// How the TV reaches this device later (for torrents picked on the TV): `{url, name}`.
    func phoneInfo(toward host: String, name: String) -> [String: String]? {
        try? listen()
        lock.lock(); let p = port; lock.unlock()
        guard p > 0, let ip = Self.localAddress(toward: host) else { return nil }
        return ["url": "http://\(ip):\(p)/p/\(pairKey)", "name": name]
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    // MARK: Session

    /// Starts listening (once) and begins a new session with a fresh token. Returns the token.
    func begin(onReport: @escaping @Sendable ([String: Any]) -> Void) throws -> String {
        try listen()
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let t = bytes.map { String(format: "%02x", $0) }.joined()
        lock.lock()
        token = t; pending = []; media = nil; mediaHeaders = [:]; reportHandler = onReport
        lock.unlock()
        return t
    }

    /// Ends the session: the token stops working and the relay stops.
    func end() {
        lock.lock()
        token = ""; pending = []; media = nil; mediaHeaders = [:]; reportHandler = nil
        lock.unlock()
    }

    /// What `/media/` relays.
    func setMedia(_ url: URL?, headers: [String: String] = [:]) {
        lock.lock(); media = url; mediaHeaders = headers; lock.unlock()
    }

    /// A button press for the TV, delivered with its next report.
    func send(_ command: [String: Any]) {
        lock.lock(); pending.append(command); lock.unlock()
    }

    /// `http://<this device's address toward the TV>:<port>/<token>`.
    func baseURL(toward host: String) -> URL? {
        lock.lock(); let t = token, p = port; lock.unlock()
        guard !t.isEmpty, p > 0, let ip = Self.localAddress(toward: host) else { return nil }
        return URL(string: "http://\(ip):\(p)/\(t)")
    }

    // MARK: Server

    private func listen() throws {
        lock.lock(); defer { lock.unlock() }
        if listener >= 0 { return }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure(message: "Couldn't open a connection for the TV.") }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = INADDR_ANY
        // The same port each time when it's free, so the address the TV keeps still works after this app restarts
        addr.sin_port = UInt16(8783).bigEndian
        var bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        if bound != 0 {
            addr.sin_port = 0
            bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        }
        guard bound == 0, Darwin.listen(fd, 16) == 0 else { close(fd); throw Failure(message: "Couldn't open a connection for the TV.") }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        listener = fd
        port = UInt16(bigEndian: addr.sin_port)
        let t = Thread { [weak self] in
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { break }
                var noSigPipe: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
                let worker = Thread { self?.serve(client); close(client) }
                worker.start()
            }
        }
        t.name = "phone-link"
        t.start()
    }

    private func serve(_ fd: Int32) {
        var request = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while request.count < 32_768 {
            let n = recv(fd, &buf, buf.count, 0)
            if n <= 0 { return }
            request.append(buf, count: n)
            if request.range(of: Data("\r\n\r\n".utf8)) != nil { break }
        }
        let lines = String(decoding: request, as: UTF8.self).components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count >= 2, let url = URLComponents(string: String(parts[1])) else { return }
        let method = String(parts[0])
        let segments = url.path.split(separator: "/").map(String.init)
        if segments.count == 3, segments[0] == "p", segments[1] == pairKey, segments[2] == "state" {
            let s = url.queryItems?.first { $0.name == "s" }?.value ?? "{}"
            let body = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] ?? [:]
            let cmds = stateHandler?(body) ?? []
            let reply = (try? JSONSerialization.data(withJSONObject: ["cmds": cmds])) ?? Data("{\"cmds\":[]}".utf8)
            write(fd, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nAccess-Control-Allow-Origin: *\r\nCache-Control: no-store\r\n"
                + "Content-Length: \(reply.count)\r\nConnection: close\r\n\r\n")
            _ = Self.writeAll(fd, reply)
            return
        }
        if segments.count == 3, segments[0] == "p", segments[1] == pairKey, segments[2] == "torrent" {
            let d = url.queryItems?.first { $0.name == "d" }?.value ?? "{}"
            let body = (try? JSONSerialization.jsonObject(with: Data(d.utf8))) as? [String: Any] ?? [:]
            let answer = torrentRequestHandler?(body) ?? ["ok": false, "error": "Open Antenna on this phone and try again."]
            let reply = (try? JSONSerialization.data(withJSONObject: answer)) ?? Data("{}".utf8)
            write(fd, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nAccess-Control-Allow-Origin: *\r\nCache-Control: no-store\r\n"
                + "Content-Length: \(reply.count)\r\nConnection: close\r\n\r\n")
            _ = Self.writeAll(fd, reply)
            return
        }
        lock.lock(); let t = token; lock.unlock()
        guard segments.count >= 2, !t.isEmpty, segments[0] == t else {
            write(fd, "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"); return
        }
        switch segments[1] {
        case "report":
            let s = url.queryItems?.first { $0.name == "s" }?.value ?? "{}"
            let body = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any] ?? [:]
            lock.lock()
            let cmds = pending, handler = reportHandler
            pending = []
            lock.unlock()
            handler?(body)
            let reply = (try? JSONSerialization.data(withJSONObject: ["cmds": cmds])) ?? Data("{\"cmds\":[]}".utf8)
            write(fd, "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nAccess-Control-Allow-Origin: *\r\nCache-Control: no-store\r\n"
                + "Content-Length: \(reply.count)\r\nConnection: close\r\n\r\n")
            _ = Self.writeAll(fd, reply)
        case "media":
            let range = lines.first { $0.lowercased().hasPrefix("range:") }.map { String($0.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
            relay(fd, head: method == "HEAD", range: range)
        default:
            write(fd, "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        }
    }

    /// Relays the media with the TV's Range header, so seeking works.
    private func relay(_ fd: Int32, head: Bool, range: String?) {
        lock.lock(); let source = media, headers = mediaHeaders; lock.unlock()
        guard let source else { write(fd, "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"); return }
        var req = URLRequest(url: source, timeoutInterval: 60)
        req.httpMethod = head ? "HEAD" : "GET"
        if let range { req.setValue(range, forHTTPHeaderField: "Range") }
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let pipe = Pipe(fd: fd)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 24 * 3600
        let session = URLSession(configuration: config, delegate: pipe, delegateQueue: nil)
        session.dataTask(with: req).resume()
        pipe.done.wait()
        session.invalidateAndCancel()
    }

    /// Writes what the source sends straight to the TV's connection.
    private final class Pipe: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        let fd: Int32
        let done = DispatchSemaphore(value: 0)
        private var started = false
        init(fd: Int32) { self.fd = fd }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            let h = response as? HTTPURLResponse
            let code = h?.statusCode ?? 200
            var head = "HTTP/1.1 \(code) \(code == 206 ? "Partial Content" : code == 200 ? "OK" : "Status")\r\n"
            for name in ["Content-Type", "Content-Length", "Content-Range"] {
                if let v = h?.value(forHTTPHeaderField: name) { head += "\(name): \(v)\r\n" }
            }
            head += "Accept-Ranges: bytes\r\nConnection: close\r\n\r\n"
            started = true
            if PhoneLink.writeAll(fd, Data(head.utf8)) { completionHandler(.allow) } else { completionHandler(.cancel) }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            if !PhoneLink.writeAll(fd, data) { dataTask.cancel() }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if !started { _ = PhoneLink.writeAll(fd, Data("HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)) }
            done.signal()
        }
    }

    private func write(_ fd: Int32, _ s: String) { _ = Self.writeAll(fd, Data(s.utf8)) }

    fileprivate static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            guard var p = raw.baseAddress else { return true }
            var left = raw.count
            while left > 0 {
                let n = Darwin.send(fd, p, left, 0)
                if n <= 0 { return false }
                p += n; left -= n
            }
            return true
        }
    }

    /// This device's own address on the network that reaches `host` (asks the system which interface it would use).
    static func localAddress(toward host: String) -> String? {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var dest = sockaddr_in()
        dest.sin_family = sa_family_t(AF_INET)
        dest.sin_port = UInt16(9).bigEndian
        guard inet_pton(AF_INET, host, &dest.sin_addr) == 1 else { return nil }
        let ok = withUnsafePointer(to: &dest) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard ok == 0 else { return nil }
        var local = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &local) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        var out = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &local.sin_addr, &out, socklen_t(INET_ADDRSTRLEN)) != nil else { return nil }
        let ip = String(cString: out)
        return ip == "0.0.0.0" ? nil : ip
    }
}
