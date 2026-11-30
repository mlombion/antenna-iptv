import SwiftUI

/// Which sources of an episode or movie were already used: the one last played (remembered on this device) and the
/// ones the NAS has already downloaded. Those go first in the sources list, so coming back to a show you can tap the
/// one that's ready.
enum SourceMarks {
    /// Same source, same file: infoHash + file for torrents, else the address. Matches the LG app's keys.
    static func key(_ s: StremioStream) -> String {
        if let h = s.infoHash { return "h:\(h.lowercased()):\(s.fileIdx.map(String.init) ?? "")" }
        return "u:\(s.url ?? "")"
    }

    static func lastPlayed(_ videoID: String) -> String? { UserDefaults.standard.string(forKey: "lastSrc." + videoID) }
    static func remember(_ videoID: String, _ s: StremioStream) { UserDefaults.standard.set(key(s), forKey: "lastSrc." + videoID) }

    /// The marked entries (downloaded first, then partly downloaded, last played breaking ties), and the rest in
    /// their own order.
    static func split(_ shown: [SourceFilters.Entry], progress: [String: Double], last: String?) -> (top: [SourceFilters.Entry], rest: [SourceFilters.Entry]) {
        func rank(_ e: SourceFilters.Entry) -> Int? {
            let k = key(e.stream), p = progress[k], isLast = k == last
            guard p != nil || isLast else { return nil }
            return (p.map { $0 >= 0.98 ? 0 : 2 } ?? 4) + (isLast ? 0 : 1)
        }
        let top = shown.compactMap { e in rank(e).map { (e, $0) } }.enumerated()
            .sorted { ($0.element.1, $0.offset) < ($1.element.1, $1.offset) }.map(\.element.0)
        let ids = Set(top.map(\.id))
        return (top, shown.filter { !ids.contains($0.id) })
    }
}

/// "✓ Downloaded" / "NAS 42%" / "Last played" over a source.
struct SourceMarkBadges: View {
    let progress: Double?
    let last: Bool

    var body: some View {
        if progress != nil || last {
            HStack(spacing: 6) {
                if let p = progress {
                    if p >= 0.98 { tag("✓ Downloaded", Theme.accentInk, Theme.accent) }
                    else { tag("NAS \(Int(p * 100))%", Theme.accent, Theme.surface3) }
                }
                if last { tag("Last played", Theme.fg, Theme.surface3) }
            }
        }
    }

    private func tag(_ text: String, _ fg: Color, _ bg: Color) -> some View {
        Text(text).font(.system(size: 10.5, weight: .heavy)).foregroundStyle(fg).lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(bg, in: RoundedRectangle(cornerRadius: 4))
    }
}
