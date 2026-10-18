import Foundation
import Observation

/// Antenna's own volume, shared by live TV and movies and kept between launches. It only changes Antenna's sound,
/// never the Mac's or iPhone's: above 100%, VLC amplifies quiet streams up to 200% (as Stremio and VLC do).
@MainActor @Observable
final class AudioLevel {
    static let shared = AudioLevel()
    /// 2 = 200%.
    static let maximum = 2.0

    /// 0…2; sliders keep it in range, `step` clamps.
    var volume: Double {
        didSet {
            UserDefaults.standard.set(volume, forKey: "volume")
            // Turning the volume up unmutes, as on the Mac itself.
            if volume > oldValue, isMuted { isMuted = false } else { notify() }
        }
    }
    var isMuted = false { didSet { notify() } }

    /// "150%", for the slider and the on-screen flash.
    var label: String { isMuted ? "Muted" : "\(Int((volume * 100).rounded()))%" }

    /// VLC's scale: 100 is the stream as it is, 200 twice as loud.
    var vlcVolume: Int32 { isMuted ? 0 : Int32((volume * 100).rounded()) }

    @ObservationIgnored private var listeners: [() -> Void] = []

    private init() {
        let saved = UserDefaults.standard.object(forKey: "volume") as? Double
        volume = min(Self.maximum, max(0, saved ?? 1))
    }

    /// Calls `apply` whenever the level changes (players push it to VLC).
    func observe(_ apply: @escaping () -> Void) { listeners.append(apply) }

    /// Up or down by 5% (keys, scroll wheel).
    func step(_ up: Bool) { volume = min(Self.maximum, max(0, ((volume + (up ? 0.05 : -0.05)) * 20).rounded() / 20)) }

    private func notify() { listeners.forEach { $0() } }
}
