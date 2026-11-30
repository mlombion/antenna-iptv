import Foundation
import Network
import Observation

/// A torrent server at home: Stremio's own streaming server, e.g. on a NAS behind a VPN. When it answers, torrents
/// download there and this device only plays the stream; away from home (or with the NAS off) the built-in engine
/// takes over. Whether it answers is checked ahead of time (at launch, when the network changes, every two minutes)
/// so pressing Play never waits on it.
@MainActor @Observable
final class TorrentServer {
    static let shared = TorrentServer()

    /// e.g. "http://192.168.2.99:11470". Empty: not used.
    var address: String {
        didSet {
            let clean = Self.clean(address)
            if clean != address { address = clean }   // (no second didSet from inside didSet)
            UserDefaults.standard.set(clean, forKey: "torrentServer")
            reachable = false
            Task { await refresh() }
        }
    }
    private(set) var reachable = false
    @ObservationIgnored private var checkedAt = Date.distantPast
    @ObservationIgnored private var monitor: NWPathMonitor?
    @ObservationIgnored private var timer: Task<Void, Never>?

    private init() {
        address = Self.clean(UserDefaults.standard.string(forKey: "torrentServer") ?? "")
    }

    static func clean(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while t.hasSuffix("/") { t.removeLast() }
        if t.isEmpty { return "" }
        if !t.lowercased().hasPrefix("http://") && !t.lowercased().hasPrefix("https://") { t = "http://" + t }
        let hostPart = t.split(separator: "/", maxSplits: 3).dropFirst(1).first.map(String.init) ?? ""
        if !hostPart.contains(":") { t += ":11470" }
        return t
    }

    /// A TV running Antenna that already knows the server (it reports it in its status) shares it with this device,
    /// so it only has to be set up once.
    func learn(_ fromTV: String?) {
        guard address.isEmpty, let s = fromTV, !s.isEmpty else { return }
        address = s
    }

    /// Starts the background checks (call once at launch).
    func start() {
        guard monitor == nil else { return }
        let m = NWPathMonitor()
        m.pathUpdateHandler = { [weak self] _ in Task { @MainActor in await self?.refresh() } }
        m.start(queue: .main)
        monitor = m
        timer = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(120))
            }
        }
    }

    /// Asks the server for its settings page, with a short timeout: away from home it doesn't answer.
    func refresh() async {
        guard !address.isEmpty, let url = URL(string: address + "/settings") else { reachable = false; return }
        var req = URLRequest(url: url, timeoutInterval: 1.5)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let ok = ((try? await Self.session.data(for: req))?.1 as? HTTPURLResponse)?.statusCode == 200
        checkedAt = Date()
        if ok != reachable { reachable = ok }
    }

    /// Whether to use it right now, decided from the last check (no waiting at Play).
    var usable: Bool { !address.isEmpty && reachable && Date().timeIntervalSince(checkedAt) < 300 }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 20
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    private static let extraTrackers = [
        "udp://tracker.opentrackr.org:1337/announce", "udp://open.stealth.si:80/announce",
        "udp://tracker.torrent.eu.org:451/announce", "udp://exodus.desync.com:6969/announce",
        "udp://explodie.org:6969", "udp://open.demonii.com:1337/announce",
        "udp://tracker.openbittorrent.com:6969/announce",
    ]
    private static let videoExtensions: Set<String> = ["mkv", "mp4", "m4v", "avi", "mov", "webm", "ts", "m2ts", "wmv", "mpg", "mpeg", "flv"]

    struct Failure: LocalizedError { let message: String; var errorDescription: String? { message } }

    /// Opens the torrent on the server and returns its stream. Public trackers always go along (behind a VPN, DHT alone
    /// finds nobody). A torrent the server already holds keeps the peer sources it started with, so one that doesn't
    /// answer in 15 seconds is removed and tried once more. Throws when that fails too: the caller plays it here instead.
    func open(infoHash: String, fileIdx: Int?, sources: [String], season: Int?, episode: Int?,
              step: @escaping @MainActor (String) -> Void) async throws -> TorrentStreamer.Opened {
        // A check older than a minute is redone first (1.5 s at most), so a stale "reachable" never costs a long wait
        if Date().timeIntervalSince(checkedAt) > 60 { await refresh() }
        guard usable else { throw Failure(message: "The NAS isn't reachable.") }
        let base = address, hash = infoHash.lowercased()
        var seen = Set<String>()
        let peers = (sources + Self.extraTrackers.map { "tracker:" + $0 } + ["dht:" + hash]).filter { seen.insert($0).inserted }
        let body: [String: Any] = ["torrent": ["infoHash": hash], "peerSearch": ["sources": peers, "min": 40, "max": 150]]
        step("Starting the torrent on your NAS")
        var files: [[String: Any]] = []
        for attempt in 0..<2 {
            guard let url = URL(string: "\(base)/\(hash)/create") else { break }
            var req = URLRequest(url: url, timeoutInterval: 15)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            if let (data, _) = try? await Self.session.data(for: req),
               let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
               let f = o["files"] as? [[String: Any]], !f.isEmpty {
                files = f
                break
            }
            if attempt == 0, let r = URL(string: "\(base)/\(hash)/remove") {
                step("Trying the NAS again")
                _ = try? await Self.session.data(for: URLRequest(url: r, timeoutInterval: 6))
            }
        }
        guard !files.isEmpty else { throw Failure(message: "The NAS couldn't start this torrent.") }
        let list = files.map { (($0["name"] as? String) ?? ($0["path"] as? String) ?? "", ($0["length"] as? NSNumber)?.int64Value ?? 0) }
        guard let index = Self.pick(list, fileIdx: fileIdx, season: season, episode: episode),
              let stream = URL(string: "\(base)/\(hash)/\(index)") else {
            throw Failure(message: "This torrent doesn't contain a video. Try another source.")
        }
        return TorrentStreamer.Opened(url: stream, fileName: list[index].0, size: list[index].1)
    }

    /// How far the server has downloaded each of these torrents (0…1, keyed by `SourceMarks.key`), for the ones it
    /// still holds. Empty when the server isn't reachable. Asking never starts a download.
    func progress(of streams: [StremioStream], season: Int?, episode: Int?) async -> [String: Double] {
        guard usable, let url = URL(string: address + "/stats.json") else { return [:] }
        let base = address
        guard let (data, _) = try? await Self.session.data(for: URLRequest(url: url, timeoutInterval: 4)),
              let all = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [:] }
        var held: [String: [[String: Any]]] = [:]
        for (h, v) in all { if let f = (v as? [String: Any])?["files"] as? [[String: Any]] { held[h.lowercased()] = f } }
        var out: [String: Double] = [:]
        await withTaskGroup(of: (String, Double?).self) { group in
            for st in streams {
                guard let hash = st.infoHash?.lowercased(), let files = held[hash] else { continue }
                let list = files.map { (($0["name"] as? String) ?? ($0["path"] as? String) ?? "", ($0["length"] as? NSNumber)?.int64Value ?? 0) }
                guard let idx = Self.pick(list, fileIdx: st.fileIdx, season: season, episode: episode),
                      let u = URL(string: "\(base)/\(hash)/\(idx)/stats.json") else { continue }
                let key = SourceMarks.key(st)
                group.addTask {
                    guard let (d, _) = try? await Self.session.data(for: URLRequest(url: u, timeoutInterval: 4)),
                          let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return (key, nil) }
                    return (key, (o["streamProgress"] as? NSNumber)?.doubleValue)
                }
            }
            for await (k, v) in group { if let v { out[k] = min(1, max(0, v)) } }
        }
        return out
    }

    /// The add-on's file, else the episode by its SxxEyy / NxNN name, else the biggest video.
    private static func pick(_ files: [(String, Int64)], fileIdx: Int?, season: Int?, episode: Int?) -> Int? {
        if let fileIdx, files.indices.contains(fileIdx) { return fileIdx }
        let videos = files.indices.filter { videoExtensions.contains(($0 < files.count ? files[$0].0 : "").split(separator: ".").last.map { $0.lowercased() } ?? "") }
        guard !videos.isEmpty else { return nil }
        if let season, let episode {
            let patterns = ["(?i)s0*\(season)[ ._-]*e0*\(episode)(?!\\d)", "(?i)(?<!\\d)0*\(season)x0*\(episode)(?!\\d)"]
            let matches = videos.filter { i in patterns.contains { files[i].0.range(of: $0, options: .regularExpression) != nil } }
            if let best = matches.max(by: { files[$0].1 < files[$1].1 }) { return best }
        }
        return videos.max(by: { files[$0].1 < files[$1].1 })
    }
}

#if canImport(SwiftUI)
import SwiftUI

/// The address field for Settings: saved on Return (so typing isn't reformatted under the cursor), with a dot that
/// says whether the server answers right now.
struct TorrentServerField: View {
    @State private var text = TorrentServer.shared.address
    private var server: TorrentServer { TorrentServer.shared }

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(server.address.isEmpty ? Color.gray : server.reachable ? Color.green : Color.orange)
                .frame(width: 9, height: 9)
                .help(server.address.isEmpty ? "Not set" : server.reachable ? "Reachable: torrents stream from it" : "Not reachable: torrents play on this device")
            TextField("http://192.168.x.x:11470", text: $text)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
                .frame(minWidth: 220)
                .onSubmit { server.address = text; text = server.address }
        }
        .onDisappear { if text != server.address { server.address = text } }
    }
}
#endif
