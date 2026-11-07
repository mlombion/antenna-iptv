import AVFoundation
import Observation
import SwiftUI
import UIKit

/// An Apple TV (or AirPlay TV) the phone is mirroring to, used as a second screen: Antenna shows just the video on
/// it, full screen, while the phone keeps the controls. VLC goes on playing on the phone, so every channel and
/// movie works, whatever its format. Started by the person from Control Center → Screen Mirroring.
@MainActor @Observable
final class TVScreen {
    static let shared = TVScreen()
    /// The app's model, for the TV's scene (it connects outside the SwiftUI window).
    static var model: AppModel?

    private(set) var connected = false
    /// The AirPlay receiver's name ("Living Room"), when iOS says.
    private(set) var name: String?

    fileprivate func connect() {
        connected = true
        name = Self.airPlayName()
        AppLog.write("tv screen: connected (\(name ?? "unnamed"))")
    }

    fileprivate func disconnect() {
        connected = false
        AppLog.write("tv screen: disconnected")
    }

    private static func airPlayName() -> String? {
        AVAudioSession.sharedInstance().currentRoute.outputs.first { $0.portType == .airPlay }?.portName
    }
}

/// Hands iOS a scene of Antenna's own for a mirrored screen, instead of a copy of the phone's.
final class PhoneAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        guard session.role == .windowExternalDisplayNonInteractive else {
            return UISceneConfiguration(name: nil, sessionRole: session.role)   // SwiftUI's own window.
        }
        let config = UISceneConfiguration(name: "TV screen", sessionRole: session.role)
        config.delegateClass = TVSceneDelegate.self
        return config
    }
}

final class TVSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene, let model = TVScreen.model else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: TVScreenView().environment(model))
        window.isHidden = false
        self.window = window
        TVScreen.shared.connect()
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        window = nil
        TVScreen.shared.disconnect()
    }
}

/// What the TV shows: the movie or the channel playing, edge to edge; otherwise a quiet Antenna screen.
struct TVScreenView: View {
    @Environment(AppModel.self) private var model
    @State private var banner: Channel?
    @State private var bannerTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if model.movie != nil {
                VodSurface(player: model.vod).ignoresSafeArea()
            } else if let ch = model.playing {
                VideoSurface(player: model.player).ignoresSafeArea()
                if model.player.state == .opening {
                    VStack(spacing: 22) {
                        ChannelLogo(channel: ch, width: 160, height: 120).opacity(0.7)
                        ProgressView().controlSize(.large).tint(.white)
                    }
                }
                if let banner { channelBanner(banner).transition(.opacity) }
            } else {
                VStack(spacing: 18) {
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 64, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    (Text("Antenna ") + Text("IPTV").foregroundStyle(Theme.accent))
                        .font(.system(size: 48, weight: .bold))
                    Text("Pick a channel or a movie on your iPhone.")
                        .font(.system(size: 24))
                        .foregroundStyle(Theme.muted)
                }
            }
        }
        .foregroundStyle(.white)
        .preferredColorScheme(.dark)
        .animation(.easeOut(duration: 0.3), value: banner?.id)
        // A new channel: its name in a corner for a few seconds, as a TV does.
        .onChange(of: model.playing?.id, initial: true) { _, _ in
            banner = model.playing
            bannerTask?.cancel()
            bannerTask = Task {
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                banner = nil
            }
        }
    }

    private func channelBanner(_ ch: Channel) -> some View {
        HStack(spacing: 18) {
            ChannelLogo(channel: ch, width: 88, height: 66)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(ch.num)  \(ch.displayName)").font(.system(size: 30, weight: .bold))
                if let now = model.schedule(for: ch).current?.title {
                    Text(now).font(.system(size: 22)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 28).padding(.vertical, 20)
        .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 22))
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }
}

/// On the phone, where the video would be while it's on the TV.
struct OnTVPlacard: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "tv").font(.system(size: 34)).foregroundStyle(Theme.accent)
            Text("Playing on \(TVScreen.shared.name ?? "your TV")").font(.system(size: 16, weight: .semibold))
            Text("Stop Screen Mirroring in Control Center to watch here.")
                .font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.6)).multilineTextAlignment(.center)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .foregroundStyle(.white)
    }
}
