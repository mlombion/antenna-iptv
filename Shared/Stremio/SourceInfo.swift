import Observation
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// What a source is, read from what add-ons write in its name and description (Torrentio and the like:
/// "4k HDR", "💾 12.3 GB", "👤 230"): picture size, HDR, file size, seeders. Same rules as the Android app.
struct SourceInfo: Equatable {
    /// "4K", "1440p", "1080p", "720p", "SD", or nil when the add-on doesn't say.
    let quality: String?
    /// "DV", "HDR10+", "HDR", or nil for a standard (SDR) picture.
    let hdr: String?
    let sizeBytes: Int64?
    let seeders: Int?

    /// Best first, as the filter shows them.
    static let qualities = ["4K", "1440p", "1080p", "720p", "SD"]

    init(_ s: StremioStream) {
        let text = [s.name, s.description, s.filename].compactMap { $0 }.joined(separator: " ").replacingOccurrences(of: "\n", with: " ")
        func has(_ pattern: String) -> Bool { text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        if has(#"\b(2160p|4k|uhd)\b"#) { quality = "4K" }
        else if has(#"\b1440p\b"#) { quality = "1440p" }
        else if has(#"\b(1080p|1080i|fhd)\b"#) { quality = "1080p" }
        else if has(#"\b720p\b"#) { quality = "720p" }
        else if has(#"\b(480p|576p|360p|sd|dvdrip|dvd)\b"#) { quality = "SD" }
        else { quality = nil }
        // "HDRip" is an ordinary SD rip, not HDR: the word boundary keeps it out.
        if has(#"\b(dv|dovi|dolby[ ._-]?vision)\b"#) { hdr = "DV" }
        else if has(#"\bhdr10(\+|plus)"#) { hdr = "HDR10+" }
        else if has(#"\bhdr(10)?\b"#) { hdr = "HDR" }
        else { hdr = nil }
        if let size = s.videoSize {
            sizeBytes = size
        } else if let m = text.range(of: #"(\d+(?:[.,]\d+)?)\s*(TB|GB|MB)\b"#, options: [.regularExpression, .caseInsensitive]) {
            let part = String(text[m])
            let number = Double(part.prefix { $0.isNumber || $0 == "." || $0 == "," }.replacingOccurrences(of: ",", with: ".")) ?? 0
            let unit = part.uppercased()
            sizeBytes = Int64(number * (unit.hasSuffix("TB") ? 1e12 : unit.hasSuffix("GB") ? 1e9 : 1e6))
        } else {
            sizeBytes = nil
        }
        if let m = text.range(of: #"(?:👤|seeds?:?|seeders?:?)\s*\d+"#, options: [.regularExpression, .caseInsensitive]) {
            seeders = Int(text[m].filter(\.isNumber))
        } else {
            seeders = nil
        }
    }

    /// "12.3 GB" / "850 MB".
    static func format(_ bytes: Int64) -> String {
        bytes >= 1_000_000_000 ? String(format: "%.1f GB", Double(bytes) / 1e9) : "\(bytes / 1_000_000) MB"
    }
}

/// How the sources list is sorted.
enum SourceSort: String, CaseIterable, Identifiable {
    case best, smallest, largest, seeders
    var id: String { rawValue }
    var label: String {
        switch self {
        case .best: "Best match"
        case .smallest: "Smallest first"
        case .largest: "Largest first"
        case .seeders: "Most seeders"
        }
    }
}

/// The sources list's filters, remembered: picture size, HDR (hidden on screens that can't show it), sort.
@MainActor @Observable
final class SourceFilters {
    static let shared = SourceFilters()

    var quality: String? { didSet { UserDefaults.standard.set(quality, forKey: "sourceQuality") } }
    var sort: SourceSort { didSet { UserDefaults.standard.set(sort.rawValue, forKey: "sourceSort") } }
    /// Follows the screen until you choose otherwise.
    var showHDR: Bool {
        didSet {
            if showHDR == Self.screenShowsHDR { UserDefaults.standard.removeObject(forKey: "showHDR") } else { UserDefaults.standard.set(showHDR, forKey: "showHDR") }
        }
    }

    /// Screens without HDR show HDR sources dark and washed out.
    static var screenShowsHDR: Bool {
        #if os(macOS)
        return (NSScreen.main?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1) > 1
        #else
        return UIScreen.main.potentialEDRHeadroom > 1
        #endif
    }

    private init() {
        let d = UserDefaults.standard
        quality = d.string(forKey: "sourceQuality")
        sort = SourceSort(rawValue: d.string(forKey: "sourceSort") ?? "") ?? .best
        showHDR = d.object(forKey: "showHDR") as? Bool ?? Self.screenShowsHDR
    }

    struct Entry: Identifiable {
        let addon: String
        let stream: StremioStream
        let info: SourceInfo
        var id: UUID { stream.id }
    }

    /// Every loaded source, in add-on order.
    func all(_ groups: [StremioStore.SourceGroup]) -> [Entry] {
        groups.flatMap { g -> [Entry] in
            guard case .loaded(let streams) = g.state else { return [] }
            return streams.map { Entry(addon: g.addon, stream: $0, info: SourceInfo($0)) }
        }
    }

    /// The ones that pass the filters, in the chosen order.
    func visible(_ all: [Entry]) -> [Entry] {
        let passing = all.filter { (quality == nil || $0.info.quality == quality) && (showHDR || $0.info.hdr == nil) }
        switch sort {
        case .best: return passing
        // Unknown sizes and seeders go last.
        case .smallest: return passing.sorted { ($0.info.sizeBytes ?? .max) < ($1.info.sizeBytes ?? .max) }
        case .largest: return passing.sorted { ($0.info.sizeBytes ?? -1) > ($1.info.sizeBytes ?? -1) }
        case .seeders: return passing.sorted { ($0.info.seeders ?? -1) > ($1.info.seeders ?? -1) }
        }
    }
}

/// Picture size buttons, HDR and a sort menu above a sources list. Only sizes that were actually found are offered.
struct SourceFilterBar: View {
    let all: [SourceFilters.Entry]
    @State private var filters = SourceFilters.shared

    var body: some View {
        let countable = filters.showHDR ? all : all.filter { $0.info.hdr == nil }
        let hdrCount = all.filter { $0.info.hdr != nil }.count
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                Menu {
                    ForEach(SourceSort.allCases) { s in
                        Button { filters.sort = s } label: { if s == filters.sort { Label(s.label, systemImage: "checkmark") } else { Text(s.label) } }
                    }
                } label: {
                    Label(filters.sort.label, systemImage: "arrow.up.arrow.down").font(.system(size: 12.5, weight: .semibold))
                }
                .fixedSize()
                .padding(.horizontal, 12).frame(height: 30).background(Theme.surface2, in: Capsule())
                chip("All \(countable.count)", on: filters.quality == nil) { filters.quality = nil }
                ForEach(SourceInfo.qualities.filter { q in all.contains { $0.info.quality == q } }, id: \.self) { q in
                    chip("\(q) \(countable.filter { $0.info.quality == q }.count)", on: filters.quality == q) { filters.quality = q }
                }
                if hdrCount > 0 {
                    chip(filters.showHDR ? "HDR shown" : "HDR hidden \(hdrCount)", on: false, accent: !filters.showHDR) { filters.showHDR.toggle() }
                        .help(SourceFilters.screenShowsHDR ? "Show or hide HDR and Dolby Vision sources" : "This screen can't show HDR, so HDR sources look dark")
                }
            }
            .padding(.vertical, 2)
        }
        .scrollIndicators(.never)
    }

    private func chip(_ label: String, on: Bool, accent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                .padding(.horizontal, 13).frame(height: 30)
                .background(on ? Theme.accent : Theme.surface2, in: Capsule())
                .foregroundStyle(on ? Theme.accentInk : accent ? Theme.accent : Theme.fg)
        }
        .buttonStyle(.plain)
    }
}

/// Quality, HDR, size and seeders as small badges on a source.
struct SourceBadges: View {
    let info: SourceInfo

    var body: some View {
        HStack(spacing: 6) {
            if let q = info.quality { badge(q, Theme.fg, Theme.surface3) }
            if let h = info.hdr { badge(h, Theme.accentInk, Theme.accent) }
            if let s = info.sizeBytes { badge(SourceInfo.format(s), Theme.muted, .clear) }
            if let n = info.seeders { badge("👤 \(n)", Theme.muted, .clear) }
        }
    }

    private func badge(_ text: String, _ fg: Color, _ bg: Color) -> some View {
        Text(text).font(.system(size: 10.5, weight: .bold)).foregroundStyle(fg).lineLimit(1)
            .padding(.horizontal, 5).padding(.vertical, 1.5)
            .background(bg, in: RoundedRectangle(cornerRadius: 4))
    }
}
