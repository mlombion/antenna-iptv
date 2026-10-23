import Foundation
import Observation

/// What a "see all" grid shows: a whole row of Movies & Series.
enum MovieGrid: Identifiable, Hashable {
    case continueWatching
    case library
    case catalog(addonURL: String, catalog: StremioCatalog)
    case search(addonURL: String, catalog: StremioCatalog, query: String)

    var id: String {
        switch self {
        case .continueWatching: "cw"
        case .library: "library"
        case .catalog(let a, let c): "c:\(a)/\(c.id)"
        case .search(let a, let c, let q): "s:\(a)/\(c.id)/\(q)"
        }
    }

    var title: String {
        switch self {
        case .continueWatching: "Continue watching"
        case .library: "Your library"
        case .catalog(_, let c): "\(c.name) · \(typeLabel(c.type))"
        case .search(_, let c, let q): "“\(q)” in \(c.name) · \(typeLabel(c.type))"
        }
    }
}

func typeLabel(_ type: String) -> String {
    switch type { case "movie": "Movies"; case "series": "Series"; case "anime": "Anime"; default: type.capitalized }
}

/// The titles of a grid, with the name filter and Movies / Series choice. Catalogs keep loading pages as you
/// scroll down (for add-ons that have more than one page). Shared by the Mac and iPhone grids.
@MainActor @Observable
final class MovieGridModel {
    struct Entry: Identifiable {
        let meta: StremioMeta
        let subtitle: String?
        let progress: Double?
        var id: String { meta.id }
    }

    let grid: MovieGrid
    private let store: StremioStore
    private var pages: [StremioMeta] = []
    private(set) var loadingMore = false
    private(set) var exhausted = false
    private(set) var failed = false
    var filter = ""
    var type: String?

    init(grid: MovieGrid, store: StremioStore) {
        self.grid = grid
        self.store = store
    }

    var addon: StremioAddon? {
        switch grid {
        case .catalog(let url, _), .search(let url, _, _): store.addons.first { $0.transportURL == url }
        default: nil
        }
    }

    private var allEntries: [Entry] {
        switch grid {
        case .continueWatching:
            return store.continueWatching.map { Entry(meta: $0.meta, subtitle: $0.episodeLabel ?? $0.minutesLeft.map { "\($0) min left" }, progress: $0.progress) }
        case .library:
            return store.libraryItems.map { Entry(meta: $0.meta, subtitle: nil, progress: nil) }
        case .catalog, .search:
            return pages.map { Entry(meta: $0, subtitle: $0.releaseInfo, progress: nil) }
        }
    }

    /// Movies / Series choices, when the row mixes both (your library usually does).
    var types: [String] { Array(Set(allEntries.map(\.meta.type))).filter { !$0.isEmpty }.sorted() }

    var entries: [Entry] {
        let q = filter.trimmingCharacters(in: .whitespaces)
        return allEntries.filter { e in
            (type == nil || e.meta.type == type) && (q.isEmpty || e.meta.name.localizedCaseInsensitiveContains(q))
        }
    }

    /// "Cinemeta · 120 titles+" (the + while more pages can still load).
    func subtitle(count: Int) -> String {
        [addon?.name, "\(count) title\(count == 1 ? "" : "s")" + (exhausted || addon == nil ? "" : "+")].compactMap { $0 }.joined(separator: " · ")
    }

    var emptyMessage: String {
        failed ? "This add-on didn't answer. Try again later." : filter.isEmpty ? "Nothing here yet." : "Nothing matches “\(filter)”."
    }

    func start() {
        guard pages.isEmpty, !exhausted else { return }
        switch grid {
        case .catalog(_, let c):
            // Start from what the row already loaded.
            if case .loaded(let metas)? = store.rows[c.id] { pages = metas } else { loadMore() }
            if !c.supportsPaging { exhausted = !pages.isEmpty }
        case .search(_, let c, _):
            if case .loaded(let metas)? = store.searchResults[c.id] { pages = metas }
            exhausted = !c.supportsPaging
            if pages.isEmpty { loadMore() }
        default:
            exhausted = true
        }
    }

    /// Call when the last title comes into view.
    func loadMore() {
        guard !loadingMore, !exhausted, let addon else { return }
        let catalog: StremioCatalog, query: String?
        switch grid {
        case .catalog(_, let c): catalog = c; query = nil
        case .search(_, let c, let q): catalog = c; query = q
        default: return
        }
        loadingMore = true
        Task {
            defer { loadingMore = false }
            do {
                let page = try await StremioAPI.catalog(addon, catalog, search: query, skip: pages.count)
                let known = Set(pages.map(\.id))
                let new = page.filter { !known.contains($0.id) }
                pages += new
                // No new titles means the add-on has no more pages (some just repeat the last one).
                if new.isEmpty || !catalog.supportsPaging { exhausted = true }
            } catch {
                failed = pages.isEmpty
                exhausted = true
            }
        }
    }
}
