import Foundation

/// Ein Abschnitt der Bühne mit seinen Einträgen — B-747 PR 3.
public struct TopShelfStageSection: Sendable, Equatable {
    public let section: TopShelfStageEntry.Section
    /// Nie leer: Ein leerer Abschnitt entsteht gar nicht erst.
    public let entries: [TopShelfStageEntry]
}

/// Datei → Abschnitte. Die eine Entscheidung, die die Erweiterung trifft — und deshalb hier
/// im Paket statt dort.
///
/// **Warum das hier liegt.** Die Erweiterung ist ein eigener Prozess, der nur mit tvOS-SDK
/// gebaut wird; ein Test käme dort nie über „läuft" hinaus. Diese Funktion ist plattformneutral
/// und wird im Paket geprüft. Was in der Erweiterung übrig bleibt, ist das Umfüllen in
/// `TVServices`-Objekte — Zuweisungen ohne Verzweigung.
public enum TopShelfStagePresentation: Sendable {
    /// Die Abschnitte in Anzeigereihenfolge, leere weggelassen.
    ///
    /// Ein leeres Ergebnis heißt „kein Inhalt": Die Erweiterung liefert dann `nil` und das
    /// System zeigt das statische Bühnenbild. Eine Bühne mit einem leeren Abschnittstitel
    /// darunter wäre die schlechtere Antwort.
    ///
    /// Über `allCases` statt über eine hier wiederholte Liste: Käme ein dritter Abschnitt
    /// hinzu, fiele er sonst still heraus.
    ///
    /// **Einträge ohne vorhandene Bilddatei fallen weg** (B-868): „Caches geleert" oder ein
    /// einzelnes fehlendes Bild ist ein Laufzeitzustand, kein Formatfehler — die Datei bleibt
    /// gültig, nur diese Kachel fehlt. Sind alle weg, bleibt das Ergebnis leer und die Erweiterung
    /// liefert `nil`. Die Existenzprüfung kommt von außen (`imageExists`), damit dieses Modul
    /// plattformneutral und ohne Dateisystem prüfbar bleibt.
    public static func sections(
        from file: TopShelfStageFile,
        imageExists: (TopShelfImageFile) -> Bool
    ) -> [TopShelfStageSection] {
        return TopShelfStageEntry.Section.allCases.compactMap { abschnitt in
            let eintraege = file.entries(in: abschnitt).filter { imageExists($0.imageFile) }
            guard !eintraege.isEmpty else { return nil }
            return TopShelfStageSection(section: abschnitt, entries: eintraege)
        }
    }
}
