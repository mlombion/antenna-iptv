import AVKit
import SwiftUI

/// Full-screen player. Tap shows the controls; swipe up or down changes channel;
/// double-tap the left or right side to rewind or skip 10 seconds.
/// On the open iPhone Duo it becomes two pages (Stadium), and standing half-folded the Tabletop layout.
struct PhonePlayerView: View {
    @Environment(AppModel.self) private var model
    @State private var showUI = true
    @State private var hideTask: Task<Void, Never>?
    @State private var showList = false
    @State private var skipFlash: (text: String, leading: Bool)?
    @State private var flashTask: Task<Void, Never>?
    /// The Tabletop layout, asked for with the Stand button (the Duo's inner screen, held with the fold across).
    @AppStorage("duoStand") private var stand = false
    /// On the open Duo: the picture over the whole inner screen instead of Stadium's video and live guide.
    @State private var duoFullScreen = false
    /// The size the layout is chosen from. When the Duo moves the app between its screens, iOS walks it through
    /// several in-between sizes in a second or two; choosing a layout for each one rebuilt the screen five times.
    /// The current layout stretches until the size holds still for a moment, then the right one takes over once.
    @State private var settledSize: CGSize?
    @State private var settleTask: Task<Void, Never>?

    private var player: PlayerController { model.player }

    var body: some View {
        GeometryReader { geo in
            // Half-folding the Duo turns on Tabletop by itself; the Stand button does it on demand.
            switch DuoPosture.of(settledSize ?? geo.size, stand: stand || DuoHinge.shared.halfFolded) {
            case .open:
                if duoFullScreen {
                    phoneLayout(geo, exitFullScreen: { duoFullScreen = false })
                } else {
                    DuoStadiumPlayer { duoFullScreen = true }
                }
            case .tabletop: DuoTabletopPlayer { stand = false }
            case .phone: phoneLayout(geo)
            }
        }
        // Which screen the player is on (cover or inner, and which way up) as the phone is folded.
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
            AppLog.write("player: screen \(Int(size.width))×\(Int(size.height)) pt, hinge half-folded: \(DuoHinge.shared.halfFolded)")
            settle(on: size)
        }
        .onDisappear { settleTask?.cancel() }
        .background(HingeWatcher())
        .devDuoFrame()
        .foregroundStyle(.white)
        .statusBarHidden(!showUI)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            poke()
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .onChange(of: player.isBehindLive) { poke() }
        .sheet(isPresented: $showList) { channelSheet }
        .animation(.easeOut(duration: 0.2), value: showUI)
    }

    /// `exitFullScreen`: shown on the open Duo, where this is the full-screen choice and Stadium is the way back.
    private func phoneLayout(_ geo: GeometryProxy, exitFullScreen: (() -> Void)? = nil) -> some View {
            ZStack {
                Color.black.ignoresSafeArea()
                if TVScreen.shared.connected {
                    OnTVPlacard().ignoresSafeArea()
                } else {
                    VideoSurface(player: player).ignoresSafeArea()
                }

                gestureLayer(width: geo.size.width, exitFullScreen: exitFullScreen)

                if player.state == .opening {
                    ZStack {
                        Color.black.opacity(player.isSwitching ? 0.9 : 0.3).ignoresSafeArea()
                        VStack(spacing: 16) {
                            if player.isSwitching, let ch = model.playing {
                                ChannelLogo(channel: ch, width: 96, height: 72).opacity(0.6)
                            }
                            ProgressView().controlSize(.large).tint(.white)
                            if player.reconnectAttempt > 0 { Text("Reconnecting…").foregroundStyle(.white.opacity(0.7)) }
                        }
                    }
                    .allowsHitTesting(false)
                }

                if case .failed(let message) = player.state { failure(message) }

                if let flash = skipFlash {
                    Text(flash.text)
                        .font(.system(size: 15, weight: .bold))
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.black.opacity(0.55), in: Capsule())
                        .frame(maxWidth: .infinity, alignment: flash.leading ? .leading : .trailing)
                        .padding(.horizontal, 40)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }

                controls(canStand: DuoPosture.canStand(geo.size), exitFullScreen: exitFullScreen)
                    .opacity(showUI ? 1 : 0)
                    .allowsHitTesting(showUI)

                if let notice = player.pipNotice {
                    Text(notice)
                        .font(.system(size: 13, weight: .medium))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 12))
                        .padding(.horizontal, 32)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .padding(.top, 70)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                }
            }
    }

    // MARK: Gestures

    /// Pinch out fills the screen with the picture (its edges cut off); pinch in fits it again, and on the open Duo a
    /// further pinch in goes back to the picture beside the live guide.
    private func gestureLayer(width: CGFloat, exitFullScreen: (() -> Void)?) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .ignoresSafeArea()
            .onTapGesture(count: 2, coordinateSpace: .local) { point in
                guard player.canRewind else { return }
                let back = point.x < width / 2
                player.seek(by: back ? -10 : 10)
                flash(back ? "−10 s" : "+10 s", leading: back)
            }
            .onTapGesture { showUI ? hide() : poke() }
            .gesture(DragGesture(minimumDistance: 40).onEnded { v in
                guard abs(v.translation.height) > abs(v.translation.width) * 1.5 else { return }
                model.zap(v.translation.height < 0 ? 1 : -1)
                poke()
            })
            .simultaneousGesture(MagnifyGesture().onEnded { v in
                if v.magnification > 1.15 {
                    withAnimation(.easeOut(duration: 0.25)) { player.fillsScreen = true }
                } else if v.magnification < 0.87 {
                    if player.fillsScreen {
                        withAnimation(.easeOut(duration: 0.25)) { player.fillsScreen = false }
                    } else {
                        exitFullScreen?()
                    }
                }
            })
    }

    // MARK: Controls

    private func controls(canStand: Bool, exitFullScreen: (() -> Void)?) -> some View {
        ZStack {
            LinearGradient(colors: [.black.opacity(0.7), .clear, .clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
                .allowsHitTesting(false)

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    roundButton("chevron.down", size: 17) { model.stopPlaying() }
                    if let ch = model.playing {
                        Text(ch.displayName).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    }
                    Spacer()
                    if canStand {
                        // Half-fold the Duo and stand it: picture up top, controls on the table half.
                        roundButton("rectangle.split.1x2", size: 16) { stand = true }
                            .accessibilityLabel("Stand mode")
                    }
                    if let exitFullScreen {
                        // Back to the picture on the left page and the live guide on the right.
                        roundButton("arrow.down.right.and.arrow.up.left", size: 16, action: exitFullScreen)
                            .accessibilityLabel("Exit full screen")
                    }
                    roundButton("pip.enter", size: 16) { model.enterPiP() }
                    roundButton("list.bullet", size: 16) { showList = true }
                    if let ch = model.playing {
                        roundButton(model.isFavorite(ch) ? "star.fill" : "star", size: 16) { model.toggleFavorite(ch) }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)

                Spacer()

                HStack(spacing: 36) {
                    if player.canRewind {
                        roundButton("gobackward.30", size: 24) { player.seek(by: -30) }
                    }
                    roundButton(player.state == .paused ? "play.fill" : "pause.fill", size: 34) { player.togglePause() }
                    if player.canRewind {
                        roundButton("goforward.30", size: 24) { player.seek(by: 30) }
                            .disabled(!player.isBehindLive)
                            .opacity(player.isBehindLive ? 1 : 0.35)
                    }
                }

                Spacer()

                VStack(alignment: .leading, spacing: 12) {
                    if let ch = model.playing { nowCard(ch) }
                    if let t = player.timeline {
                        RewindBar(timeline: t, live: !player.isBehindLive) { player.seek(to: $0); poke() }
                    }
                    PlayOnTVButton()
                        .frame(maxWidth: .infinity)
                        .padding(.top, 4)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            }
        }
    }

    private func nowCard(_ ch: Channel) -> some View {
        let sched = model.schedule(for: ch)
        return HStack(alignment: .center, spacing: 12) {
            ChannelLogo(channel: ch, width: 52, height: 39)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("\(ch.num)").font(.system(size: 12, weight: .bold, design: .monospaced))
                    if player.isBehindLive, let t = player.timeline {
                        BehindBadge(seconds: t.behind)
                        Button { player.goLive() } label: { Label("Go live", systemImage: "forward.end.fill") }
                            .buttonStyle(GlassPillStyle())
                    } else {
                        LiveBadge()
                    }
                    QualityBadge(quality: ch.quality)
                }
                Text(sched.current?.title ?? ch.displayName)
                    .font(.system(size: 19, weight: .bold))
                    .lineLimit(1)
                if let next = sched.upcoming.first {
                    Text("Next at \(next.start.clock) · \(next.title)")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.6))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            VStack(spacing: 6) {
                roundButton("chevron.up", size: 15) { model.zap(-1) }
                roundButton("chevron.down", size: 15) { model.zap(1) }
            }
        }
    }

    private func failure(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "antenna.radiowaves.left.and.right.slash").font(.system(size: 32)).foregroundStyle(.white.opacity(0.7))
            Text("Can't play this channel").font(.system(size: 18, weight: .semibold))
            Text("\(message) Try again, or swipe to another channel.")
                .foregroundStyle(.white.opacity(0.65))
                .multilineTextAlignment(.center)
            HStack {
                Button("Try again") { player.retry() }.buttonStyle(PillButtonStyle(prominent: true))
                Button("Next channel") { model.zap(1) }.buttonStyle(PillButtonStyle())
            }
        }
        .padding(24)
        .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 16))
        .padding(24)
    }

    private var channelSheet: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List(model.zapList) { ch in
                    Button {
                        model.play(ch, in: model.zapList)
                        showList = false
                    } label: { PhoneChannelRow(channel: ch) }
                        .buttonStyle(.plain)
                        .listRowBackground(ch.id == model.playing?.id ? Theme.surface3 : Theme.bg)
                        .id(ch.id)
                }
                .antennaList()
                .onAppear { if let id = model.playing?.id { proxy.scrollTo(id, anchor: .center) } }
            }
            .navigationTitle("Channels")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { showList = false } } }
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }

    private func roundButton(_ symbol: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button { action(); poke() } label: {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: size + 26, height: size + 26)
                .background(.black.opacity(0.35), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Helpers

    private func settle(on size: CGSize) {
        settleTask?.cancel()
        guard settledSize != nil else { settledSize = size; return }
        settleTask = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            settledSize = size
        }
    }

    private func poke() {
        showUI = true
        hideTask?.cancel()
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "AntennaDevKeepControls") { return }
        #endif
        hideTask = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, player.state != .paused, !showList else { return }
            showUI = false
        }
    }

    private func hide() {
        hideTask?.cancel()
        showUI = false
    }

    private func flash(_ text: String, leading: Bool) {
        withAnimation { skipFlash = (text, leading) }
        flashTask?.cancel()
        flashTask = Task {
            try? await Task.sleep(for: .seconds(0.8))
            guard !Task.isCancelled else { return }
            withAnimation { skipFlash = nil }
        }
    }
}

struct GlassPillStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 11.5, weight: .semibold))
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(.white.opacity(configuration.isPressed ? 0.25 : 0.15), in: Capsule())
    }
}
