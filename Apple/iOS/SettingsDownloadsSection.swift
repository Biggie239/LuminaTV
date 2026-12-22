import IPTVDesignSystem
import IPTVSync
import SwiftUI
import IPTVDownloads

/// Der dauerhafte Wunsch der Nutzerin, gerätelokal (B-624, PR 5; Zuschnitt B-656).
///
/// Der Schalter ist ein **Verzicht auf eine Rückfrage, keine neue Fähigkeit** — die App tut mit
/// ihm nichts, was sie ohne ihn nicht auch täte, sie fragt nur nicht mehr. Voreingestellt ist er
/// aus: Eine Entscheidung, die Geld kosten kann, darf nicht durch einen Standardwert getroffen
/// werden.
///
/// Der zweite Schlüssel — `downloads.suppressesSizeWarning` — ist mit B-656 ersatzlos entfallen.
/// Ein zurückgelassener Wert schadet nicht: Niemand liest ihn mehr, und ein Aufräum-Durchlauf
/// beim Start wäre Code, der genau einmal etwas täte und danach für immer nichts.
enum DownloadPreferenceKeys {
    static let alwaysAllowsCellular = "downloads.alwaysAllowsCellular"
}

/// „Downloads"-Sektion der iOS-Einstellungen.
///
/// Eine eigene Sektion statt eines Anbaus an „Wiedergabe": Dieser Schalter steuert, wofür
/// Datenvolumen fließt — das ist eine andere Frage als „wie wird abgespielt".
///
/// **Hier sitzt seit B-656 die einzige Kostenentscheidung der App.** Vorher wurde sie bei jedem
/// Titel neu gestellt; nach dem dritten Dialog ist sie keine Entscheidung mehr, sondern ein
/// Reflex. Deshalb steht die Warnung genau einmal — beim Einschalten — und wird dort ausdrücklich
/// bestätigt.
struct SettingsDownloadsSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(DownloadPreferenceKeys.alwaysAllowsCellular) private var alwaysAllowsCellular = false
    /// Der Schalter steht sichtbar auf „an", die Freigabe ist aber noch nicht erteilt.
    @State private var isConfirmingCellular = false

    var body: some View {
        Section("Downloads") {
            // **Der Schalter schreibt nicht selbst**. Hinge er direkt am gespeicherten
            // Wert, wäre die Freigabe in dem Moment erteilt, in dem der Finger den Schalter
            // umlegt — die Rückfrage käme danach und könnte sie nur noch zurücknehmen. Stürbe die
            // App mit offenem Dialog, startete sie mit erlaubtem Mobilfunk, den nie jemand
            // bestätigt hat. Bei einer Kostenentscheidung ist das der falsche Weg herum.
            //
            // Deshalb ist die sichtbare Stellung abgeleitet und der gespeicherte Wert die einzige
            // Wahrheit: Er wird ausschließlich aus „Erlauben" heraus gesetzt.
            Toggle("Mobilfunk und Hotspots erlauben", isOn: Binding(
                get: { alwaysAllowsCellular || isConfirmingCellular },
                set: { isOn in
                    // Nur das Einschalten wird bestätigt. Ausschalten kostet nichts und wirkt
                    // deshalb sofort — eine Warnung davor wäre reine Reibung.
                    guard isOn else {
                        isConfirmingCellular = false
                        alwaysAllowsCellular = false
                        return
                    }
                    isConfirmingCellular = true
                }
            ))
                .accessibilityHint(Text("Downloads dürfen dann auch über Mobilfunk und persönliche Hotspots starten und Datenvolumen verbrauchen."))
            // Der Preis steht unter dem Schalter, nicht nur in einem Dialog: Wer die Sektion nur
            // liest, soll ihn sehen, ohne etwas anzufassen.
            Text("Ohne diese Freigabe warten Downloads in Mobilfunknetzen und persönlichen Hotspots auf eine unbeschränkte Verbindung.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
        .alert("Mobilfunk und Hotspots erlauben?", isPresented: $isConfirmingCellular) {
            // **Abbrechen muss nichts zurücknehmen** (Nutzerentscheid zu B-656): Es wurde nie
            // etwas gespeichert. Das Schließen des Dialogs senkt `isConfirmingCellular`, und die
            // sichtbare Stellung fällt damit auf den gespeicherten Wert zurück — also auf „aus".
            Button("Abbrechen", role: .cancel) {}
            Button("Erlauben") {
                // Hier und nur hier wird die Freigabe erteilt.
                alwaysAllowsCellular = true
                // Wartende und auf der WLAN-Sitzung geparkte Downloads sollen sofort loslaufen —
                // sonst wirkte der Schalter kaputt, weil sichtbar nichts geschieht
                // (Nutzerentscheid 2026-08-05).
                Task { await DownloadService.shared.allowCellularForWaitingDownloads() }
            }
        } message: {
            Text("Downloads dürfen dann auch über Mobilfunk und persönliche Hotspots starten und Datenvolumen verbrauchen — auch bei großen Titeln.")
        }
    }
}

extension DownloadStartPreferences {
    /// Der gespeicherte Wunsch — an genau einer Stelle gelesen, damit Dialog und Einstellung
    /// nicht auseinanderlaufen können.
    static func stored(in defaults: UserDefaults = .standard) -> DownloadStartPreferences {
        DownloadStartPreferences(
            alwaysAllowsCellular: defaults.bool(forKey: DownloadPreferenceKeys.alwaysAllowsCellular)
        )
    }
}
