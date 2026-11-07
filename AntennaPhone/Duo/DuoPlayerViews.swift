import SwiftUI

// MARK: - Open flat: Stadium

/// The live player on the open iPhone Duo: the channel on the left page (rewind and controls under it),
/// the live guide on the right page, so you can look for something else without leaving the game.
struct DuoStadiumPlayer: View {
    @Environment(AppModel.self) private var model
    /// Fills the whole inner screen with the picture (the full-screen player); its button brings this back.
    let fullScreen: () -> Void
    private var player: PlayerController { model.player }

    var body: some View {
        TwoPages {
            VStack(alignment: .leading, spacing: 14) {
                DuoPlayerTopBar(fullScreen: fullScreen)
                DuoVideo()
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .onTapGesture(count: 2, perform: fullScreen)
                    .simultaneousGesture(MagnifyGesture().onEnded { if $0.magnification > 1.15 { fullScreen() } })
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

/// The live player standing half-folded on a table: the picture fills the upper half, and the flat half is a deck
/// of big tiles that starts well clear of the hinge. After a few seconds untouched the deck fades and the flat half
/// goes dark, so nothing glows under the picture; a tap on either half brings it back.
struct DuoTabletopPlayer: View {
    @Environment(AppModel.self) private var model
    let layFlat: () -> Void
    @State private var showDeck = true
    @State private var hideTask: Task<Void, Never>?
    private var player: PlayerController { model.player }

    var body: some View {
        GeometryReader { geo in
            let half = geo.size.height / 2
            VStack(spacing: 0) {
                DuoVideo()
                    .frame(height: half)
                    .contentShape(Rectangle())
                    .onTapGesture { showDeck ? hideDeck() : poke() }
                    // Pinch out: the picture fills the upper half; pinch in: it fits again.
                    .simultaneousGesture(MagnifyGesture().onEnded { v in
                        if v.magnification > 1.15 { player.fillsScreen = true }
                        else if v.magnification < 0.87 { player.fillsScreen = false }
                    })

                deck
                    .opacity(showDeck ? 1 : 0)
                    .allowsHitTesting(showDeck)
                    .frame(maxWidth: .infinity)
                    .frame(height: half)
                    .background(Color.black)
                    .contentShape(Rectangle())
                    .onTapGesture { showDeck ? hideDeck() : poke() }
                    // Scrubbing and swiping the channel strip count as use too.
                    .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { _ in poke() })
            }
        }
        .background(Color.black)
        .animation(.easeOut(duration: 0.35), value: showDeck)
        .onAppear { poke() }
        .onDisappear { hideTask?.cancel() }
        .onChange(of: player.state) { poke() }
    }

    private var deck: some View {
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                tile("xmark", label: "Close the player", size: 17) { model.stopPlaying() }
                    .frame(width: 56)
                nowPlaying
                tile("pip.enter", label: "Picture in picture", size: 17) { model.enterPiP() }
                    .frame(width: 56)
                if let ch = model.playing {
                    tile(model.isFavorite(ch) ? "star.fill" : "star",
                         label: model.isFavorite(ch) ? "Remove from favorites" : "Add to favorites", size: 17) {
                        model.toggleFavorite(ch)
                    }
                    .frame(width: 56)
                }
            }
            .frame(height: 52)

            HStack(spacing: 10) {
                if player.canRewind {
                    tile("gobackward.30", label: "Back 30 seconds", size: 24) { player.seek(by: -30) }
                        .frame(width: 112)
                }
                tile(player.state == .paused ? "play.fill" : "pause.fill",
                     label: player.state == .paused ? "Play" : "Pause", size: 32, prominent: true) { player.togglePause() }
                if player.canRewind {
                    tile("goforward.30", label: "Forward 30 seconds", size: 24) { player.seek(by: 30) }
                        .frame(width: 112)
                        .disabled(!player.isBehindLive)
                        .opacity(player.isBehindLive ? 1 : 0.4)
                }
            }
            .frame(height: 76)

            if let t = player.timeline {
                HStack(spacing: 12) {
                    RewindBar(timeline: t, live: !player.isBehindLive) { player.seek(to: $0); poke() }
                    if player.isBehindLive {
                        Button { player.goLive(); poke() } label: {
                            HStack(spacing: 6) {
                                Circle().fill(Theme.live).frame(width: 7, height: 7)
                                Text("Live").font(.system(size: 13.5, weight: .bold))
                            }
                            .padding(.horizontal, 14)
                            .frame(height: 36)
                            .background(.white.opacity(0.09), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Back to live")
                    }
                }
                .padding(.horizontal, 4)
                .frame(height: 40)
            }

            DuoChannelStrip()

            HStack(spacing: 12) {
                PlayOnTVButton()
                Spacer()
                // When the hinge put us here, unfolding the phone is how to leave.
                if !DuoHinge.shared.halfFolded {
                    Button { layFlat() } label: {
                        Label("Lay flat", systemImage: "rectangle")
                    }
                    .buttonStyle(PillButtonStyle())
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 28)   // Keeps every control clear of the hinge.
        .padding(.bottom, 14)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// What's on: the channel's logo, the programme and the channel name, in one wide tile.
    @ViewBuilder private var nowPlaying: some View {
        HStack(spacing: 10) {
            if let ch = model.playing {
                ChannelLogo(channel: ch, width: 40, height: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.schedule(for: ch).current?.title ?? ch.displayName)
                        .font(.system(size: 14.5, weight: .bold)).lineLimit(1)
                    Text(ch.displayName).font(.system(size: 11.5)).foregroundStyle(Theme.muted).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 16))
    }

    private func tile(_ symbol: String, label: String, size: CGFloat, prominent: Bool = false,
                      action: @escaping () -> Void) -> some View {
        Button { action(); poke() } label: {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(prominent ? Theme.accentInk : Theme.fg)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(prominent ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.white.opacity(0.09)),
                            in: RoundedRectangle(cornerRadius: 16))
                .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// Shows the deck and starts the clock again. It only fades while the channel is actually playing.
    private func poke() {
        showDeck = true
        hideTask?.cancel()
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "AntennaDevKeepControls") { return }
        #endif
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, player.state == .playing else { return }
            showDeck = false
        }
    }

    private func hideDeck() {
        guard player.state == .playing else { return }
        hideTask?.cancel()
        showDeck = false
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
            if TVScreen.shared.connected { OnTVPlacard() } else { VideoSurface(player: player) }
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
            // Why picture in picture didn't start, on the picture where it was asked for.
            if let notice = player.pipNotice {
                Text(notice)
                    .font(.system(size: 13, weight: .medium))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 12))
                    .padding(14)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .foregroundStyle(.white)
        .animation(.easeOut(duration: 0.2), value: player.pipNotice)
    }
}

/// Close, the channel, full screen, picture in picture and favourite, above the video on the left page.
struct DuoPlayerTopBar: View {
    @Environment(AppModel.self) private var model
    let fullScreen: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            DuoRoundButton(symbol: "chevron.down", label: "Close the player") { model.stopPlaying() }
            if let ch = model.playing {
                ChannelLogo(channel: ch, width: 40, height: 30)
                Text(ch.displayName).font(.system(size: 15, weight: .semibold)).lineLimit(1)
            }
            Spacer(minLength: 8)
            DuoRoundButton(symbol: "arrow.up.left.and.arrow.down.right", label: "Full screen", action: fullScreen)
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
