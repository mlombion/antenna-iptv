import Foundation
#if os(iOS)
import UIKit
#endif

/// A movie or episode sent to an LG TV. The TV plays a direct source itself; a torrent downloads on this device,
/// which streams it to the TV over Wi-Fi (PhoneLink), so this device has to stay on and keep Antenna open.
@MainActor
final class LGMovieSession {
    let meta: StremioMeta
    var detail: StremioMetaDetail?
    let video: StremioVideo?
    let videoID: String
    let stream: StremioStream
    let tv: CastManager.Device
    var position: TimeInterval = 0
    var duration: TimeInterval = 0
    var lastSave = Date.distantPast
    var started = false
    var task: Task<Void, Never>?
    #if os(iOS)
    var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    #endif

    init(meta: StremioMeta, detail: StremioMetaDetail?, video: StremioVideo?, videoID: String, stream: StremioStream, tv: CastManager.Device) {
        self.meta = meta; self.detail = detail; self.video = video; self.videoID = videoID; self.stream = stream; self.tv = tv
    }

    var episode: StremioVideo? { detail?.videos.first { $0.id == videoID } ?? video }
    var subtitle: String? {
        guard let e = episode else { return nil }
        return e.season != nil ? [e.label, e.title].filter { !$0.isEmpty }.joined(separator: " · ") : e.title
    }
    /// The episode after this one, in watching order.
    var next: StremioVideo? {
        guard let videos = detail?.videos, !videos.isEmpty else { return nil }
        let ordered = videos.filter { ($0.season ?? 0) > 0 }.sorted { ($0.season ?? 0, $0.episode ?? 0) < ($1.season ?? 0, $1.episode ?? 0) }
        let list = ordered.isEmpty ? videos : ordered
        guard let i = list.firstIndex(where: { $0.id == videoID }), i + 1 < list.count else { return nil }
        return list[i + 1]
    }
}

extension AppModel {
    /// What every request to an LG TV carries, and the torrents a TV asks this device to stream.
    func setUpLGLink() {
        #if os(iOS)
        let name = UIDevice.current.name
        #else
        let name = Host.current().localizedName ?? "Mac"
        #endif
        cast.startBrowsing()   // so a torrent asked for by the TV finds the TV even if Play on TV wasn't opened yet
        cast.lgLaunchExtras = { [weak self] host in
            var extra: [String: Any] = [:]
            if let phone = PhoneLink.shared.phoneInfo(toward: host, name: name) { extra["phone"] = phone }
            if let key = self?.stremio.authKey { extra["stremioKey"] = key; extra["stremioEmail"] = self?.stremio.email ?? "" }
            return extra
        }
        PhoneLink.shared.stateHandler = { [weak self] body in
            DispatchQueue.main.sync {
                MainActor.assumeIsolated { self?.cast.lgPresence(body) ?? [] }
            }
        }
        PhoneLink.shared.startListening()
        PhoneLink.shared.torrentRequestHandler = { [weak self] body in
            // The server's worker thread waits for the answer while the main actor starts the session
            DispatchQueue.main.sync {
                MainActor.assumeIsolated { self?.torrentRequestedByTV(body) ?? ["ok": false, "error": "Antenna isn't ready on this phone."] }
            }
        }
    }

    /// A torrent picked on the LG TV: this device downloads it and sends it to the TV, as if it had been picked here.
    private func torrentRequestedByTV(_ body: [String: Any]) -> [String: Any] {
        guard let m = body["meta"] as? [String: Any], let meta = StremioMeta(m),
              let videoID = body["videoId"] as? String, let raw = body["stream"] as? [String: Any],
              let stream = StremioStream(raw, addonName: (body["addon"] as? String) ?? "Stremio") else {
            return ["ok": false, "error": "The phone didn't understand that source."]
        }
        guard let tv = cast.devices.first(where: \.isLG) else {
            return ["ok": false, "error": "The phone doesn't see the TV yet. Open Play on TV on the phone once, then try again."]
        }
        let startAt = ((body["startAt"] as? NSNumber)?.doubleValue ?? 0) / 1000
        castMovieToLG(meta: meta, detail: nil, video: nil, videoID: videoID, stream: stream, startAt: startAt, to: tv)
        return ["ok": true]
    }

    /// Sends a source from Movies & Series to an LG TV, at `startAt` seconds (else where it was left).
    func castMovieToLG(meta: StremioMeta, detail: StremioMetaDetail?, video: StremioVideo?, videoID: String,
                       stream: StremioStream, startAt: TimeInterval?, to tv: CastManager.Device) {
        guard stream.playable else {
            showToast(stream.ytID != nil ? "YouTube sources can't play on the TV. Pick another one." : "This source only opens on its own website. Pick another one.")
            return
        }
        castError = nil
        if playing != nil { stopPlaying() }
        endLGMovie(stopTV: false, keepTorrent: stream.isTorrent)
        let s = LGMovieSession(meta: meta, detail: detail, video: video, videoID: videoID, stream: stream, tv: tv)
        lgMovie = s
        cast.onLGMovieCommand = { [weak self] action in self?.lgMovieCommand(action) }
        let resume = startAt ?? stremio.libraryItem(meta.id).flatMap { i -> TimeInterval? in
            guard i.videoID == videoID, i.timeOffset > 5_000, i.duration == 0 || i.timeOffset < i.duration * 0.95 else { return nil }
            return i.timeOffset / 1000
        } ?? 0

        s.task = Task { [weak self, weak s] in
            guard let self, let s else { return }
            do {
                let host = try await self.cast.host(of: tv)
                _ = try PhoneLink.shared.begin { [weak self] report in
                    Task { @MainActor in self?.lgMovieReport(report, for: s) }
                }
                guard let link = PhoneLink.shared.baseURL(toward: host) else {
                    throw PhoneLink.Failure(message: "Couldn't find this device's address on your Wi-Fi.")
                }
                if s.detail == nil, let d = await self.stremio.meta(for: meta), self.lgMovie === s { s.detail = d }
                let info: [String: Any] = ["id": videoID, "type": meta.type, "title": (s.detail?.meta ?? meta).name,
                                           "subtitle": s.subtitle as Any, "poster": meta.poster?.absoluteString as Any, "hasNext": s.next != nil]
                // Where the TV reads the video from
                let url: URL
                if let hash = stream.infoHash, TorrentServer.shared.usable,
                   let fromServer = try? await TorrentServer.shared.open(infoHash: hash, fileIdx: stream.fileIdx, sources: stream.sources,
                                                                        season: s.episode?.season, episode: s.episode?.episode, step: { _ in }) {
                    // The NAS has it: the TV plays straight from the NAS, nothing goes through this device
                    guard self.lgMovie === s else { return }
                    url = fromServer.url
                } else if let hash = stream.infoHash {
                    self.cast.lgMovieStarting(info, on: tv, step: "Starting the torrent on this device")
                    self.keepAwakeForLGMovie(s, true)
                    let opened: TorrentStreamer.Opened
                    if let running = TorrentStreamer.shared.current(infoHash: hash) {
                        opened = running
                    } else {
                        opened = try await TorrentStreamer.shared.open(infoHash: hash, fileIdx: stream.fileIdx, sources: stream.sources,
                                                                       season: s.episode?.season, episode: s.episode?.episode) { text in
                            Task { @MainActor [weak self] in
                                guard let self, self.lgMovie === s, !s.started else { return }
                                self.cast.lgMovieStarting(info, on: tv, step: text)
                            }
                        }
                    }
                    guard self.lgMovie === s else { return }
                    PhoneLink.shared.setMedia(opened.url)
                    url = link.appending(path: "media").appending(path: opened.fileName.isEmpty ? "video.mkv" : opened.fileName)
                } else if let direct = stream.url.flatMap(URL.init(string:)) {
                    if stream.headers.isEmpty {
                        url = direct
                    } else {
                        // The TV can't send the source's own request headers: this device relays it with them
                        PhoneLink.shared.setMedia(direct, headers: stream.headers)
                        url = link.appending(path: "media").appending(path: direct.lastPathComponent.isEmpty ? "video" : direct.lastPathComponent)
                    }
                } else {
                    throw PhoneLink.Failure(message: "This source's link is broken. Try another one.")
                }
                let subs = await self.lgSubtitles(for: s)
                guard self.lgMovie === s else { return }
                var params: [String: Any] = ["url": url.absoluteString, "title": info["title"] ?? meta.name, "link": link.absoluteString,
                                             "startAt": Int(resume * 1000), "subs": subs]
                if let sub = s.subtitle { params["sub"] = sub }
                if let p = meta.poster?.absoluteString { params["poster"] = p }
                try await self.cast.lgPlayMovie(params, info: info, on: tv)
                self.showToast(stream.isTorrent ? "Playing on \(tv.displayName). Keep Antenna open on this device." : "Playing on \(tv.displayName)")
            } catch {
                guard self.lgMovie === s else { return }
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                self.castError = message
                self.showToast(message)
                self.endLGMovie(stopTV: false)
                self.cast.disconnect(stopTV: false)
            }
        }
    }

    /// Subtitles from the add-ons, the language picked last time first (the TV fetches the one you choose).
    private func lgSubtitles(for s: LGMovieSession) async -> [[String: String]] {
        let all = await withTaskGroup(of: [StremioSubtitle]?.self) { group -> [StremioSubtitle] in
            group.addTask { [stremio] in
                await stremio.subtitles(type: s.meta.type, videoID: s.videoID, fileName: s.stream.filename, fileSize: s.stream.videoSize)
            }
            group.addTask { try? await Task.sleep(for: .seconds(6)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? []
        }
        let wanted = UserDefaults.standard.string(forKey: "subtitleLang")
        var seen = [String: Int]()
        let ordered = all.filter { $0.lang == wanted } + all.filter { $0.lang != wanted }
        var out: [[String: String]] = []
        for sub in ordered where out.count < 10 {
            let n = (seen[sub.lang] ?? 0) + 1
            seen[sub.lang] = n
            if n > 2 { continue }   // two per language is plenty to pick from
            out.append(["lang": sub.lang, "label": n > 1 ? "\(sub.languageName) \(n)" : sub.languageName, "url": sub.url.absoluteString])
        }
        return out
    }

    private func lgMovieReport(_ r: [String: Any], for s: LGMovieSession) {
        guard lgMovie === s else { return }
        let state = (r["state"] as? String) ?? ""
        if state == "playing" || state == "paused" { s.started = true }
        cast.lgMovieReport(r)
        s.position = ((r["pos"] as? NSNumber)?.doubleValue ?? 0) / 1000
        s.duration = ((r["dur"] as? NSNumber)?.doubleValue ?? 0) / 1000
        switch state {
        case "stopped":
            saveLGProgress(s, final: true)
            endLGMovie(stopTV: false)
            cast.disconnect(stopTV: false)
        case "ended":
            if s.duration > 0 { s.position = s.duration }
            saveLGProgress(s, final: true)
        default:
            if s.started, Date().timeIntervalSince(s.lastSave) >= 10 { saveLGProgress(s, final: false) }
        }
    }

    private func saveLGProgress(_ s: LGMovieSession, final: Bool) {
        guard s.started, s.position > 0 else { return }
        s.lastSave = Date()
        stremio.recordProgress(meta: s.detail?.meta ?? s.meta, videoID: s.videoID, nextVideoID: s.next?.id,
                               time: s.position, duration: s.duration, final: final)
    }

    private func lgMovieCommand(_ action: String) {
        guard let s = lgMovie else { return }
        switch action {
        case "stop":
            saveLGProgress(s, final: true)
            endLGMovie(stopTV: true)
        case "next":
            lgNextEpisode(s)
        default: break
        }
    }

    /// The next episode, from the same kind of source (same add-on and quality) when one turns up.
    private func lgNextEpisode(_ s: LGMovieSession) {
        guard let next = s.next else { return }
        saveLGProgress(s, final: true)
        let meta = s.meta, detail = s.detail, group = s.stream.bingeGroup, addon = s.stream.addonName, tv = s.tv
        showToast("Finding \(next.label)…")
        Task {
            var fallback: StremioStream?
            for await groups in stremio.sources(type: meta.type, videoID: next.id) {
                let streams = groups.compactMap { g -> [StremioStream]? in if case .loaded(let x) = g.state { x } else { nil } }.flatMap { $0 }
                if let group, let match = streams.first(where: { $0.bingeGroup == group && $0.playable }) {
                    castMovieToLG(meta: meta, detail: detail, video: next, videoID: next.id, stream: match, startAt: 0, to: tv)
                    return
                }
                fallback = fallback ?? streams.first { $0.addonName == addon && $0.playable }
            }
            if let fallback { castMovieToLG(meta: meta, detail: detail, video: next, videoID: next.id, stream: fallback, startAt: 0, to: tv) }
            else { showToast("No sources found for \(next.label).") }
        }
    }

    /// Ends the session on this device. `stopTV` asks the TV to stop too (with its next report, so the link stays up
    /// a few seconds). `keepTorrent`: the next movie reuses the torrent that is downloading.
    func endLGMovie(stopTV: Bool, keepTorrent: Bool = false) {
        guard let s = lgMovie else { return }
        lgMovie = nil
        s.task?.cancel()
        keepAwakeForLGMovie(s, false)
        cast.lgMovieEnded()
        if stopTV {
            PhoneLink.shared.send(["action": "stop"])
            Task {
                try? await Task.sleep(for: .seconds(3))
                if self.lgMovie == nil { PhoneLink.shared.end() }
            }
        } else {
            PhoneLink.shared.setMedia(nil)
        }
        if s.stream.isTorrent && !keepTorrent { DispatchQueue.global().async { TorrentStreamer.shared.stop() } }
    }

    /// The download and the link to the TV live on this device: keep it from sleeping while a torrent plays on the TV.
    private func keepAwakeForLGMovie(_ s: LGMovieSession, _ on: Bool) {
        #if os(iOS)
        if on {
            UIApplication.shared.isIdleTimerDisabled = true
            if s.backgroundTask == .invalid {
                s.backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Movie on the TV") { [weak s] in
                    guard let s, s.backgroundTask != .invalid else { return }
                    UIApplication.shared.endBackgroundTask(s.backgroundTask)
                    s.backgroundTask = .invalid
                }
            }
        } else {
            if movie == nil { UIApplication.shared.isIdleTimerDisabled = false }
            if s.backgroundTask != .invalid { UIApplication.shared.endBackgroundTask(s.backgroundTask); s.backgroundTask = .invalid }
        }
        #endif
    }
}
