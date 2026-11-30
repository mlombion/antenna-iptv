import SwiftUI

struct PhoneSettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var removing: IPTVSource?

    var body: some View {
        @Bindable var settings = model.settings
        NavigationStack {
            Form {
                Section("Source") {
                    HStack(spacing: 12) {
                        Avatar(name: model.source?.name ?? "IPTV", size: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.source?.name ?? "IPTV").font(.system(size: 16, weight: .semibold))
                            Text(detail(model.source)).font(.system(size: 13)).foregroundStyle(Theme.muted)
                        }
                    }
                    LabeledContent("Channels", value: model.channels.count.formatted())
                    if model.source?.isPlaylist == false {
                        LabeledContent("Status", value: model.accountInfo?.status ?? "—")
                        LabeledContent("Expires", value: model.accountInfo?.expiry?.formatted(.dateTime.day().month(.abbreviated).year()) ?? "Never")
                        if let max = model.accountInfo?.maxConnections {
                            LabeledContent("Screens at once", value: "\(max)")
                        }
                    }
                    Button(model.isRefreshing ? "Refreshing…" : "Refresh channels") { Task { await model.refresh(silent: false) } }
                        .disabled(model.isRefreshing)
                }

                Section {
                    ForEach(model.sources.filter { $0.id != model.source?.id }) { src in
                        Button { model.switchSource(to: src) } label: {
                            HStack {
                                Image(systemName: src.isPlaylist ? "list.bullet.rectangle" : "antenna.radiowaves.left.and.right")
                                    .foregroundStyle(Theme.muted).frame(width: 24)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(src.name).foregroundStyle(Theme.fg)
                                    Text(detail(src)).font(.system(size: 12)).foregroundStyle(Theme.faint)
                                }
                                Spacer()
                                Text("Switch").foregroundStyle(Theme.accent)
                            }
                        }
                        .swipeActions { Button("Remove", role: .destructive) { removing = src } }
                    }
                    Button { model.beginAddSource() } label: { Label("Add a source", systemImage: "plus") }
                } header: {
                    Text("Other sources")
                } footer: {
                    Text("A source is an IPTV subscription or a playlist link (M3U), like iptv-org's free channels. Each keeps its own favorites. Swipe left on one to remove it.")
                }

                Section {
                    Button { model.showRemote = true } label: {
                        Label("Phone remote for your TV", systemImage: "av.remote")
                    }
                } footer: {
                    Text("Use this iPhone as a trackpad or air mouse for the whole TV or projector, not just Antenna. Turn on \"Antenna phone remote\" once in the TV's accessibility settings.")
                }

                Section {
                    Picker("Rewind buffer", selection: $settings.rewindMinutes) {
                        Text("Off").tag(0)
                        Text("15 minutes").tag(15)
                        Text("30 minutes").tag(30)
                        Text("1 hour").tag(60)
                    }
                    Picker("Stream format", selection: $settings.format) {
                        ForEach(StreamFormat.allCases) { Text($0.label).tag($0) }
                    }
                    Picker("Buffer size", selection: $settings.buffer) {
                        ForEach(BufferSize.allCases) { Text($0.label).tag($0) }
                    }
                    Toggle("Hardware decoding", isOn: $settings.hardwareDecoding)
                    Toggle("Reconnect automatically", isOn: $settings.autoReconnect)
                } header: {
                    Text("Playback")
                } footer: {
                    Text("Rewind keeps the channel you're watching on your phone so you can pause and go back. It needs MPEG-TS and uses about 2 GB per 30 minutes of HD, deleted when you change channel.")
                }

                Section("Interface") {
                    Toggle("Hide adult categories", isOn: $settings.hideAdult)
                }

                Section {
                    TorrentServerField()
                } header: {
                    Text("Torrent server (NAS)")
                } footer: {
                    Text("Stremio's streaming server at home, e.g. http://192.168.2.99:11470. When it answers, torrents download there (and the LG TV plays them straight from it); away from home they play on this iPhone. Green: reachable now.")
                }

                Section("Watching") {
                    tip("hand.tap", "Tap the video to show controls")
                    tip("hand.draw", "Swipe up or down to change channel")
                    tip("arrow.left.and.right", "Double-tap left or right to rewind or skip 10 s")
                    tip("star", "Swipe left on a channel to add it to Favorites")
                }

                Section {
                    Button("Remove \(model.source?.name ?? "this source")", role: .destructive) { removing = model.source }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
            .navigationTitle("Settings")
            .confirmationDialog("Remove \(removing?.name ?? "this source")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                                titleVisibility: .visible) {
                Button("Remove", role: .destructive) { if let r = removing { model.removeSource(r) }; removing = nil }
            } message: {
                Text(removing?.isPlaylist == true ? "Its channels and favorites are removed from this phone." : "Its login, channels and favorites are removed from this phone.")
            }
        }
    }

    private func detail(_ src: IPTVSource?) -> String {
        guard let src else { return "" }
        return src.isPlaylist ? "Playlist · \(src.host)" : "\(src.username) · \(src.host)"
    }

    private func tip(_ symbol: String, _ text: String) -> some View {
        Label(text, systemImage: symbol).foregroundStyle(Theme.muted)
    }
}
