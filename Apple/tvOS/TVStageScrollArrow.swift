import SwiftUI
import IPTVDesignSystem

/// **Pfeil „darunter geht es weiter"** am Fuß einer tvOS-Bühne — EIN Baustein für die
/// Startseiten-Bühne (B-839, `TVHomeStageChrome`) und die Detailbühnen (B-841,
/// `TVDetailStageChrome`). Vorher standen Symbolgröße, Schwelle, Farbe und Einblendung doppelt.
///
/// Ein kleiner, ruhiger `chevron.down` (Rolle Zeilentitel), waagerecht mittig, im Abstand der Knopfreihe zum Bühnenfuß
/// (`DetailHeaderLayout.tvCaptionBottomInset`). Kein Leuchten, keine Kapsel, keine Dauerbewegung.
/// Blendet weich aus, sobald die Seite gescrollt ist; bei „Bewegung reduzieren" ohne Animation.
/// Dekorativ, deshalb für VoiceOver unsichtbar und ohne Trefferfläche.
///
/// Die Messung („ist die Bühne noch oben?") bleibt beim Aufrufer: Die Startseite liest sie nur für
/// den Pfeil, die Detailbühne braucht dasselbe Signal zusätzlich für das Zurückscrollen.
struct TVStageScrollArrow: View {
    /// Ab dieser Scrolltiefe (pt) gilt die Bühne als verlassen und der Pfeil verschwindet.
    nonisolated static let hideThreshold: CGFloat = Spacing.s24

    /// Soll der Pfeil gezeigt werden (Inhalt folgt UND die Seite steht oben)?
    let isVisible: Bool
    /// Die Animation hängt am Wechsel der Seitenposition, nicht am Gesamtzustand.
    let isAtTop: Bool

    /// Steht die Bühne (Oberkante bei `minY` im Koordinatenraum der ScrollView) noch oben?
    nonisolated static func isAtTop(minY: CGFloat) -> Bool {
        minY > -hideThreshold
    }

    var body: some View {
        StageScrollArrow(isVisible: isVisible, isAtTop: isAtTop, bottomInset: DetailHeaderLayout.tvCaptionBottomInset)
    }
}

/// **Scroll-Anker einer tvOS-Bühne** (B-862, aus `TVDetailStageChrome` extrahiert, B-841): Hält die
/// Bühne ganz oben, solange der Fokus in ihr liegt, und holt sie zurück, wenn der Fokus aus den
/// Reihen darunter zurückkehrt. Geteilt von den Detailbühnen und der Startseiten-Bühne.
///
/// - **Sofort-Sprung:** tvOS rückt die Seite um rund 150 pt hoch, sobald ein Knopf am Bühnenfuß den
///   Fokus bekommt (Geräteabnahme 2026-10-31). Der Fokus meldet sich vor der Bewegung, deshalb
///   trifft das den Schritt nach unten nicht: Dort hat er die Bühne schon verlassen. Ohne
///   Animation bricht das tvOS-Scrollen im ersten Bild ab.
/// - **Animierte Rückkehr:** Wechselt der Fokus von draußen in die Bühne und steht die Seite nicht
///   oben, scrollt sie weich nach oben (bei „Bewegung reduzieren" ohne Animation).
/// - `startsBelowStage`: Die Seite springt beim Öffnen absichtlich unter die Bühne (B-495); die
///   Rückholung greift erst, nachdem der Fokus die Bühne einmal verlassen hat.
///
/// Misst `minY` der Bühne im Koordinatenraum der umgebenden ScrollView und gibt „steht oben" über
/// `isAtTop` weiter (für den Pfeil) — EINE Messung für beides. Bewusst ohne `if`-Zweig um den
/// Inhalt. Muss innerhalb einer `ScrollView` stehen. Die Entscheidungen liegen in
/// `TVStageScrollDecision` (getestet).
struct TVStageScrollAnchor: ViewModifier {
    let hasFocus: Bool
    var startsBelowStage = false
    let anchorID: String
    @Binding var isAtTop: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isReturningToTop = false
    @State private var hasLeftStage = false

    private var keepsStageAtTop: Bool {
        TVStageScrollDecision.keepsStageAtTop(startsBelowStage: startsBelowStage, hasLeftStage: hasLeftStage)
    }

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .id(anchorID)
                .onGeometryChange(for: CGFloat.self) { geometry in
                    geometry.frame(in: .scrollView).minY
                } action: { minY in
                    isAtTop = TVStageScrollArrow.isAtTop(minY: minY)
                    guard !TVStageScrollDecision.isBackAtTop(minY: minY) else {
                        isReturningToTop = false
                        return
                    }
                    guard TVStageScrollDecision.shouldSnapInstantly(
                        minY: minY, hasFocus: hasFocus,
                        isReturningToTop: isReturningToTop, keepsStageAtTop: keepsStageAtTop
                    ) else { return }
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        proxy.scrollTo(anchorID, anchor: .top)
                    }
                }
                .onChange(of: hasFocus) { _, containsFocus in
                    guard containsFocus else {
                        hasLeftStage = true
                        isReturningToTop = false
                        return
                    }
                    guard TVStageScrollDecision.shouldScrollBackAnimated(
                        isAtTop: isAtTop, keepsStageAtTop: keepsStageAtTop
                    ) else { return }
                    isReturningToTop = true
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.4)) {
                        proxy.scrollTo(anchorID, anchor: .top)
                    }
                }
        }
    }
}
