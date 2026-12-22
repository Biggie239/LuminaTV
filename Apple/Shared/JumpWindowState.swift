import SwiftUI
import IPTVDesignSystem

/// Fenster- und Sichtbarkeits-Zustand der A–Z-Sprungleiste — plattformneutral.
///
/// **Warum diese Datei geteilt liegt (B-745).** Bis hierher wohnten diese Typen in
/// `Apple/tvOS/TVAlphabetJumpRail.swift` und trugen ein `TV`-Präfix. Inhaltlich ist daran nichts
/// tvOS-spezifisch: Es geht um „welchen Ausschnitt einer sortierten Liste habe ich geladen, und wo
/// steht der Nutzer darin". Die iOS-Sprungleiste braucht dieselbe Buchhaltung. Nur die *Leiste
/// selbst* bleibt getrennt — Fokusbedienung auf der Apple TV und Fingerbedienung auf dem iPhone
/// sind zwei verschiedene Oberflächen.
///
/// Verhalten unverändert: reine Verschiebung samt Umbenennung, keine Feldänderung.
struct JumpWindowState: Sendable {
    /// Absolute Position der ersten geladenen Zeile in der vollen sortierten Liste — `0` ohne
    /// Sprung.
    var baseOffset = 0
    var isLoadingPrevious = false
    var letters: [AlphabetJumpIndex.Letter] = []
    /// Letztes (Sortierung, Import-Stand), für das `letters` gebaut wurde.
    var lastBuildKey = ""
}

/// Welche Zeilen gerade auf dem Schirm sind — bewusst eine EIGENE `@Observable`-Klasse statt eines
/// weiteren Felds in `JumpWindowState`.
///
/// **Der Grund ist Renderaufwand**: Dieses Feld ändert sich bei
/// jedem Erscheinen und Verschwinden einer Karte — also sehr häufig, ein Ereignis pro Karte, die
/// die sichtbare Kante quert. Läge es im `@State`-Bündel, würde jede Mutation den GESAMTEN
/// Screen-Body neu auswerten lassen, weil `@State`-Structs nicht feldweise vergleichen. So bleibt
/// die Mutation auf die Leiste beschränkt, die den Wert tatsächlich liest.
///
/// `JumpWindowState` ändert sich dagegen nur bei seltenen Ereignissen (Sprung, Rückwärts-Nachladen,
/// Neuaufbau nach Import) — dort ist die Bündelung unproblematisch.
@MainActor @Observable
final class JumpVisibilityTracker {
    var visibleAbsoluteOffsets: Set<Int> = []
}

extension View {
    /// Die zwei Karten-Haken der Sprungleiste, gebündelt: Rückwärts-Nachladen am oberen Rand und
    /// Sichtbarkeits-Meldung. Generisch über rohe `Int`-Positionen statt über die konkreten
    /// Zeilentypen der beiden Raster — hält diese Datei von beiden unabhängig.
    ///
    /// **Der Auslöser oben ist der Zwilling des bestehenden Nachlade-Auslösers an der LETZTEN
    /// Karte** und beruht auf derselben Annahme: Eine Karte, die entsteht, ist nah am sichtbaren
    /// Bereich. Das trägt nur, solange der obere Rand des geladenen Fensters nicht zugleich die
    /// Stelle ist, die der Nutzer ansieht — genau daran scheiterte es vor B-724, als ein Sprung
    /// das Fenster am Ziel beginnen ließ. Seitdem reicht das Fenster eine Seite darüber hinaus
    /// (`JumpWindowPlan`), und die Bedeutung stimmt wieder.
    @ViewBuilder
    func jumpCardHooks(
        localIndex: Int,
        absoluteOffset: Int,
        visibilityTracker: JumpVisibilityTracker,
        loadPrevious: @escaping () async -> Void
    ) -> some View {
        self
            .task {
                guard localIndex == 0 else { return }
                await loadPrevious()
            }
            .onAppear { visibilityTracker.visibleAbsoluteOffsets.insert(absoluteOffset) }
            .onDisappear { visibilityTracker.visibleAbsoluteOffsets.remove(absoluteOffset) }
    }
}
