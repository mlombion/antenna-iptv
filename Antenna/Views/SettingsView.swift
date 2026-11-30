import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var removing: IPTVSource?

    var body: some View {
        @Bindable var settings = model.settings
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 22) {
                Text("Settings").font(.system(size: 22, weight: .semibold)).tracking(-0.3).padding(.top, 40)

                group("Sources") {
                    HStack(spacing: 14) {
                        Avatar(name: model.source?.name ?? "IPTV", size: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.source?.name ?? "IPTV").font(.system(size: 15, weight: .semibold))
                            Text(sourceDetail(model.source)).foregroundStyle(Theme.muted)
                        }
                        Spacer()
                        Button("Refresh channels") { Task { await model.refresh(silent: false) } }
                            .buttonStyle(PillButtonStyle())
                            .disabled(model.isRefreshing)
                        Button("Add a source") { model.beginAddSource() }
                            .buttonStyle(PillButtonStyle())
                    }
                    .padding(16)
                    HStack(spacing: 32) {
                        stat("Channels", model.channels.count.formatted())
                        if model.source?.isPlaylist == false {
                            stat("Status", model.accountInfo?.status ?? "—")
                            stat("Expires", model.accountInfo?.expiry?.formatted(.dateTime.day().month(.abbreviated).year()) ?? "Never")
                            stat("Screens", screens)
                        } else {
                            stat("Categories", model.categories.count.formatted())
                        }
                        stat("Last refresh", model.lastRefresh.map { $0.formatted(.relative(presentation: .named)) } ?? "—")
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 16)
                    // The other saved sources, one click away.
                    ForEach(model.sources.filter { $0.id != model.source?.id }) { src in
                        Divider().overlay(Theme.line)
                        HStack(spacing: 12) {
                            Image(systemName: src.isPlaylist ? "list.bullet.rectangle" : "antenna.radiowaves.left.and.right")
                                .foregroundStyle(Theme.muted).frame(width: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(src.name).font(.system(size: 13.5, weight: .medium))
                                Text(sourceDetail(src)).font(.system(size: 12)).foregroundStyle(Theme.faint)
                            }
                            Spacer()
                            Button("Switch") { model.switchSource(to: src) }.buttonStyle(PillButtonStyle())
                            Button { removing = src } label: { Image(systemName: "trash") }
                                .buttonStyle(.plain).foregroundStyle(Theme.muted).help("Remove \(src.name)")
                        }
                        .padding(.horizontal, 16).padding(.vertical, 10)
                    }
                }

                group("Playback") {
                    row("Stream format", "MPEG-TS starts faster with less delay. Try HLS if channels stutter or won't start.") {
                        Picker("", selection: $settings.format) {
                            ForEach(StreamFormat.allCases) { Text($0.label).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                    }
                    row("Buffer size", "A larger buffer stalls less on slow connections but takes longer to start.") {
                        Picker("", selection: $settings.buffer) {
                            ForEach(BufferSize.allCases) { Text($0.label).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                    }
                    row("Rewind buffer", "Keeps the channel you're watching on disk so you can pause, rewind and catch up. Works with MPEG-TS. About 2 GB per 30 minutes of HD, deleted when you change channel.") {
                        Picker("", selection: $settings.rewindMinutes) {
                            Text("Off").tag(0)
                            Text("15 minutes").tag(15)
                            Text("30 minutes").tag(30)
                            Text("1 hour").tag(60)
                            Text("2 hours").tag(120)
                        }
                        .labelsHidden().fixedSize()
                    }
                    row("Hardware decoding", "Uses the Mac's media engine. Lower CPU use and less heat.") {
                        Toggle("", isOn: $settings.hardwareDecoding).toggleStyle(.switch).labelsHidden().tint(Theme.accent)
                    }
                    row("Reconnect automatically", "Retries up to three times when a stream drops.", last: true) {
                        Toggle("", isOn: $settings.autoReconnect).toggleStyle(.switch).labelsHidden().tint(Theme.accent)
                    }
                }

                group("Movies & Series") {
                    row("Torrent server (NAS)", "Stremio's streaming server at home, e.g. on a NAS behind a VPN. When it answers, torrents download there; away from home they play on this Mac. Green: reachable now.", last: true) {
                        TorrentServerField()
                    }
                }

                group("Interface") {
                    row("When the app opens", nil) {
                        Picker("", selection: $settings.startSection) {
                            ForEach(StartSection.allCases) { Text($0.label).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                    }
                    row("Hide adult categories", nil, last: true) {
                        Toggle("", isOn: $settings.hideAdult).toggleStyle(.switch).labelsHidden().tint(Theme.accent)
                    }
                }

                group("Keyboard") {
                    VStack(alignment: .leading, spacing: 8) {
                        shortcut("↑ ↓", "Move through channels, or change channel while watching")
                        shortcut("← →", "Rewind or skip ahead 10 seconds while watching (⇧ for 60 seconds)")
                        shortcut("↵", "Watch the selected channel")
                        shortcut("0–9", "Go to a channel number")
                        shortcut("F", "Favorite the selected channel · full screen while watching")
                        shortcut("L / I / M", "Channel list · stream info · mute, while watching")
                        shortcut("P", "Picture in Picture: keep watching in a floating window")
                        shortcut("⌘K", "Search")
                    }
                    .padding(16)
                }

                Button("Remove \(model.source?.name ?? "this source")") { removing = model.source }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.live)
                    .confirmationDialog("Remove \(removing?.name ?? "this source")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
                        Button("Remove", role: .destructive) { if let r = removing { model.removeSource(r) }; removing = nil }
                    } message: {
                        Text(removing?.isPlaylist == true ? "Its channels and favorites are removed from this Mac." : "Its login, channels and favorites are removed from this Mac.")
                    }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.bottom, 40)
        }
        .flatScrollEdges()
    }

    private func sourceDetail(_ src: IPTVSource?) -> String {
        guard let src else { return "" }
        return src.isPlaylist ? "Playlist · \(src.host)" : "\(src.username) · \(src.host)"
    }

    private var screens: String {
        guard let max = model.accountInfo?.maxConnections else { return "—" }
        return "\(model.accountInfo?.activeConnections ?? 0) / \(max)"
    }

    private func group<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title).padding(.leading, 4)
            VStack(alignment: .leading, spacing: 0) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line))
        }
    }

    private func row<C: View>(_ title: String, _ detail: String?, last: Bool = false, @ViewBuilder control: () -> C) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(Theme.muted) }
            }
            Spacer()
            control()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .overlay(alignment: .bottom) { if !last { Rectangle().fill(Theme.line).frame(height: 1) } }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased()).font(.system(size: 10.5)).tracking(0.6).foregroundStyle(Theme.faint)
            Text(value).font(.system(size: 14, weight: .semibold, design: .monospaced))
        }
    }

    private func shortcut(_ keys: String, _ text: String) -> some View {
        HStack(spacing: 12) {
            Text(keys).font(.system(size: 12, design: .monospaced)).frame(width: 80, alignment: .leading)
                .foregroundStyle(Theme.accent)
            Text(text).foregroundStyle(Theme.muted)
        }
    }
}
