import Foundation
#if os(iOS)
import UIKit
#endif

/// Verhindert, dass der Bildschirm während eines laufenden Imports einschläft (B-414,
/// Gerätetest): eine 138k-Playlist kann minutenlang laufen — schläft das Display währenddessen
/// ein (App geht in den Hintergrund/kooperatives Suspend), pausiert der Import bis zum nächsten
/// Vordergrund-Wechsel, was auf dem Gerät wie ein Hänger wirkt.
///
/// **UIKit-Ausnahme (User-Entscheid 2026-07-09):** `UIApplication.isIdleTimerDisabled` ist der
/// EINZIGE API-Weg dafür — es gibt kein SwiftUI-natives Äquivalent. Deshalb hier bewusst und
/// GEKAPSELT ein `#if os(iOS)` + `import UIKit`, obwohl das Projekt sonst kein UIKit einsetzt
/// (Projektregel „kein UIKit“). Die Ausnahme bleibt auf genau diese eine Zeile
/// beschränkt — kein UIKit-Import/-Typ sonst irgendwo im Produktionscode. `tvOS` kennt kein
/// vergleichbares Display-Lock-Konzept (Apple TV schläft nicht während aktiver Wiedergabe/
/// Nutzung ein) — dort ist `setDisabled` ein reines No-Op.
enum IdleTimerGuard {
    /// `true` deaktiviert den Idle-Timer (Display bleibt an), `false` stellt das System-Standard-
    /// verhalten wieder her. MUSS bei JEDEM Verlassen des Import-Overlays mit `false` aufgerufen
    /// werden — Erfolg, Fehler, Abbruch UND Schließen laufen in `ImportFlowController` alle über
    /// denselben `isPresented`-Zustand, an den dieser Aufruf gebunden ist (siehe `AppRootView`),
    /// damit der Timer nie versehentlich dauerhaft deaktiviert bleibt.
    @MainActor
    static func setDisabled(_ disabled: Bool) {
        #if os(iOS)
        UIApplication.shared.isIdleTimerDisabled = disabled
        #endif
    }
}
