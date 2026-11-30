import Foundation

/// An LG TV (webOS). It has no "Antenna Connect" listener, so the phone talks to the TV's own remote service
/// instead (a websocket on port 3001, or 3000 on older sets) and asks it to open the Antenna app on a channel.
/// The Antenna app on the TV reads the request and plays. The first time, the TV shows a prompt to accept this
/// phone; it hands back a key that is kept for next time.
final class LGLink: NSObject, URLSessionDelegate, @unchecked Sendable {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// The Antenna app's id on the TV (LGwebOS/app/appinfo.json).
    static let appID = "com.malick.antenna.lg"
    fileprivate static let permissions = ["LAUNCH", "CLOSE", "CONTROL_AUDIO"]
    /// The phone remote's own pairing (the TV asks once more): the pointer, the remote's buttons and typing.
    fileprivate static let remotePermissions = ["LAUNCH", "CLOSE", "CONTROL_AUDIO", "CONTROL_MOUSE_AND_KEYBOARD", "CONTROL_INPUT_TEXT",
                                                "CONTROL_INPUT_MEDIA_PLAYBACK", "CONTROL_INPUT_TV", "CONTROL_INPUT_JOYSTICK", "READ_RUNNING_APPS"]

    static let shared = LGLink()
    fileprivate lazy var session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: nil)

    // MARK: What the phone asks for

    /// Opens Antenna on the TV with launch parameters (`["play": ["id": 123]]`, or `["play": ["url": …, "name": …]]`).
    func launch(host: String, tv: String, params: [String: Any]) async throws {
        _ = try await request(host: host, tv: tv, uri: "ssap://system.launcher/launch", payload: ["id": Self.appID, "params": params])
    }

    /// Closes the Antenna app on the TV (that stops the channel).
    func close(host: String, tv: String) async throws {
        _ = try await request(host: host, tv: tv, uri: "ssap://system.launcher/close", payload: ["id": Self.appID])
    }

    func volume(host: String, tv: String, up: Bool) async throws {
        _ = try await request(host: host, tv: tv, uri: up ? "ssap://audio/volumeUp" : "ssap://audio/volumeDown", payload: [:])
    }

    /// Whether this phone has been accepted by the TV before.
    static func isPaired(tv: String) -> Bool { UserDefaults.standard.string(forKey: "lgKey." + tv) != nil }

    // MARK: Protocol

    private func request(host: String, tv: String, uri: String, payload: [String: Any]) async throws -> [String: Any] {
        let task = try await open(host: host, tv: tv)
        defer { task.cancel(with: .goingAway, reason: nil) }
        try await send(task, ["id": "req", "type": "request", "uri": uri, "payload": payload])
        let end = Date().addingTimeInterval(10)
        while Date() < end {
            let j = try await receive(task, timeout: end.timeIntervalSinceNow)
            guard j["id"] as? String == "req" else { continue }
            let p = j["payload"] as? [String: Any] ?? [:]
            if j["type"] as? String == "error" || p["returnValue"] as? Bool == false {
                throw Failure(message: (p["errorText"] as? String) ?? (j["error"] as? String) ?? "The TV said no.")
            }
            return p
        }
        throw Failure(message: "The TV didn't answer.")
    }

    /// Opens the websocket and registers this phone. Tries the encrypted port first, then the plain one.
    private func open(host: String, tv: String) async throws -> URLSessionWebSocketTask {
        var last: Error = Failure(message: "Couldn't reach the TV. Make sure it's on and on the same Wi-Fi.")
        for address in ["wss://\(host):3001", "ws://\(host):3000"] {
            guard let url = URL(string: address) else { continue }
            let task = session.webSocketTask(with: url)
            task.resume()
            do {
                try await register(task, tv: tv)
                return task
            } catch let f as Failure where f.message.hasPrefix("The TV refused") {
                task.cancel(with: .goingAway, reason: nil)
                throw f
            } catch {
                task.cancel(with: .goingAway, reason: nil)
                last = error
            }
        }
        throw last
    }

    fileprivate func register(_ task: URLSessionWebSocketTask, tv: String, slot: String = "lgKey.", permissions: [String] = LGLink.permissions) async throws {
        try await send(task, ["id": "hello", "type": "hello", "payload": [String: Any]()])
        _ = try await receive(task, timeout: 6)
        try await send(task, ["id": "sysinfo", "type": "request", "uri": "ssap://system/getSystemInfo", "payload": [String: Any]()])
        _ = try await receive(task, timeout: 6)
        var payload: [String: Any] = ["forcePairing": false, "pairingType": "PROMPT",
                                      "manifest": ["appVersion": "1.1", "manifestVersion": 1, "permissions": permissions] as [String: Any]]
        if let key = UserDefaults.standard.string(forKey: slot + tv) { payload["client-key"] = key }
        try await send(task, ["id": "register_0", "type": "register", "payload": payload])
        var end = Date().addingTimeInterval(8)
        while true {
            let j = try await receive(task, timeout: max(0.5, end.timeIntervalSinceNow))
            guard j["id"] as? String == "register_0" else { continue }
            let p = j["payload"] as? [String: Any] ?? [:]
            switch j["type"] as? String {
            case "registered":
                if let key = p["client-key"] as? String { UserDefaults.standard.set(key, forKey: slot + tv) }
                return
            case "response":
                // The TV is asking someone to accept this phone: give them a minute
                if p["pairingType"] as? String == "PROMPT" { end = Date().addingTimeInterval(60) }
            case "error":
                UserDefaults.standard.removeObject(forKey: slot + tv)
                throw Failure(message: "The TV refused the connection. Accept it on the TV when it asks.")
            default: break
            }
        }
    }

    fileprivate func send(_ task: URLSessionWebSocketTask, _ object: [String: Any]) async throws {
        let data = try JSONSerialization.data(withJSONObject: object)
        try await task.send(.string(String(decoding: data, as: UTF8.self)))
    }

    /// The next message, or a failure when `timeout` seconds pass first.
    fileprivate func receive(_ task: URLSessionWebSocketTask, timeout: TimeInterval) async throws -> [String: Any] {
        let text: String = try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                switch try await task.receive() {
                case .string(let s): return s
                case .data(let d): return String(decoding: d, as: UTF8.self)
                @unknown default: return "{}"
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(max(0.1, timeout) * 1_000_000_000))
                throw Failure(message: "The TV didn't answer.")
            }
            defer { group.cancelAll() }
            return try await group.next() ?? "{}"
        }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
    }

    // MARK: The phone as a remote for the whole TV

    /// A live line to the TV for the phone remote: LG's pointer socket (moves, clicks, scrolling, the remote's buttons)
    /// and its keyboard service (typing). Kept open while the remote screen is up.
    final class Remote: @unchecked Sendable {
        private var control: URLSessionWebSocketTask?
        private var pointer: URLSessionWebSocketTask?
        private var seq = 0
        private let lock = NSLock()

        /// Opens both lines; the first time, the TV asks to accept the phone remote.
        func open(host: String, tv: String) async throws {
            let link = LGLink.shared
            var last: Error = Failure(message: "Couldn't reach the TV. Make sure it's on and on the same Wi-Fi.")
            for address in ["wss://\(host):3001", "ws://\(host):3000"] {
                guard let url = URL(string: address) else { continue }
                let task = link.session.webSocketTask(with: url)
                task.resume()
                do {
                    try await link.register(task, tv: tv, slot: "lgRemoteKey.", permissions: LGLink.remotePermissions)
                    try await link.send(task, ["id": "ptr", "type": "request", "uri": "ssap://com.webos.service.networkinput/getPointerInputSocket", "payload": [String: Any]()])
                    var path: String?
                    let end = Date().addingTimeInterval(8)
                    while path == nil, Date() < end {
                        let j = try await link.receive(task, timeout: end.timeIntervalSinceNow)
                        if j["id"] as? String == "ptr" {
                            if j["type"] as? String == "error" { throw Failure(message: "The TV refused the remote. Accept this phone on the TV when it asks.") }
                            path = (j["payload"] as? [String: Any])?["socketPath"] as? String
                        }
                    }
                    guard let path, let purl = URL(string: path) else { throw Failure(message: "The TV didn't open its remote.") }
                    let p = link.session.webSocketTask(with: purl)
                    p.resume()
                    lock.lock(); control = task; pointer = p; lock.unlock()
                    return
                } catch let f as Failure where f.message.hasPrefix("The TV refused") {
                    task.cancel(with: .goingAway, reason: nil)
                    throw f
                } catch {
                    task.cancel(with: .goingAway, reason: nil)
                    last = error
                }
            }
            throw last
        }

        func close() {
            lock.lock(); let c = control, p = pointer; control = nil; pointer = nil; lock.unlock()
            c?.cancel(with: .goingAway, reason: nil)
            p?.cancel(with: .goingAway, reason: nil)
        }

        var isOpen: Bool { lock.lock(); defer { lock.unlock() }; return pointer != nil }

        private func sendPointer(_ text: String) {
            lock.lock(); let p = pointer; lock.unlock()
            p?.send(.string(text)) { _ in }
        }
        func move(dx: Double, dy: Double) { sendPointer("type:move\ndx:\(Int(dx.rounded()))\ndy:\(Int(dy.rounded()))\ndown:0\n\n") }
        func scroll(dx: Double, dy: Double) { sendPointer("type:scroll\ndx:\(Int(dx.rounded()))\ndy:\(Int(dy.rounded()))\n\n") }
        func click() { sendPointer("type:click\n\n") }
        /// LG's button names: UP DOWN LEFT RIGHT ENTER BACK HOME EXIT MENU VOLUMEUP VOLUMEDOWN MUTE CHANNELUP CHANNELDOWN PLAY PAUSE …
        func button(_ name: String) { sendPointer("type:button\nname:\(name)\n\n") }

        private func request(_ uri: String, _ payload: [String: Any]) {
            lock.lock(); let c = control; seq += 1; let id = "r\(seq)"; lock.unlock()
            guard let c, let data = try? JSONSerialization.data(withJSONObject: ["id": id, "type": "request", "uri": uri, "payload": payload]) else { return }
            c.send(.string(String(decoding: data, as: UTF8.self))) { _ in }
        }
        func type(_ text: String) { request("ssap://com.webos.service.ime/insertText", ["text": text, "replace": 0]) }
        func enter() { request("ssap://com.webos.service.ime/sendEnterKey", [:]) }
    }

    // MARK: Trust

    /// The TV's secure port uses a certificate LG made for the TV itself, which no public authority vouches for.
    /// It is accepted for addresses on the home network only.
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        if space.authenticationMethod == NSURLAuthenticationMethodServerTrust, let trust = space.serverTrust, Self.isHomeAddress(space.host) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    private static func isHomeAddress(_ host: String) -> Bool {
        let p = host.split(separator: ".").compactMap { Int($0) }
        guard p.count == 4 else { return host.hasSuffix(".local") }
        return p[0] == 10 || (p[0] == 192 && p[1] == 168) || (p[0] == 172 && (16...31).contains(p[1])) || (p[0] == 169 && p[1] == 254)
    }
}
