import Foundation

/// A playlist link (M3U), the other kind of source next to Xtream subscriptions: iptv-org's free channels,
/// a provider's "m3u_plus" link, or a file. Each entry is a channel with its own address.
struct M3UPlaylist: Sendable {
    let url: URL

    enum PlaylistError: LocalizedError {
        case badURL, unreachable(String), notAPlaylist, empty
        var errorDescription: String? {
            switch self {
            case .badURL: "That doesn't look like a link. It usually starts with http:// or https:// and ends in .m3u or .m3u8."
            case .unreachable(let why): "Couldn't download the playlist. \(why)"
            case .notAPlaylist: "That link isn't an M3U playlist."
            case .empty: "The playlist has no channels."
            }
        }
    }

    /// "iptv-org.github.io/iptv/index.m3u" → a URL; nil when it can't be one.
    static func normalize(_ text: String) -> URL? {
        var t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        if t.hasPrefix("/") || t.hasPrefix("~") { return URL(fileURLWithPath: (t as NSString).expandingTildeInPath) }
        if !t.contains("://") { t = "https://" + t }
        guard let u = URL(string: t), let scheme = u.scheme?.lowercased(), ["http", "https", "file"].contains(scheme) else { return nil }
        return u
    }

    func load() async throws -> Lineup {
        let data: Data
        if url.isFileURL {
            guard let d = try? Data(contentsOf: url) else { throw PlaylistError.unreachable("The file couldn't be opened.") }
            data = d
        } else {
            var req = URLRequest(url: url, timeoutInterval: 60)
            req.setValue("Mozilla/5.0 Antenna-IPTV", forHTTPHeaderField: "User-Agent")
            do {
                let (d, response) = try await URLSession.shared.data(for: req)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw PlaylistError.unreachable("The server answered \(http.statusCode).")
                }
                data = d
            } catch let e as PlaylistError {
                throw e
            } catch {
                throw PlaylistError.unreachable(error.localizedDescription)
            }
        }
        let text = String(decoding: data, as: UTF8.self)
        return try await Task.detached(priority: .userInitiated) { try Self.parse(text) }.value
    }

    /// Reads `#EXTINF` entries with their attributes (tvg-id, tvg-logo, group-title, http-user-agent,
    /// http-referrer), plus `#EXTGRP` and `#EXTVLCOPT` lines, which some playlists use instead.
    static func parse(_ text: String) throws -> Lineup {
        guard text.contains("#EXTINF") || text.contains("#EXTM3U") else { throw PlaylistError.notAPlaylist }
        var channels: [Channel] = []
        var groups: [String: String] = [:] // id → name
        var usedIDs = Set<Int>()

        var info: (name: String, attrs: [String: String])?
        var group: String?
        var userAgent: String?
        var referrer: String?

        for raw in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXTINF") {
                info = parseInfo(line); group = nil; userAgent = nil; referrer = nil
            } else if line.hasPrefix("#EXTGRP:") {
                group = String(line.dropFirst(8)).trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("#EXTVLCOPT:") {
                let opt = line.dropFirst(11)
                if opt.hasPrefix("http-user-agent=") { userAgent = String(opt.dropFirst(16)) }
                if opt.hasPrefix("http-referrer=") { referrer = String(opt.dropFirst(14)) }
            } else if line.hasPrefix("#") {
                continue
            } else if let entry = info, let url = URL(string: line), url.scheme != nil {
                let a = entry.attrs
                // "Animation;Kids" → "Animation"; no group goes to "Other".
                let groupName = (a["group-title"] ?? group ?? "").split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
                let categoryID = groupName.isEmpty || groupName.lowercased() == "undefined" ? "" : groupName
                if !categoryID.isEmpty { groups[categoryID] = groupName }

                let title = entry.name.isEmpty ? (a["tvg-name"] ?? url.host() ?? "Channel") : entry.name
                var (clean, quality) = Channel.clean(title)
                // iptv-org style "(576p)": the picture size, shown as a quality badge instead of in the name.
                if let r = clean.range(of: #"\s*\((\d{3,4})[pi]\)"#, options: .regularExpression) {
                    let lines = Int(clean[r].filter(\.isNumber)) ?? 0
                    if quality == nil { quality = lines >= 2160 ? "4K" : lines >= 1080 ? "FHD" : lines >= 720 ? "HD" : "SD" }
                    clean.removeSubrange(r)
                }
                // Stable across reloads, so favorites survive the playlist changing order.
                var id = Int((line + "|" + title).stableHash & 0x7FFF_FFFF)
                while usedIDs.contains(id) { id = (id + 1) & 0x7FFF_FFFF }
                usedIDs.insert(id)

                var ch = Channel(id: id, num: channels.count + 1, name: title, displayName: clean, quality: quality,
                                 iconURL: a["tvg-logo"].flatMap { $0.hasPrefix("http") ? URL(string: $0) : nil },
                                 categoryID: categoryID, epgID: a["tvg-id"].flatMap { $0.isEmpty ? nil : $0 }, hasArchive: false)
                ch.directURL = url
                ch.userAgent = a["http-user-agent"] ?? userAgent
                ch.referrer = a["http-referrer"] ?? referrer
                channels.append(ch)
                info = nil
            }
        }
        guard !channels.isEmpty else { throw text.contains("#EXTINF") ? PlaylistError.empty : PlaylistError.notAPlaylist }
        let categories = groups.map { LiveCategory(id: $0.key, name: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        let account = XtreamAccountInfo(status: "Active", expiry: nil, maxConnections: nil, activeConnections: nil, isTrial: false, formats: [])
        return Lineup(account: account, categories: categories, channels: channels, savedAt: Date())
    }

    /// `#EXTINF:-1 tvg-id="x" group-title="News",Channel name` → ("Channel name", attributes).
    private static func parseInfo(_ line: String) -> (name: String, attrs: [String: String]) {
        var attrs: [String: String] = [:]
        var name = ""
        var inQuotes = false
        var key = ""
        var value = ""
        var readingValue = false
        // Skip "#EXTINF:" and the duration.
        let body = line.drop { $0 != " " && $0 != "," }
        var idx = body.startIndex
        while idx < body.endIndex {
            let c = body[idx]
            if inQuotes {
                if c == "\"" { inQuotes = false; attrs[key.lowercased()] = value; key = ""; value = ""; readingValue = false } else { value.append(c) }
            } else if c == "\"" {
                inQuotes = readingValue
            } else if c == "=" {
                readingValue = true
            } else if c == "," {
                name = String(body[body.index(after: idx)...]).trimmingCharacters(in: .whitespaces)
                break
            } else if c == " " {
                key = ""; readingValue = false
            } else if !readingValue {
                key.append(c)
            }
            idx = body.index(after: idx)
        }
        return (name, attrs)
    }
}
