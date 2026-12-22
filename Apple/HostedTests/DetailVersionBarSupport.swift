import UIKit
import SwiftUI

#if DEBUG
/// **Was die Werkzeugleiste zeigt** (B-908, Entscheid 2026-12-01): Der Fassungsknopf steht als runder Leistenknopf direkt
/// neben dem Stern. Die Leiste ist UIKit; jeder Knopf sitzt auf einer Glasfläche (`UIPlatformGlassInteractionView`).
/// Gezählt und vermessen werden diese Flächen im Fensterkoordinatensystem, von links nach rechts.
@MainActor enum DetailBar {
    /// Die Leistenknöpfe (`UIKitBarItemHost`) von links nach rechts. Die Leiste aktualisiert sich erst mit einem Layoutdurchgang;
    /// er wird hier ausgelöst, damit ein Zustandswechsel der Seite (das Deck trifft ein) in der Zählung ankommt.
    static func buttons(in window: UIWindow) -> [CGRect] {
        window.rootViewController?.view.setNeedsLayout()
        window.rootViewController?.view.layoutIfNeeded()
        window.layoutIfNeeded()
        guard let root = window.rootViewController?.view else { return [] }
        var frames: [CGRect] = []
        func walk(_ view: UIView) {
            if String(describing: type(of: view)).contains("BarItemHost") { frames.append(view.convert(view.bounds, to: window)) }
            view.subviews.forEach(walk)
        }
        walk(root)
        return frames.sorted { $0.minX < $1.minX }
    }

    /// Die Glasflächen der Leiste (Trefferflächen; das System garantiert mindestens 44 pt Höhe).
    static func glassHeights(in window: UIWindow) -> [CGFloat] {
        guard let root = window.rootViewController?.view else { return [] }
        var heights: [CGFloat] = []
        func walk(_ view: UIView) {
            if String(describing: type(of: view)).contains("GlassInteraction") { heights.append(view.bounds.height) }
            view.subviews.forEach(walk)
        }
        walk(root)
        return heights
    }
}

@MainActor extension DetailVersionWorld {
    /// Film: Herunterladen, Fassung, Stern — ohne Wahl nur die beiden anderen.
    func versionShown(_ hosted: DetailVersionHosted) -> Bool { DetailBar.buttons(in: hosted.window).count == 3 }
}

@MainActor extension SeriesVersionWorld {
    /// Serie: Fassung, Stern — ohne Wahl nur der Stern.
    func versionShown(_ hosted: SeriesHosted) -> Bool { DetailBar.buttons(in: hosted.window).count == 2 }
}
#endif
