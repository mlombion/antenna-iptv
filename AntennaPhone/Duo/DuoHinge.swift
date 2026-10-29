import Observation
import SwiftUI
import UIKit

/// Whether the iPhone Duo is half-folded, as UIKit's hinge reports it (iOS 27.1 and later). Stays false on
/// phones without a hinge and on older systems, where the Stand button is the way into the Tabletop layout.
@MainActor @Observable
final class DuoHinge {
    static let shared = DuoHinge()
    private(set) var halfFolded = false

    fileprivate func update(halfFolded: Bool) {
        if self.halfFolded != halfFolded { self.halfFolded = halfFolded }
    }
}

/// Put behind a screen that cares about the fold: watches the hinge from inside the view hierarchy and keeps
/// `DuoHinge.shared` current.
struct HingeWatcher: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        #if compiler(>=6.4)   // Xcode 27 and later know the hinge.
        if #available(iOS 27.1, *) {
            var logged: (status: Int, degrees: Int)?
            view.addInteraction(UIHingeInteraction { _, update in
                DuoHinge.shared.update(halfFolded: update.hinge?.status == .partiallyOpen)
                // For working out postures such as the tent: the status, and the angle in 15° steps.
                if let hinge = update.hinge {
                    let now = (hinge.status.rawValue, Int((hinge.angle * 180 / .pi / 15).rounded()) * 15)
                    if logged.map({ $0 != now }) ?? true {
                        logged = now
                        AppLog.write("hinge: status \(now.0) (1 closed, 2 partly open, 3 open), about \(now.1)°")
                    }
                }
            })
        }
        #endif
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}
