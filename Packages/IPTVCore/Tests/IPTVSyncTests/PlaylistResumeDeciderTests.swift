import Testing
import Foundation
@testable import IPTVSync

/// Die Entscheidung über eine Wiederaufnahme (B-744 PR 3).
///
/// **Geprüft wird die Reihenfolge, nicht nur das Ergebnis.** Der Fehler war nicht, dass falsch
/// entschieden wurde — sondern dass die Einmal-Klinke verbraucht war, bevor die Daten da waren.
@Suite("PlaylistResumeDecider")
struct PlaylistResumeDeciderTests {
    private let quelle = UUID()

    /// **Der gemeldete Fehler.** Beim ersten Rendern ist die Quellenabfrage noch leer; die
    /// Wiederaufnahme muss den späteren Lauf mit geladenen Quellen trotzdem noch bekommen.
    @Test("Ein leerer erster Aufruf verbraucht die Klinke nicht")
    func leererAufrufVerbrauchtNicht() {
        let entscheider = PlaylistResumeDecider()

        #expect(entscheider.sourcesToResume(livingSourceIDs: [], stagedSourceIDs: [quelle]) == nil)

        // Derselbe Prozess, Quellen jetzt geladen — der Start muss noch möglich sein.
        #expect(
            entscheider.sourcesToResume(livingSourceIDs: [quelle], stagedSourceIDs: [quelle]) == [quelle]
        )
    }

    /// Auch der umgekehrte Fall darf die Klinke nicht kosten: Quellen da, aber nichts abgelegt.
    /// Sonst schaltete ein Start ohne offenen Import die spätere Wiederaufnahme ab.
    @Test("Ohne abgelegte Datei bleibt die Klinke unberührt")
    func ohneDateiVerbrauchtNicht() {
        let entscheider = PlaylistResumeDecider()

        #expect(entscheider.sourcesToResume(livingSourceIDs: [quelle], stagedSourceIDs: []) == nil)
        #expect(
            entscheider.sourcesToResume(livingSourceIDs: [quelle], stagedSourceIDs: [quelle]) == [quelle]
        )
    }

    /// Eine Quelle ohne Datei und eine Datei ohne Quelle ergeben zusammen keinen Kandidaten.
    @Test("Ohne Überschneidung gibt es nichts fortzusetzen")
    func ohneUeberschneidung() {
        let entscheider = PlaylistResumeDecider()

        #expect(
            entscheider.sourcesToResume(livingSourceIDs: [quelle], stagedSourceIDs: [UUID()]) == nil
        )
    }

    /// **Wofür die Klinke da ist:** Zwei iPad-Fenster fragen unabhängig voneinander, und nur eines
    /// darf starten — sonst überträge dieselbe Quelle zweimal.
    @Test("Genau ein Aufrufer bekommt den Start")
    func genauEinStart() {
        let entscheider = PlaylistResumeDecider()

        #expect(
            entscheider.sourcesToResume(livingSourceIDs: [quelle], stagedSourceIDs: [quelle]) == [quelle]
        )
        #expect(
            entscheider.sourcesToResume(livingSourceIDs: [quelle], stagedSourceIDs: [quelle]) == nil
        )
    }

    /// **Der zweite gemeldete Ablauf**: Die Quellen sind
    /// längst geladen, es liegt noch keine Datei — und erst danach legt die Delegate-Reihe sie ab.
    /// Genau ein Start, und er darf nicht schon vorher verbraucht worden sein.
    @Test("Quellen geladen, Datei kommt später — genau ein Start")
    func dateiKommtSpaeter() {
        let entscheider = PlaylistResumeDecider()

        // Erster Lauf: Quellen da, Ablage noch leer.
        #expect(entscheider.sourcesToResume(livingSourceIDs: [quelle], stagedSourceIDs: []) == nil)

        // Die Hintergrund-Sitzung legt ab; der Beobachter löst einen zweiten Lauf aus.
        #expect(
            entscheider.sourcesToResume(livingSourceIDs: [quelle], stagedSourceIDs: [quelle]) == [quelle]
        )

        // Und nur einen: Ein dritter Lauf startet nichts mehr.
        #expect(
            entscheider.sourcesToResume(livingSourceIDs: [quelle], stagedSourceIDs: [quelle]) == nil
        )
    }

    /// Die Reihenfolge der Anzeige bleibt erhalten — die Warteschlange arbeitet sie so ab.
    @Test("Mehrere Kandidaten behalten die Reihenfolge der Quellen")
    func reihenfolgeBleibt() {
        let entscheider = PlaylistResumeDecider()
        let erste = UUID()
        let zweite = UUID()
        let ohneDatei = UUID()

        let ergebnis = entscheider.sourcesToResume(
            livingSourceIDs: [erste, ohneDatei, zweite], stagedSourceIDs: [zweite, erste]
        )

        #expect(ergebnis == [erste, zweite])
    }
}
