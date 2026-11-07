import Foundation

/// The IPTV provider's own movies and series, shown in Movies & Series beside the Stremio add-ons.
/// It presents itself as one more add-on (Movies and Series catalogs, title details, a direct source) so the
/// screens, search and player treat it like any other; `StremioAPI` answers its requests here instead of over HTTP.
@MainActor
final class ProviderLibrary {
    static let transport = "antenna-provider://library/manifest.json"
    static let idPrefix = "xtream:"
    /// The library of the IPTV source being shown, if it's an Xtream account.
    static var current: ProviderLibrary?

    let client: XtreamClient
    let name: String
    var hideAdult = true
    let addon: StremioAddon

    private var movies: [RawVod]?
    private var series: [RawSeries]?
    private var adultMovieCategories: Set<String> = []
    private var adultSeriesCategories: Set<String> = []
    private var loadingMovies: Task<[RawVod], Never>?
    private var loadingSeries: Task<[RawSeries], Never>?

    private static let pageSize = 100

    init(client: XtreamClient, name: String) {
        self.client = client
        self.name = name
        let catalogExtras: [JSON] = [["name": "search", "isRequired": false], ["name": "skip", "isRequired": false]]
        addon = StremioAddon(descriptor: [
            "transportUrl": Self.transport,
            "manifest": [
                "id": "antenna.provider",
                "name": name,
                "types": ["movie", "series"],
                "idPrefixes": [Self.idPrefix],
                "resources": ["catalog", "meta", "stream"],
                "catalogs": [
                    ["type": "movie", "id": "movies", "name": "Movies", "extra": catalogExtras],
                    ["type": "series", "id": "series", "name": "Series", "extra": catalogExtras],
                ],
            ] as JSON,
        ])!
    }

    // MARK: What the add-on answers

    func catalog(type: String, search: String?, skip: Int) async -> [StremioMeta] {
        let q = search?.trimmingCharacters(in: .whitespaces) ?? ""
        func matches(_ name: String) -> Bool { q.isEmpty || name.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        let metas: [StremioMeta]
        if type == "series" {
            metas = await allSeries()
                .filter { matches($0.name) }
                .map { StremioMeta(id: Self.idPrefix + "series:\($0.seriesID)", type: "series", name: $0.name,
                                   poster: $0.cover.flatMap(URL.init(string:))) }
        } else {
            metas = await allMovies()
                .filter { matches($0.name) }
                .map { StremioMeta(id: Self.idPrefix + "movie:\($0.streamID)", type: "movie", name: $0.name,
                                   poster: $0.icon.flatMap(URL.init(string:))) }
        }
        return Array(metas.dropFirst(skip).prefix(Self.pageSize))
    }

    func meta(type: String, id: String) async -> StremioMetaDetail? {
        if let movieID = Self.number(in: id, after: "movie:") {
            guard let m = await allMovies().first(where: { $0.streamID == movieID }) else { return nil }
            return StremioMetaDetail(Self.json([
                "id": id, "type": "movie", "name": m.name,
                "poster": m.icon, "description": m.plot,
                "releaseInfo": m.year, "imdbRating": Self.rating(m.rating),
            ]))
        }
        if let seriesID = Self.number(in: id, after: "series:") {
            let listed = await allSeries().first { $0.seriesID == seriesID }
            let info = try? await client.seriesInfo(id: seriesID)
            let videos: [JSON] = (info?.episodes ?? []).map { e in
                Self.json([
                    "id": Self.idPrefix + "episode:\(seriesID):\(e.id).\(e.container)",
                    "title": e.title, "season": e.season ?? 1, "episode": e.number ?? 0,
                    "released": Self.isoDay(e.released), "thumbnail": e.image, "overview": e.plot,
                ])
            }
            let released = info?.releaseDate ?? listed?.releaseDate
            let genres = (info?.genre ?? listed?.genre)?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            return StremioMetaDetail(Self.json([
                "id": id, "type": "series", "name": listed?.name ?? "Series",
                "poster": listed?.cover, "background": info?.backdrop,
                "description": info?.plot ?? listed?.plot,
                "genres": genres,
                "releaseInfo": released.map { String($0.prefix(4)) },
                "imdbRating": Self.rating(listed?.rating),
                "videos": videos,
            ]))
        }
        return nil
    }

    func streams(type: String, videoID: String) async -> [StremioStream] {
        let url: URL, container: String
        if let movieID = Self.number(in: videoID, after: "movie:") {
            container = await allMovies().first { $0.streamID == movieID }?.container ?? "mp4"
            url = client.movieURL(streamID: movieID, container: container)
        } else if let range = videoID.range(of: "episode:") {
            // "episode:<series>:<episode>.<container>"
            let file = videoID[range.upperBound...].split(separator: ":").last.map(String.init) ?? ""
            let dot = file.lastIndex(of: ".")
            let episodeID = dot.map { String(file[..<$0]) } ?? file
            container = dot.map { String(file[file.index(after: $0)...]) } ?? "mp4"
            url = client.episodeURL(episodeID: episodeID, container: container)
        } else {
            return []
        }
        return [StremioStream([
            "url": url.absoluteString,
            "name": name,
            "description": "\(container.uppercased()) · straight from your IPTV provider",
        ], addonName: name)].compactMap { $0 }
    }

    // MARK: Lists, downloaded once per session

    private func allMovies() async -> [RawVod] {
        if let movies { return visible(movies, adult: adultMovieCategories, category: \.categoryID) }
        if loadingMovies == nil {
            loadingMovies = Task {
                async let cats = try? client.vodCategories()
                let list = (try? await client.vodStreams()) ?? []
                adultMovieCategories = Set((await cats ?? []).filter(\.isAdult).map(\.id))
                AppLog.write("provider: \(list.count) movies")
                return list.sorted { $0.added > $1.added }
            }
        }
        let list = await loadingMovies!.value
        if !list.isEmpty { movies = list } else { loadingMovies = nil }   // An empty answer may be a hiccup: ask again next time.
        return visible(list, adult: adultMovieCategories, category: \.categoryID)
    }

    private func allSeries() async -> [RawSeries] {
        if let series { return visible(series, adult: adultSeriesCategories, category: \.categoryID) }
        if loadingSeries == nil {
            loadingSeries = Task {
                async let cats = try? client.seriesCategories()
                let list = (try? await client.seriesList()) ?? []
                adultSeriesCategories = Set((await cats ?? []).filter(\.isAdult).map(\.id))
                AppLog.write("provider: \(list.count) series")
                return list.sorted { $0.modified > $1.modified }
            }
        }
        let list = await loadingSeries!.value
        if !list.isEmpty { series = list } else { loadingSeries = nil }
        return visible(list, adult: adultSeriesCategories, category: \.categoryID)
    }

    private func visible<T>(_ list: [T], adult: Set<String>, category: KeyPath<T, String?>) -> [T] {
        guard hideAdult, !adult.isEmpty else { return list }
        return list.filter { $0[keyPath: category].map { !adult.contains($0) } ?? true }
    }

    // MARK: Helpers

    /// A JSON object without the fields the provider left empty.
    private static func json(_ fields: [String: Any?]) -> JSON { fields.compactMapValues { $0 } }

    private static func number(in id: String, after marker: String) -> Int? {
        guard id.hasPrefix(idPrefix), let r = id.range(of: marker) else { return nil }
        return Int(id[r.upperBound...])
    }

    /// Panels send ratings like "7.4", "0" or "": only a real one is worth showing.
    private static func rating(_ s: String?) -> String? {
        guard let s, let v = Double(s), v > 0 else { return nil }
        return String(format: "%.1f", v)
    }

    /// "2019-05-03" → the full date-time form Stremio's dates use.
    private static func isoDay(_ s: String?) -> String? {
        guard let s, s.count >= 10 else { return nil }
        return String(s.prefix(10)) + "T00:00:00.000Z"
    }
}
