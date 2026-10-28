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
            view.addInteraction(UIHingeInteraction { _, update in
                DuoHinge.shared.update(halfFolded: update.hinge?.status == .partiallyOpen)
            })
        }
        #endif
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}
