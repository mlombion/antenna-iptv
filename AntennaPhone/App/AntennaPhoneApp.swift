import AVFoundation
import SwiftUI

@main
struct AntennaPhoneApp: App {
    @UIApplicationDelegateAdaptor(PhoneAppDelegate.self) private var appDelegate
    @State private var model: AppModel

    init() {
        let model = AppModel()
        _model = State(initialValue: model)
        // A mirrored TV gets a scene of its own, outside this window; it shows what this model is playing.
        TVScreen.model = model
        // Channel logos are fetched through AsyncImage, which uses the shared cache.
        URLCache.shared = URLCache(memoryCapacity: 48 << 20, diskCapacity: 256 << 20)
        // Play sound with the silent switch on, and keep it going when the phone locks.
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
    }

    var body: some Scene {
        WindowGroup {
            PhoneRootView()
                .environment(model)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
                .task {
                    if model.pipPresenter == nil {
                        model.pipPresenter = PhonePiPPresenter(model: model)
                        model.player.onPiP = { [weak model] event in model?.handleSystemPiP(event) }
                        model.vod.onPiP = { [weak model] event in model?.handleMoviePiP(event) }
                    }
                    await model.start()
                }
        }
    }
}

/// Starts and stops the system picture-in-picture window; the window itself appears asynchronously.
@MainActor
final class PhonePiPPresenter: PiPPresenting, MoviePiPPresenting {
    private unowned let model: AppModel
    init(model: AppModel) { self.model = model }

    var movieActivatesImmediately: Bool { false }
    func showMovie() { model.vod.startPictureInPicture() }
    func hideMovie() { model.vod.stopPictureInPicture() }

    var activatesImmediately: Bool { false }
    func show() { model.player.startPictureInPicture() }
    func hide() { model.player.stopPictureInPicture() }
    func updateAspectRatio(_ size: CGSize) {}
    func bringAppForward() {}
}

/// Hosts the shared VLC video view inside SwiftUI.
///
/// The video goes to the surface that most recently came on screen. While SwiftUI swaps one layout for another
/// (rotating, folding, full screen) two surfaces are briefly alive, and which was made last says nothing about
/// which is showing. VLC must draw into a view that's on screen, or it plays sound over a black picture.
struct VideoSurface: UIViewRepresentable {
    let player: PlayerController

    func makeUIView(context: Context) -> VideoSurfaceHost {
        let host = VideoSurfaceHost()
        host.backgroundColor = .black
        host.clipsToBounds = true
        host.video = player.videoView
        return host
    }

    func updateUIView(_ host: VideoSurfaceHost, context: Context) {
        host.video = player.videoView
        // Until the picture's size is known, fill as if it were 16:9, the usual shape.
        host.fill = player.fillsScreen ? (player.videoSize == .zero ? CGSize(width: 16, height: 9) : player.videoSize) : nil
        // Claim the video if it was left in a surface that's gone from the screen.
        if host.window != nil, player.videoView.window == nil { host.attach() }
    }
}

final class VideoSurfaceHost: UIView {
    weak var video: UIView?
    /// The picture's size when it should fill this surface edge to edge; nil fits it whole.
    var fill: CGSize? {
        didSet { if fill != oldValue { setNeedsLayout() } }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { attach() }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let v = video, v.superview === self { v.frame = videoFrame }
    }

    func attach() {
        guard let v = video, v.superview !== self else { return }
        v.removeFromSuperview()
        v.autoresizingMask = []
        v.frame = videoFrame
        addSubview(v)
    }

    /// VLC fits the picture inside the video view. To fill, give the view the picture's shape, just big enough to
    /// cover this surface, centred; the parts outside are clipped away.
    private var videoFrame: CGRect {
        guard let fill, fill.width > 0, fill.height > 0, bounds.width > 0, bounds.height > 0 else { return bounds }
        let scale = max(bounds.width / fill.width, bounds.height / fill.height)
        let size = CGSize(width: fill.width * scale, height: fill.height * scale)
        return CGRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2, width: size.width, height: size.height)
    }
}
