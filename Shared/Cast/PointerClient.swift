import Foundation
import Network
import Observation

/// The phone remote's line to a TV's pointer service (port 8782): cursor moves, clicks, scrolling, the remote's
/// buttons and typing, for the whole TV. Moves are gathered and sent up to 120 times a second.
@MainActor @Observable
final class PointerClient {
    enum State: Equatable {
        case idle, connecting, connected
        case failed(String)
    }

    static let port: UInt16 = 8782

    private(set) var state: State = .idle
    private(set) var device: CastManager.Device?
    /** True when the app on the TV can't be pointed at (YouTube): movement then steps the highlight. */
    private(set) var arrowMode = false

    @ObservationIgnored private var connection: NWConnection?
    @ObservationIgnored private var pendingMove = CGPoint.zero
    @ObservationIgnored private var pendingScroll = CGPoint.zero
    @ObservationIgnored private var flushTask: Task<Void, Never>?
    @ObservationIgnored private weak var cast: CastManager?
    /// Tries left to get a dropped line back before giving up.
    @ObservationIgnored private var retries = 0
    /// Whether this TV's line worked at some point, so a failure means it dropped (not that the remote is off).
    @ObservationIgnored private var wasConnected = false
    /// An LG TV has no Antenna pointer service: its own remote input (LGLink.Remote) does the same job.
    @ObservationIgnored private var lg: LGLink.Remote?

    func connect(to device: CastManager.Device, using cast: CastManager) {
        if self.device == device, state == .connected || state == .connecting { return }
        disconnect()
        self.device = device
        self.cast = cast
        retries = 4
        wasConnected = false
        open(device, using: cast)
    }

    private func open(_ device: CastManager.Device, using cast: CastManager) {
        state = .connecting
        Task {
            do {
                let host = try await cast.host(of: device)
                guard self.device == device else { return }
                if device.isLG { try await openLG(host: host, tv: device.name); return }
                open(host: host)
            } catch {
                guard self.device == device else { return }
                if wasConnected { dropped() } else { state = .failed((error as? LocalizedError)?.errorDescription ?? "Couldn't reach the TV.") }
            }
        }
    }

    private func open(host: String) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        let c = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: Self.port)!, using: NWParameters(tls: nil, tcp: tcp))
        connection = c
        c.stateUpdateHandler = { [weak self] st in
            Task { @MainActor in
                guard let self, self.connection === c else { return }
                switch st {
                case .ready:
                    self.state = .connected
                    self.retries = 4
                    self.wasConnected = true
                    self.send("show")
                    self.receive(on: c, buffer: Data())
                case .failed where self.wasConnected, .waiting where self.wasConnected:
                    self.dropped()
                case .failed, .waiting:
                    self.state = .failed("The phone remote is off on this TV. On the TV, open Antenna → Settings → Phone remote, or Settings → Accessibility → Antenna phone remote, and turn it on.")
                    c.cancel()
                case .cancelled:
                    if self.state == .connected { self.state = .idle }
                default: break
                }
            }
        }
        c.start(queue: .main)
        flushTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(8))
                self?.flush()
            }
        }
    }

    private func openLG(host: String, tv: String) async throws {
        let r = LGLink.Remote()
        do {
            try await r.open(host: host, tv: tv)
        } catch let e as LGLink.Failure {
            state = .failed(e.message)
            return
        }
        guard device?.name == tv else { r.close(); return }
        lg = r
        state = .connected
        retries = 4
        wasConnected = true
        flushTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16))
                self?.flush()
            }
        }
    }

    /** Reads the TV's lines: "mode arrows" / "mode pointer". */
    private func receive(on c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, done, error in
            Task { @MainActor in
                guard let self, self.connection === c else { return }
                var buf = buffer
                if let data { buf.append(data) }
                while let nl = buf.firstIndex(of: 10) {
                    let line = String(decoding: buf[buf.startIndex..<nl], as: UTF8.self)
                    buf.removeSubrange(buf.startIndex...nl)
                    if line.hasPrefix("mode ") { self.arrowMode = line == "mode arrows" }
                }
                if !done && error == nil { self.receive(on: c, buffer: buf) } else if self.state == .connected { self.dropped() }
            }
        }
    }

    /// The line went quiet (the phone slept, the Wi-Fi blinked, the TV restarted its service): get it back
    /// by itself, looking the TV's address up again.
    private func dropped() {
        flushTask?.cancel()
        connection?.cancel()
        connection = nil
        guard let device, let cast, retries > 0 else {
            state = .failed("Lost the connection to the TV. Make sure it's on and on the same Wi-Fi.")
            return
        }
        // 1, 2, 4 then 8 seconds apart.
        let wait = 1 << (4 - retries)
        retries -= 1
        state = .connecting
        Task {
            try? await Task.sleep(for: .seconds(wait))
            guard self.device == device, self.connection == nil else { return }
            open(device, using: cast)
        }
    }

    /// Gets the line back after the app was away, when it was (or was trying to be) connected.
    func resume() {
        guard let device, let cast, state != .idle else { return }
        flushTask?.cancel()
        connection?.cancel()
        connection = nil
        lg?.close(); lg = nil
        retries = 4
        open(device, using: cast)
    }

    func disconnect() {
        flushTask?.cancel()
        connection?.cancel()
        connection = nil
        lg?.close(); lg = nil
        device = nil
        arrowMode = false
        state = .idle
    }

    // MARK: Commands

    /// Cursor movement in phone points (the TV scales it to its screen).
    func move(dx: CGFloat, dy: CGFloat) { pendingMove.x += dx; pendingMove.y += dy }
    /// A two-finger drag; the TV swipes the same way, so content follows the fingers.
    func scroll(dx: CGFloat, dy: CGFloat) { pendingScroll.x += dx; pendingScroll.y += dy }
    func click() { flush(); if let lg { lg.click() } else { send("c") } }
    func longPress() { flush(); if let lg { lg.button("ENTER") } else { send("lc") } }
    func center() { pendingMove = .zero; if lg == nil { send("center") } }
    /// back, home, up, down, left, right, ok, recents, notifications (and on an LG: chup, chdn, play, pause, playpause)
    func key(_ name: String) {
        guard let lg else { send("k \(name)"); return }
        let map = ["back": "BACK", "home": "HOME", "up": "UP", "down": "DOWN", "left": "LEFT", "right": "RIGHT", "ok": "ENTER",
                   "recents": "MENU", "notifications": "INFO", "chup": "CHANNELUP", "chdn": "CHANNELDOWN",
                   "play": "PLAY", "pause": "PAUSE", "playpause": "PAUSE", "exit": "EXIT"]
        if let n = map[name] { lg.button(n) }
    }
    /// up, down, mute
    func volume(_ dir: String) {
        guard let lg else { send("v \(dir)"); return }
        lg.button(dir == "up" ? "VOLUMEUP" : dir == "down" ? "VOLUMEDOWN" : "MUTE")
    }
    func type(_ text: String) { if let lg { lg.type(text) } else { send("t " + Data(text.utf8).base64EncodedString()) } }
    func enter() { if let lg { lg.enter() } else { send("enter") } }

    private func flush() {
        if let lg {
            // LG's pointer moves in screen pixels; a phone point is about two of them
            if pendingMove != .zero { lg.move(dx: pendingMove.x * 2, dy: pendingMove.y * 2); pendingMove = .zero }
            if pendingScroll != .zero { lg.scroll(dx: -pendingScroll.x / 8, dy: -pendingScroll.y / 8); pendingScroll = .zero }
            return
        }
        if pendingMove != .zero {
            send(String(format: "m %.1f %.1f", pendingMove.x, pendingMove.y))
            pendingMove = .zero
        }
        if pendingScroll != .zero {
            send(String(format: "s %.1f %.1f", pendingScroll.x, pendingScroll.y))
            pendingScroll = .zero
        }
    }

    private func send(_ line: String) {
        guard let connection, state == .connected else { return }
        connection.send(content: Data((line + "\n").utf8), completion: .idempotent)
    }
}
