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
        /// An LG TV (webOS): found through its AirPlay announcement, and driven through its own remote service.
        var isLG = false
        var id: String { name }

        /// "Antenna · Living room" → "Living room"; "[LG] webOS TV OLED65B6GUA" → "LG OLED65B6GUA".
        var displayName: String {
            if isLG { return "LG " + name.replacingOccurrences(of: "[LG] ", with: "").replacingOccurrences(of: "webOS TV ", with: "") }
            return name.hasPrefix("Antenna · ") ? String(name.dropFirst("Antenna · ".count)) : name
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
        /// The home torrent server the TV uses (Android TV 0.12 and later).
        let torrentServer: String?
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
    @ObservationIgnored private var lgBrowser: NWBrowser?
    @ObservationIgnored private var antennaFound: [Device] = []
    @ObservationIgnored private var lgFound: [Device] = []
    @ObservationIgnored private var baseURL: URL?
    /// A movie playing on an LG TV: what the phone knows about it (title, poster, whether a next episode exists).
    /// The TV's reports (through PhoneLink) fill in the rest, as `status.vod`, so the movie remote works unchanged.
    @ObservationIgnored private var lgMovie: [String: Any]?
    /// Movie buttons the app handles itself for an LG TV ("next" finds the next episode's source; "stop" ends the session).
    @ObservationIgnored var onLGMovieCommand: ((String) -> Void)?
    /// Added to everything sent to an LG TV, given the TV's address: how to reach this device, the Stremio sign-in.
    @ObservationIgnored var lgLaunchExtras: ((String) -> [String: Any])?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30
        return URLSession(configuration: c)
    }()

    // MARK: Discovery

    func startBrowsing() {
        guard browser == nil else { return }
        browser = browse("_antenna._tcp") { name, endpoint in Device(name: name, endpoint: endpoint) } found: { [weak self] in
            self?.antennaFound = $0
            self?.publishDevices()
        }
        // LG TVs have no Antenna listener; they announce AirPlay, as "[LG] webOS TV <model>"
        lgBrowser = browse("_airplay._tcp") { name, endpoint in
            name.hasPrefix("[LG]") ? Device(name: name, endpoint: endpoint, isLG: true) : nil
        } found: { [weak self] in
            self?.lgFound = $0
            self?.publishDevices()
        }
        isBrowsing = true
    }

    private func browse(_ type: String, device: @escaping (String, NWEndpoint) -> Device?,
                        found: @escaping @MainActor ([Device]) -> Void) -> NWBrowser {
        let b = NWBrowser(for: .bonjour(type: type, domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { results, _ in
            var list = results.compactMap { r -> Device? in
                if case .service(let name, _, _, _) = r.endpoint { return device(name, r.endpoint) }
                return nil
            }
            // The same TV can answer on several network interfaces
            var seen = Set<String>()
            list = list.filter { seen.insert($0.name).inserted }
            Task { @MainActor in found(list) }
        }
        b.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                if case .failed = state { self?.isBrowsing = false }
            }
        }
        b.start(queue: .main)
        return b
    }

    private func publishDevices() {
        var found = (antennaFound + lgFound).sorted { $0.name < $1.name }
        #if DEBUG
        // Test runs only see the test TV (-AntennaDevTVFilter Emulator), never the real ones at home.
        if let only = UserDefaults.standard.string(forKey: "AntennaDevTVFilter") { found = found.filter { $0.name.contains(only) } }
        #endif
        devices = found
        learnTorrentServer(from: found)
        if wantsRejoin, let tv = found.first(where: { $0.name == lastTV }) {
            wantsRejoin = false
            Task { await rejoin(tv) }
        }
    }

    /// Asks each Antenna TV once (per launch or return to the app) what it's doing: one that is playing gets this
    /// device as its remote straight away, and the torrent server it uses is learned when this device has none.
    @ObservationIgnored private var askedForServer = Set<String>()
    private func learnTorrentServer(from found: [Device]) {
        for tv in found where !tv.isLG && !askedForServer.contains(tv.name) {
            askedForServer.insert(tv.name)
            Task {
                guard let base = try? await resolve(tv, remember: false),
                      let (data, _) = try? await session.data(from: base.appending(path: "status")),
                      let s = try? JSONDecoder().decode(Status.self, from: data) else { return }
                TorrentServer.shared.learn(s.torrentServer)
                let busy = s.vod != nil || s.playing != nil || s.state == "playing" || s.state == "paused"
                if busy && active == nil { _ = await rejoin(tv) }
            }
        }
    }

    /// The TVs that run the Antenna TV app (not the LG ones): the ones the pointer remote can drive.
    var antennaTVs: [Device] { devices.filter { !$0.isLG } }

    func stopBrowsing() {
        browser?.cancel()
        browser = nil
        lgBrowser?.cancel()
        lgBrowser = nil
        isBrowsing = false
    }

    // MARK: Commands

    /// Sends a channel to `device`. The account goes along so a TV that isn't signed in (or uses another
    /// subscription) can sign in with the same one.
    func play(streamId: Int, on device: Device, account: [String: String]?) async throws {
        isSending = true
        defer { isSending = false }
        if device.isLG { try await lgPlay(["play": ["id": streamId]], on: device); return }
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
        if device.isLG {
            var direct: [String: Any] = ["url": url.absoluteString, "name": name]
            if let logo { direct["logo"] = logo.absoluteString }
            try await lgPlay(["play": direct], on: device)
            return
        }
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
        if device.isLG { throw CastError(message: "Movies and series can't be sent to an LG TV yet. Play them on this device.") }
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
        askedForServer = []   // ask the TVs again what they're playing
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
        if device.isLG { return false }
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
        if device.isLG {
            // An LG TV has nothing to read back: no status to poll
            pollTask?.cancel()
            baseURL = nil
            status = nil
            return
        }
        startPolling()
    }

    /// Opens Antenna on an LG TV with a channel to play. The first time, the TV asks to accept this device.
    private func lgPlay(_ params: [String: Any], on device: Device) async throws {
        let host = try await host(of: device)
        var params = params
        for (k, v) in lgLaunchExtras?(host) ?? [:] where params[k] == nil { params[k] = v }
        do {
            try await LGLink.shared.launch(host: host, tv: device.name, params: params)
        } catch let e as LGLink.Failure {
            throw CastError(message: e.message)
        } catch {
            throw CastError(message: "Couldn't reach the TV. Make sure it's on and on the same Wi-Fi.")
        }
        attach(device)
    }

    /// A movie or episode for an LG TV: opens Antenna there with it. `info` is what the phone's remote shows until the
    /// TV's first report: id, type, title, subtitle, poster, hasNext.
    func lgPlayMovie(_ params: [String: Any], info: [String: Any], on device: Device) async throws {
        isSending = true
        defer { isSending = false }
        try await lgPlay(["vod": params], on: device)
        lgMovieStarting(info, on: device, step: "Starting on the TV")
    }

    /// Shows the movie on this device's remote while it gets ready (a torrent starts on the phone first).
    func lgMovieStarting(_ info: [String: Any], on device: Device, step: String) {
        if active != device { attach(device) }
        lgMovie = info
        lgMovieReport(["state": "loading", "step": step, "pos": 0, "dur": 0])
    }

    /// What the TV last said about the movie, turned into the same status an Antenna TV app sends.
    func lgMovieReport(_ r: [String: Any]) {
        guard let info = lgMovie, let tv = active, tv.isLG else { return }
        func tracks(_ any: Any?) -> [[String: Any]] {
            ((any as? [[String: Any]]) ?? []).map { ["key": "\($0["key"] ?? "")", "label": "\($0["label"] ?? "")", "on": ($0["on"] as? Bool) ?? false] }
        }
        let state = (r["state"] as? String) ?? "loading"
        var vod: [String: Any] = [
            "id": info["id"] ?? "", "type": info["type"] ?? "movie", "title": info["title"] ?? "Movie",
            "state": state == "stopped" ? "ended" : state,
            "positionMs": (r["pos"] as? NSNumber)?.doubleValue ?? 0, "durationMs": (r["dur"] as? NSNumber)?.doubleValue ?? 0,
            "hasNext": (info["hasNext"] as? Bool) ?? false,
            "subtitles": tracks(r["subs"]), "audio": tracks(r["audio"]),
        ]
        if let s = info["subtitle"] as? String { vod["subtitle"] = s }
        if let p = info["poster"] as? String { vod["poster"] = p }
        if let s = r["step"] as? String, !s.isEmpty { vod["step"] = s }
        if let e = r["error"] as? String, !e.isEmpty { vod["error"] = e }
        let json: [String: Any] = ["name": tv.displayName, "signedIn": true, "state": "vod", "vod": vod]
        guard let data = try? JSONSerialization.data(withJSONObject: json),
              let s = try? JSONDecoder().decode(Status.self, from: data) else { return }
        if s != status { status = s }
    }

    /// The movie on the LG TV is over (or a channel replaced it).
    func lgMovieEnded() {
        lgMovie = nil
        if active?.isLG == true { status = nil }
    }

    var isLGMovie: Bool { lgMovie != nil && active?.isLG == true }

    // MARK: An LG TV that is already playing (it reports to this device by itself)

    @ObservationIgnored private var lgPresenceAt = Date.distantPast
    @ObservationIgnored private var lgPending: [[String: Any]] = []
    @ObservationIgnored private var lgPresenceWatch: Task<Void, Never>?
    /// The LG TV reports what it plays (a channel or a movie) while it plays; this device then becomes its remote,
    /// without having sent anything. Returns the remote's presses waiting for the TV.
    func lgPresence(_ body: [String: Any]) -> [[String: Any]] {
        guard let tv = devices.first(where: \.isLG) ?? active.flatMap({ $0.isLG ? $0 : nil }) else { return [] }
        let state = (body["state"] as? String) ?? "idle"
        let cmds = lgPending
        lgPending = []
        // A movie this device sent has its own report line: that one wins
        if lgMovie != nil { return cmds }
        if state == "idle" {
            if active == tv { active = nil; status = nil }
            return cmds
        }
        // Another TV being controlled from here keeps the remote
        if let a = active, a != tv { return cmds }
        lgPresenceAt = Date()
        if active != tv {
            active = tv
            lastTV = tv.name
            pollTask?.cancel()
            watchLGPresence()
        }
        var json: [String: Any] = ["name": tv.displayName, "signedIn": true]
        if state == "vod", let v = body["vod"] as? [String: Any] {
            func tracks(_ any: Any?) -> [[String: Any]] {
                ((any as? [[String: Any]]) ?? []).map { ["key": "\($0["key"] ?? "")", "label": "\($0["label"] ?? "")", "on": ($0["on"] as? Bool) ?? false] }
            }
            var vod: [String: Any] = ["id": v["id"] ?? "", "type": v["type"] ?? "movie", "title": v["title"] ?? "Movie",
                                      "state": v["state"] ?? "playing", "positionMs": (v["pos"] as? NSNumber)?.doubleValue ?? 0,
                                      "durationMs": (v["dur"] as? NSNumber)?.doubleValue ?? 0, "hasNext": (v["hasNext"] as? Bool) ?? false,
                                      "subtitles": tracks(v["subs"]), "audio": tracks(v["audio"])]
            for k in ["subtitle", "poster", "step", "error"] { if let x = v[k] as? String, !x.isEmpty { vod[k] = x } }
            json["state"] = "vod"
            json["vod"] = vod
        } else if state == "live", let p = body["playing"] as? [String: Any] {
            json["state"] = (body["paused"] as? Bool) == true ? "paused" : "playing"
            json["playing"] = ["streamId": (p["streamId"] as? NSNumber)?.intValue ?? 0, "num": (p["num"] as? NSNumber)?.intValue ?? 0,
                               "name": p["name"] as? String ?? "", "title": p["title"] as Any]
        } else {
            json["state"] = "idle"
        }
        if let data = try? JSONSerialization.data(withJSONObject: json), let s = try? JSONDecoder().decode(Status.self, from: data), s != status {
            status = s
        }
        return cmds
    }

    /// The reports stop (the TV went off or left Antenna without saying): let the TV go after 12 seconds.
    private func watchLGPresence() {
        lgPresenceWatch?.cancel()
        lgPresenceWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                guard let self else { return }
                guard let tv = self.active, tv.isLG, self.lgMovie == nil else { return }
                if Date().timeIntervalSince(self.lgPresenceAt) > 12 { self.active = nil; self.status = nil; return }
            }
        }
    }

    /// Whether the LG in front is one this device follows through its own reports (not a movie sent from here).
    private var followsLG: Bool { active?.isLG == true && lgMovie == nil && Date().timeIntervalSince(lgPresenceAt) < 15 }

    /// Stop and volume for an LG TV; movie buttons go to the TV with its next report.
    private func lgCommand(_ action: String, _ extra: [String: Any], on device: Device) {
        // Something the TV started itself: the press goes to the TV with its next report
        if followsLG, ["pause", "back10", "back30", "fwd10", "fwd30", "seekTo", "subtitle", "audio", "mute", "stop", "next", "live"].contains(action) {
            var c = extra
            c["action"] = action
            lgPending.append(c)
            return
        }
        if lgMovie != nil {
            switch action {
            case "next", "stop":
                if action == "stop" { PhoneLink.shared.send(["action": "stop"]) }
                onLGMovieCommand?(action)
                return
            case "pause", "back10", "back30", "fwd10", "fwd30", "seekTo", "subtitle", "audio", "mute":
                var c = extra
                c["action"] = action
                PhoneLink.shared.send(c)
                return
            default: break
            }
        }
        Task {
            guard let host = try? await host(of: device) else { return }
            switch action {
            case "stop": try? await LGLink.shared.close(host: host, tv: device.name)
            case "volumeUp": try? await LGLink.shared.volume(host: host, tv: device.name, up: true)
            case "volumeDown": try? await LGLink.shared.volume(host: host, tv: device.name, up: false)
            default: break
            }
        }
    }

    /// The TV's address on the home network, for the phone remote's own connection.
    func host(of device: Device) async throws -> String {
        let base = try await resolve(device, remember: false)
        guard let host = base.host else { throw CastError(message: "Couldn't find the TV's address.") }
        return host
    }

    func command(_ action: String, _ extra: [String: Any] = [:]) {
        if let tv = active, tv.isLG { lgCommand(action, extra, on: tv); return }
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
        lgMovie = nil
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
        if active?.isLG == true { return }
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
        TorrentServer.shared.learn(s.torrentServer)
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
