#if os(iOS)
import IPTVDesignSystem
import SwiftUI
import UIKit

/// **Waagerechtes Blättern auf der Bühne, ohne das Seiten-Scrollen zu blockieren** (B-915).
///
/// Dokumentierte UIKit-Ausnahme. Vorher lag eine SwiftUI-`DragGesture` per `.simultaneousGesture`
/// auf der Bühne. Stand die Seite still, nahm diese Geste dem Scroll-Container jeden Wisch, der
/// auf der Bühne begann — auch einen senkrechten. Nur eine schon laufende Seitenbewegung
/// setzte sich durch. Beleg im Simulator (iPhone Duo, iOS 27.2): ein senkrechter Wisch auf der
/// ruhenden Bühne bewegte die Seite nicht; mit abgeschalteter Geste scrollte derselbe Wisch.
///
/// SwiftUI bietet keinen Weg, eine Geste nur für eine Richtung **beginnen** zu lassen. UIKit
/// schon: `gestureRecognizerShouldBegin` lehnt jede nicht überwiegend waagerechte Bewegung ab,
/// und eine nie begonnene Geste kann den Scroll-Container nicht aufhalten. Die Entscheidung
/// selbst liegt prüfbar im Paket (`HeroPageNavigation.beginsHorizontalDrag`).
struct HeroHorizontalPanGesture: UIGestureRecognizerRepresentable {
    /// Waagerechter Wisch erkannt — der Auto-Wechsel pausiert.
    var onBegan: () -> Void
    /// Finger gehoben: Weg und vorhergesagte Endposition, wie bei SwiftUIs `DragGesture.Value`.
    var onEnded: (_ translation: CGSize, _ predictedEndTranslation: CGSize) -> Void
    /// Vom System abgebrochen (etwa durch einen Anruf) — kein Blättern, aber die Pause endet.
    var onCancelled: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began:
            onBegan()
        case .ended:
            let translation = CGSize(recognizer.translation(in: recognizer.view))
            onEnded(
                translation,
                HeroPageNavigation.predictedEndTranslation(
                    translation: translation,
                    velocity: CGSize(recognizer.velocity(in: recognizer.view))
                )
            )
        case .cancelled, .failed:
            onCancelled()
        default:
            break
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            return HeroPageNavigation.beginsHorizontalDrag(velocity: CGSize(pan.velocity(in: pan.view)))
        }

        /// Wie bisher `.simultaneousGesture`: Tipp auf die Bühne und Punkte bleiben unberührt.
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}

private extension CGSize {
    init(_ point: CGPoint) {
        self.init(width: point.x, height: point.y)
    }
}
#endif
