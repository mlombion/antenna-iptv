import SwiftUI

/// Antenna's own volume: mute button and a slider to 200%. Past the 100% mark the bar turns orange, the
/// part where Antenna amplifies the sound; the Mac's own volume isn't touched.
struct VolumeControl: View {
    var width: CGFloat = 130
    /// Called on every change, so the player can keep its controls on screen.
    var onChange: () -> Void = {}
    @State private var dragging = false

    private var level: AudioLevel { AudioLevel.shared }

    var body: some View {
        let shown = level.isMuted ? 0 : level.volume
        HStack(spacing: 10) {
            Button { level.isMuted.toggle(); onChange() } label: {
                Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).frame(width: 32, height: 32)
                    .background(.white.opacity(0.14), in: Circle())
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain).help("Mute (M)")

            GeometryReader { g in
                let w = g.size.width
                let fraction = shown / AudioLevel.maximum
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22)).frame(height: 5)
                    // Up to 100%, then the boosted part in orange.
                    Capsule().fill(Color.white).frame(width: max(5, w * min(fraction, 0.5)), height: 5)
                    if fraction > 0.5 {
                        Rectangle().fill(Color.orange).frame(width: w * (fraction - 0.5), height: 5).offset(x: w * 0.5)
                    }
                    Rectangle().fill(.white.opacity(0.6)).frame(width: 2, height: 11).offset(x: w * 0.5 - 1)
                    Circle().fill(.white).frame(width: dragging ? 15 : 12, height: dragging ? 15 : 12)
                        .offset(x: max(0, min(w - 12, w * fraction - 6)))
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { v in
                        dragging = true
                        var value = min(1, max(0, v.location.x / w)) * AudioLevel.maximum
                        // A little pull at 100% so it's easy to land back on normal.
                        if abs(value - 1) < 0.04 { value = 1 }
                        level.volume = value
                        onChange()
                    }
                    .onEnded { _ in dragging = false })
            }
            .frame(width: width, height: 22)
            .help("Volume (− and +)")

            Text(level.label).font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(level.volume > 1 && !level.isMuted ? Color.orange : .white.opacity(0.75))
                .frame(width: 46, alignment: .leading)
        }
    }

    private var symbol: String {
        if level.isMuted || level.volume == 0 { return "speaker.slash.fill" }
        if level.volume > 1 { return "speaker.wave.3.fill" }
        return level.volume > 0.5 ? "speaker.wave.2.fill" : "speaker.wave.1.fill"
    }
}
