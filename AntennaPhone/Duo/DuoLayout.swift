import SwiftUI

/// How the screen is shaped right now: an ordinary phone screen, the iPhone Duo open flat (two pages side by
/// side, the fold down the middle), or the Duo standing half-folded (picture on the top half, controls on the
/// bottom half). Worked out from the size the app is given, so the same build fits every iPhone.
enum DuoPosture: Equatable {
    case phone, open, tabletop

    /// `stand`: the person asked for the tabletop layout (until iOS reports the fold itself).
    static func of(_ size: CGSize, stand: Bool = false) -> DuoPosture {
        #if DEBUG
        // Test runs: -AntennaDevDuo open|tabletop|phone
        switch UserDefaults.standard.string(forKey: "AntennaDevDuo") {
        case "open": return .open
        case "tabletop": return .tabletop
        case "phone": return .phone
        default: break
        }
        #endif
        // The Duo's inner screen is 890 × 626 points open. A phone held sideways is far wider than tall.
        if size.width >= 760, size.height >= 520, size.width / size.height < 1.8 { return .open }
        if stand, canStand(size) { return .tabletop }
        return .phone
    }

    /// The inner screen held with the fold across it (626 × 890 points): the only shape that can stand half-folded.
    static func canStand(_ size: CGSize) -> Bool {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "AntennaDevDuo") == "tabletop" { return true }
        #endif
        return size.height >= 760 && size.height > size.width && size.width >= 560
    }
}

extension View {
    /// Keeps `open` true while this view has the open Duo's shape, judged without the keyboard. On the open Duo the
    /// keyboard takes about half the height; judged with it, a two-page screen flipped to one column the moment a
    /// field was tapped, rebuilding the field (keyboard gone) and its navigation (back to the start).
    func readDuoOpen(_ open: Binding<Bool>) -> some View {
        background(
            GeometryReader { geo in
                Color.clear
                    .onAppear { open.wrappedValue = DuoPosture.of(geo.size) == .open }
                    .onChange(of: geo.size) { _, size in open.wrappedValue = DuoPosture.of(size) == .open }
            }
            .ignoresSafeArea(.keyboard)
        )
    }
}

/// Two pages either side of the fold. Each page keeps its content clear of the fold itself.
struct TwoPages<Left: View, Right: View>: View {
    @ViewBuilder var left: Left
    @ViewBuilder var right: Right

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                left.frame(width: geo.size.width / 2)
                right.frame(width: geo.size.width / 2)
            }
        }
    }
}

extension EdgeInsets {
    /// Padding for the page left of the fold (more room on the fold side), and for the page right of it.
    static let leftPage = EdgeInsets(top: 12, leading: 18, bottom: 14, trailing: 24)
    static let rightPage = EdgeInsets(top: 12, leading: 24, bottom: 14, trailing: 18)
}

extension View {
    /// Test runs on a big iPad simulator: -AntennaDevDuoFrame 890x626 (open) or 626x890 (standing) shows the
    /// screen at the iPhone Duo's exact size. Does nothing in release builds.
    @ViewBuilder func devDuoFrame() -> some View {
        #if DEBUG
        if let spec = UserDefaults.standard.string(forKey: "AntennaDevDuoFrame"),
           case let parts = spec.split(separator: "x").compactMap({ Double($0) }), parts.count == 2 {
            self.frame(width: parts[0], height: parts[1])
                .clipShape(RoundedRectangle(cornerRadius: 28))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(white: 0.22).ignoresSafeArea())
        } else {
            self
        }
        #else
        self
        #endif
    }
}

/// The right page of Movies & Series before anything is picked.
struct DuoPickATitle: View {
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "film.stack").font(.system(size: 36)).foregroundStyle(Theme.faint)
            Text("Pick a movie or series").font(.system(size: 17, weight: .semibold))
            Text("It opens on this page, with its episodes and sources, while the left page keeps your place.")
                .font(.system(size: 13.5)).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center).frame(maxWidth: 300)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
    }
}
