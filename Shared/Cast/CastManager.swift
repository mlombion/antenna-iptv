import Foundation
import Network
import Observation

/// "Antenna Connect": finds Antenna TV apps on the home network (Bonjour `_antenna._tcp`) and sends them
/// channels to play. The TV plays the stream itself, straight from the provider; this device becomes the remote.
@MainActor @Observable
final class CastManager {
    struct Device: Identifiable, Hashable {
        let name: String
        let endpoint: NWEndpoint
        var id: String { name }

        /// "Antenna · Living room" → "Living room".
        var displayName: String {
            name.hasPrefix("Antenna · ") ? String(name.dropFirst("Antenna · ".count)) : name
        }
    }

    struct Status: Decodable, Equatable {
        struct Playing: Decodable, Equatable {
            let streamId: Int
            let num: Int
            let name: String
            let title: String?
        }
        /// The TV's rewind window, in milliseconds since 1970 (as the TV's clock sees it).
        struct Timeline: Decodable, Equatable {
            let startMs: Double
            let endMs: Double
            let playheadMs: Double
            let behindMs: Double
            let live: Bool
            var lengthMs: Double { max(1, endMs - startMs) }
        }
        /// A movie or episode from Movies & Series playing on the TV.
        struct Vod: Decodable, Equatable {
            struct Track: Decodable, Equatable, Identifiable {
                let key: String
                let label: String
                let on: Bool
                var id: String { key }
            }
            let id: String
            let type: String
            let title: String
            let subtitle: String?
            let poster: String?
            let state: String
            let step: String?
            let error: String?
            let positionMs: Double
            let durationMs: Double
            let hasNext: Bool
            let subtitles: [Track]
            let audio: [Track]
        }
        let name: String
        let signedIn: Bool
        let server: String?
        let username: String?
        let state: String
        let playing: Playing?
        let timeline: Timeline?
        let vod: Vod?
        /// Whether the TV is signed in to Stremio (older TV apps don't say).
        let stremio: Bool?
    }

    struct CastError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private(set) var devices: [Device] = []
    private(set) var isBrowsing = false
    /// The TV this device is controlling, once a channel has been sent to it.
    private(set) var active: Device?
    private(set) var status: Status?
    private(set) var isSending = false

    /// The TV this device last controlled, so it can pick up where it left off after the app was away.
    @ObservationIgnored private(set) var lastTV: String? = UserDefaults.standard.string(forKey: "lastTV")
    @ObservationIgnored private var wantsRejoin = false
    @ObservationIgnored private var failedPolls = 0
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var baseURL: URL?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30
        return URLSession(configuration: c)
    }()

    // MARK: Discovery

    func startBrowsing() {
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjour(type: "_antenna._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            var found = results.compactMap { r -> Device? in
                if case .service(let name, _, _, _) = r.endpoint { return Device(name: name, endpoint: r.endpoint) }
                return nil
            }.sorted { $0.name < $1.name }
            #if DEBUG
            // Test runs only see the test TV (-AntennaDevTVFilter Emulator), never the real ones at home.
            if let only = UserDefaults.standard.string(forKey: "AntennaDevTVFilter") { found = found.filter { $0.name.contains(only) } }
            #endif
            Task { @MainActor in
                guard let self else { return }
                self.devices = found
                if self.wantsRejoin, let tv = found.first(where: { $0.name == self.lastTV }) {
                    self.wantsRejoin = false
                    await self.rejoin(tv)
                }
            }
        }
        b.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                if case .failed = state { self?.isBrowsing = false }
            }
        }
        b.start(queue: .main)
        browser = b
        isBrowsing = true
    }

    func stopBrowsing() {
        browser?.cancel()
        browser = nil
        isBrowsing = false
    }

    // MARK: Commands

    /// Sends a channel to `device`. The account goes along so a TV that isn't signed in (or uses another
    /// subscription) can sign in with the same one.
    func play(streamId: Int, on device: Device, account: [String: String]?) async throws {
        isSending = true
        defer { isSending = false }
        let base = try await resolve(device)
        var body: [String: Any] = ["streamId": streamId]
        if let account { body["account"] = account }
        let (data, response) = try await post(base.appending(path: "play"), body)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw CastError(message: message ?? "The TV didn't accept the channel (\(code)).")
        }
        attach(device)
    }

    /// Sends a playlist channel (an address the TV plays itself, from a free M3U playlist for example).
    func play(url: URL, name: String, logo: URL?, userAgent: String?, referrer: String?, on device: Device) async throws {
        isSending = true
        defer { isSending = false }
        let base = try await resolve(device)
        var direct: [String: Any] = ["url": url.absoluteString, "name": name]
        if let logo { direct["logo"] = logo.absoluteString }
        if let userAgent { direct["userAgent"] = userAgent }
        if let referrer { direct["referrer"] = referrer }
        let (data, response) = try await post(base.appending(path: "play"), ["direct": direct])
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            // Older TV apps only know subscription channels.
            throw CastError(message: code == 400 && message == "Missing channel" ? "Update Antenna on the TV to play playlist channels." : message ?? "The TV didn't accept the channel (\(code)).")
        }
        attach(device)
    }

    /// Sends a movie or episode (and the source to play) to `device`.
    func playStremio(_ body: [String: Any], on device: Device) async throws {
        isSending = true
        defer { isSending = false }
        let base = try await resolve(device)
        let (data, response) = try await post(base.appending(path: "play"), ["stremio": body])
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw CastError(message: message ?? (code == 404 ? "Update Antenna on the TV to play movies and series." : "The TV didn't accept it (\(code))."))
        }
        attach(device)
    }

    /// For when the app comes back (or starts again): looks for the TVs afresh, and picks up the TV it was
    /// controlling, or the last one, if that one is playing something. Nothing is sent to the TV.
    func resume() {
        // A browser left over from before the app was suspended may have stopped seeing anything.
        stopBrowsing()
        startBrowsing()
        if let tv = active {
            // The TV may have a new address after a while (or a restart).
            baseURL = nil
            Task {
                if (try? await resolve(tv)) != nil { startPolling() }
            }
        } else if lastTV != nil {
            AppLog.write("cast: looking for \(lastTV ?? "") again")
            wantsRejoin = true
            if let tv = devices.first(where: { $0.name == lastTV }) {
                wantsRejoin = false
                Task { await rejoin(tv) }
            }
        }
    }

    /// Follows `device` without sending it anything, when it's playing something: the casting bar and remote
    /// then show what's on it. Returns whether it's now the active TV.
    @discardableResult
    func rejoin(_ device: Device) async -> Bool {
        if active == device { return true }
        guard active == nil else { return false }
        guard let base = try? await resolve(device) else {
            AppLog.write("cast: couldn't reach \(device.displayName)")
            return false
        }
        guard let (data, _) = try? await session.data(from: base.appending(path: "status")),
              let s = try? JSONDecoder().decode(Status.self, from: data) else { return false }
        AppLog.write("cast: \(device.displayName) is \(s.state)\(s.playing.map { " · \($0.name)" } ?? "")")
        guard active == nil, s.vod != nil || (s.playing != nil && s.state != "idle") else {
            if active == nil { baseURL = nil }
            return false
        }
        status = s
        attach(device)
        return true
    }

    private func attach(_ device: Device) {
        active = device
        lastTV = device.name
        UserDefaults.standard.set(device.name, forKey: "lastTV")
        startPolling()
    }

    /// The TV's address on the home network, for the phone remote's own connection.
    func host(of device: Device) async throws -> String {
        let base = try await resolve(device, remember: false)
        guard let host = base.host else { throw CastError(message: "Couldn't find the TV's address.") }
        return host
    }

    func command(_ action: String, _ extra: [String: Any] = [:]) {
        guard let baseURL else { return }
        var body = extra
        body["action"] = action
        Task {
            _ = try? await post(baseURL.appending(path: "command"), body)
            // Show the effect straight away instead of waiting for the next poll.
            try? await Task.sleep(for: .milliseconds(400))
            await refreshStatus()
        }
    }

    /// Stops playback on the TV and lets go of it.
    func disconnect(stopTV: Bool) {
        if stopTV { command("stop") }
        pollTask?.cancel()
        active = nil
        status = nil
    }

    // MARK: Plumbing

    private func post(_ url: URL, _ body: [String: Any]) async throws -> (Data, URLResponse) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        do {
            return try await session.data(for: req)
        } catch {
            throw CastError(message: "Couldn't reach the TV. Make sure it's on and on the same Wi-Fi.")
        }
    }

    private func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshStatus()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func refreshStatus() async {
        if baseURL == nil, let tv = active { _ = try? await resolve(tv) }
        guard let baseURL else { return }
        guard let (data, _) = try? await session.data(from: baseURL.appending(path: "status")),
              let s = try? JSONDecoder().decode(Status.self, from: data) else {
            // Unreachable for a while: the TV may have a new address, so look it up again.
            failedPolls += 1
            if failedPolls >= 3, active != nil {
                failedPolls = 0
                self.baseURL = nil
            }
            return
        }
        failedPolls = 0
        if s != status { status = s }
    }

    /// Turns the Bonjour service into an IPv4 address and port the HTTP requests can use.
    /// `remember` makes it the address for commands and status; the phone remote only looks it up.
    private func resolve(_ device: Device, remember: Bool = true) async throws -> URL {
        if active == device, let baseURL { return baseURL }
        let params = NWParameters.tcp
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let connection = NWConnection(to: device.endpoint, using: params)
        let url: URL = try await withCheckedThrowingContinuation { cont in
            var finished = false
            connection.stateUpdateHandler = { state in
                guard !finished else { return }
                switch state {
                case .ready:
                    finished = true
                    if case .hostPort(let host, let port)? = connection.currentPath?.remoteEndpoint {
                        let h = "\(host)".split(separator: "%").first.map(String.init) ?? "\(host)"
                        cont.resume(returning: URL(string: "http://\(h):\(port.rawValue)/")!)
                    } else {
                        cont.resume(throwing: CastError(message: "Couldn't find the TV's address."))
                    }
                    connection.cancel()
                case .failed, .waiting:
                    finished = true
                    connection.cancel()
                    cont.resume(throwing: CastError(message: "Couldn't reach the TV. Make sure Antenna is installed on it and it's on the same Wi-Fi."))
                default:
                    break
                }
            }
            connection.start(queue: .main)
        }
        if remember { baseURL = url }
        return url
    }
}
