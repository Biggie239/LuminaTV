import Foundation

/// Welche Staffel eine Serien-Detailansicht zeigen soll (B-608).
///
/// **Warum das eine eigene Funktion ist.** Die Detailansicht wird von SwiftUI über
/// `navigationDestination` WIEDERVERWENDET: Öffnet man nacheinander zwei Serien, ist es dieselbe
/// View-Instanz mit demselben `@State`. Blieb dort „Staffel 5" stehen, während die neue Serie nur
/// zwei Staffeln hat, zeigte die Liste den Staffel-Leerzustand — für den Nutzer sieht das aus wie
/// eine Serie ohne Folgen.
///
/// Das Zurücksetzen beim Laden allein reicht als Absicherung nicht: Es schützt genau den einen
/// bekannten Weg. Diese Funktion prüft die Auswahl stattdessen IMMER gegen den tatsächlich
/// vorhandenen Bestand — damit ist der Fehlzustand als Klasse unerreichbar, egal über welchen
/// Weg eine veraltete Auswahl entsteht.
public enum SeasonSelectionResolver {
    /// - Parameters:
    ///   - selected: aktuell gewählte Staffel (View-Zustand, kann veraltet sein)
    ///   - available: die Staffeln, die der GELADENE Bestand tatsächlich hergibt
    ///   - initial: bevorzugter Start (Weiterschauen-Vorauswahl, B-495)
    /// - Returns: das anzuzeigende Label, oder `nil` für die flache Folgenliste.
    public static func resolved(
        selected: String?, available: [String], initial: String?
    ) -> String? {
        // Ohne Staffel-Marker gibt es keine Auswahl — die Ansicht zeigt eine flache Folgenliste.
        guard !available.isEmpty else { return nil }
        // Eine gültige Auswahl bleibt bestehen; sonst würde jedes Neuladen den Nutzer
        // zurückwerfen, während er blättert.
        if let selected, available.contains(selected) { return selected }
        // Weiterschauen-Vorauswahl, aber nur wenn sie im aktuellen Bestand existiert.
        if let initial, available.contains(initial) { return initial }
        return available.first
    }
}
