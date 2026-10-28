import SwiftUI

// MARK: - Open flat: Stadium

/// The live player on the open iPhone Duo: the channel on the left page (rewind and controls under it),
/// the live guide on the right page, so you can look for something else without leaving the game.
struct DuoStadiumPlayer: View {
    @Environment(AppModel.self) private var model
    private var player: PlayerController { model.player }

    var body: some View {
        TwoPages {
            VStack(alignment: .leading, spacing: 14) {
                DuoPlayerTopBar()
                DuoVideo()
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                if let ch = model.playing { DuoNowInfo(channel: ch) }
                if let t = player.timeline {
                    RewindBar(timeline: t, live: !player.isBehindLive) { player.seek(to: $0) }
                }
                DuoTransport(big: false)
                Spacer(minLength: 0)
                PlayOnTVButton().frame(maxWidth: .infinity)
            }
            .padding(.leftPage)
        } right: {
            DuoLiveGuide()
                .padding(.rightPage)
                .background(Theme.surface)
        }
        .background(Theme.bg)
    }
}

/// The channels of the current list with what's on now; tap one to switch to it.
struct DuoLiveGuide: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Live guide").font(.system(size: 21, weight: .heavy))
                Spacer()
                Text("\(model.zapList.count) channels").font(.system(size: 12.5)).foregroundStyle(Theme.muted)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(model.zapList) { ch in
                            Button { model.play(ch, in: model.zapList) } label: {
                                PhoneChannelRow(channel: ch)
                                    .padding(.horizontal, 10)
                                    .background(ch.id == model.playing?.id ? Theme.surface3 : .clear, in: RoundedRectangle(cornerRadius: 12))
                            }
                            .buttonStyle(.plain)
                            .id(ch.id)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onAppear { if let id = model.playing?.id { proxy.scrollTo(id, anchor: .center) } }
                .onChange(of: model.playing?.id) { _, id in
                    if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } }
                }
            }
        }
    }
}

// MARK: - Half-folded: Tabletop

/// The live player standing half-folded on a table: the picture on the upper half, a control deck on the
/// flat half (rewind, big buttons, a channel strip), so a hand never covers the picture.
struct DuoTabletopPlayer: View {
    @Environment(AppModel.self) private var model
    let layFlat: () -> Void
    private var player: PlayerController { model.player }

    var body: some View {
        GeometryReader { geo in
            let half = geo.size.height / 2
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    DuoVideo()
                        .frame(height: min(geo.size.width * 9 / 16, half - 64))
                    HStack(spacing: 12) {
                        if let ch = model.playing {
                            let sched = model.schedule(for: ch)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(sched.current?.title ?? ch.displayName).font(.system(size: 20, weight: .heavy)).lineLimit(1)
                                Text(ch.displayName).font(.system(size: 13)).foregroundStyle(Theme.muted).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 8)
                        DuoRoundButton(symbol: "pip.enter", label: "Picture in picture") { model.enterPiP() }
                        DuoRoundButton(symbol: "chevron.down", label: "Close the player") { model.stopPlaying() }
                    }
                    .padding(.horizontal, 20)
                    .frame(maxHeight: .infinity)
                }
                .frame(height: half)
                .background(Color.black)

                VStack(spacing: 18) {
                    if let t = player.timeline {
                        RewindBar(timeline: t, live: !player.isBehindLive) { player.seek(to: $0) }
                    }
                    DuoTransport(big: true)
                    DuoChannelStrip()
                    Spacer(minLength: 0)
                    HStack(spacing: 12) {
                        PlayOnTVButton()
                        Spacer()
                        // When the hinge put us here, unfolding the phone is how to leave.
                        if !DuoHinge.shared.halfFolded {
                            Button(action: layFlat) {
                                Label("Lay flat", systemImage: "rectangle")
                            }
                            .buttonStyle(PillButtonStyle())
                        }
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 22)
                .padding(.bottom, 12)
                .frame(height: half)
                .background(Theme.surface)
            }
        }
        .background(Theme.bg)
    }
}

/// The current list's channels side by side, swiped through on the table half.
struct DuoChannelStrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("SWIPE TO CHANGE CHANNEL")
                .font(.system(size: 11.5, weight: .bold)).tracking(0.6)
                .foregroundStyle(Theme.faint)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 10) {
                        ForEach(model.zapList) { ch in
                            let on = ch.id == model.playing?.id
                            Button { model.play(ch, in: model.zapList) } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    ChannelLogo(channel: ch, width: 52, height: 39)
                                    Text(model.schedule(for: ch).current?.title ?? ch.displayName)
                                        .font(.system(size: 12))
                                        .foregroundStyle(on ? Theme.fg : Theme.muted)
                                        .lineLimit(1)
                                }
                                .padding(10)
                                .frame(width: 120, height: 92, alignment: .leading)
                                .background(on ? Theme.surface3 : Theme.surface2, in: RoundedRectangle(cornerRadius: 14))
                                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(on ? Theme.accent : .clear, lineWidth: 2))
                            }
                            .buttonStyle(.plain)
                            .id(ch.id)
                            .onAppear { model.requestEPG(ch) }
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .onAppear { if let id = model.playing?.id { proxy.scrollTo(id, anchor: .center) } }
                .onChange(of: model.playing?.id) { _, id in
                    if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } }
                }
            }
            .frame(height: 92)
        }
    }
}

// MARK: - Shared pieces

/// The video with its loading and error states, sized by whoever places it.
struct DuoVideo: View {
    @Environment(AppModel.self) private var model
    private var player: PlayerController { model.player }

    var body: some View {
        ZStack {
            Color.black
            VideoSurface(player: player)
            if player.state == .opening {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large).tint(.white)
                    if player.reconnectAttempt > 0 { Text("Reconnecting…").font(.system(size: 13)).foregroundStyle(.white.opacity(0.7)) }
                }
                .allowsHitTesting(false)
            }
            if case .failed(let message) = player.state {
                VStack(spacing: 10) {
                    Text("Can't play this channel").font(.system(size: 16, weight: .semibold))
                    Text(message).font(.system(size: 13)).foregroundStyle(.white.opacity(0.65)).multilineTextAlignment(.center)
                    HStack {
                        Button("Try again") { player.retry() }.buttonStyle(PillButtonStyle(prominent: true))
                        Button("Next channel") { model.zap(1) }.buttonStyle(PillButtonStyle())
                    }
                }
                .padding(18)
            }
        }
        .foregroundStyle(.white)
    }
}

/// Close, the channel, picture in picture and favourite, above the video on the left page.
struct DuoPlayerTopBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            DuoRoundButton(symbol: "chevron.down", label: "Close the player") { model.stopPlaying() }
            if let ch = model.playing {
                ChannelLogo(channel: ch, width: 40, height: 30)
                Text(ch.displayName).font(.system(size: 15, weight: .semibold)).lineLimit(1)
            }
            Spacer(minLength: 8)
            DuoRoundButton(symbol: "pip.enter", label: "Picture in picture") { model.enterPiP() }
            if let ch = model.playing {
                DuoRoundButton(symbol: model.isFavorite(ch) ? "star.fill" : "star",
                               label: model.isFavorite(ch) ? "Remove from favorites" : "Add to favorites") { model.toggleFavorite(ch) }
            }
        }
    }
}

/// Number, live or behind-live, what's on and what's next.
struct DuoNowInfo: View {
    @Environment(AppModel.self) private var model
    let channel: Channel
    private var player: PlayerController { model.player }

    var body: some View {
        let sched = model.schedule(for: channel)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("\(channel.num)").font(.system(size: 12, weight: .bold, design: .monospaced)).foregroundStyle(Theme.muted)
                if player.isBehindLive, let t = player.timeline {
                    BehindBadge(seconds: t.behind)
                } else {
                    LiveBadge()
                }
                QualityBadge(quality: channel.quality)
            }
            Text(sched.current?.title ?? channel.displayName).font(.system(size: 21, weight: .heavy)).lineLimit(1)
            if let next = sched.upcoming.first {
                Text("Next at \(next.start.clock) · \(next.title)").font(.system(size: 12.5)).foregroundStyle(Theme.muted).lineLimit(1)
            }
        }
    }
}

/// Back 30 s, play/pause, forward 30 s and back to live. `big` for the table half, where they're thumb targets.
struct DuoTransport: View {
    @Environment(AppModel.self) private var model
    let big: Bool
    private var player: PlayerController { model.player }

    var body: some View {
        HStack(spacing: big ? 20 : 8) {
            if player.canRewind {
                key("gobackward.30", label: "Back 30 seconds") { player.seek(by: -30) }
            }
            key(player.state == .paused ? "play.fill" : "pause.fill", label: player.state == .paused ? "Play" : "Pause", prominent: true) {
                player.togglePause()
            }
            if player.canRewind {
                key("goforward.30", label: "Forward 30 seconds") { player.seek(by: 30) }
                    .disabled(!player.isBehindLive)
                    .opacity(player.isBehindLive ? 1 : 0.4)
                Button { player.goLive() } label: {
                    HStack(spacing: 6) {
                        Circle().fill(Theme.live).frame(width: 7, height: 7)
                        Text("Live").font(.system(size: 13.5, weight: .bold))
                    }
                    .frame(maxWidth: big ? nil : .infinity)
                    .frame(minWidth: big ? 84 : nil, minHeight: big ? 52 : 48)
                    .background(Theme.surface2, in: RoundedRectangle(cornerRadius: big ? 26 : 14))
                }
                .buttonStyle(.plain)
                .disabled(!player.isBehindLive)
                .opacity(player.isBehindLive ? 1 : 0.4)
                .accessibilityLabel("Back to live")
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func key(_ symbol: String, label: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        let side: CGFloat = big ? (prominent ? 84 : 62) : 48
        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: big ? (prominent ? 32 : 24) : 19, weight: .semibold))
                .foregroundStyle(prominent ? Theme.accentInk : Theme.fg)
                .frame(width: big ? side : nil, height: side)
                .frame(maxWidth: big ? nil : .infinity)
                .background(prominent ? Theme.accent : Theme.surface2, in: RoundedRectangle(cornerRadius: big ? side / 2 : 14))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct DuoRoundButton: View {
    let symbol: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 40, height: 40)
                .background(Theme.surface2, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

// MARK: - Remote

/// The open Duo remote's left page: what the TV is playing (with its controls), or how to send something.
struct DuoTVNowPlaying: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.cast.active != nil {
                CastRemote().environment(\.embeddedCastRemote, true)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "tv").font(.system(size: 36)).foregroundStyle(Theme.faint)
                    Text(model.pointer.device.map { "Nothing from Antenna on \($0.displayName)" } ?? "Nothing playing on the TV")
                        .font(.system(size: 17, weight: .semibold)).multilineTextAlignment(.center)
                    Text("Pick a channel or a movie and choose Play on TV. What's on, the timeline and the controls show up on this page.")
                        .font(.system(size: 13.5)).foregroundStyle(Theme.muted)
                        .multilineTextAlignment(.center).frame(maxWidth: 300)
                }
                .padding(.rightPage)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.surface)
    }
}
