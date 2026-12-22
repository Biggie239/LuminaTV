import Foundation

/// **Mehrere Poster gleichzeitig anfragen, aber nie mehr als die Drossel bedienen kann** (B-775).
///
/// Der Rail-Aufbau holte seine Plakate bis hierher in einer schlichten Schleife: ein `await` je
/// Karte, das nächste erst danach. Damit belegte er **einen** der sechs Plätze, die
/// `CardArtworkLoader` seit B-714 anbietet — die übrigen fünf standen leer. Die Entdecken-Reihen
/// stehen am Ende dieser Schlange und waren deshalb zuletzt dran.
///
/// **Warum ein Fenster und nicht einfach alles auf einmal.** Der Lader lässt sechs Anfragen
/// gleichzeitig zu und stellt den Rest in eine Warteschlange. Alle Karten einer Startseite auf
/// einmal loszuschicken erzeugte also nur Hunderte wartender Aufgaben, die dieselbe Drossel
/// abarbeitet — mit dem Unterschied, dass ein Abbruch dann Hunderte statt sechs betrifft.
///
/// **Das Fenster bleibt voll, egal wer zuerst antwortet.** Ein Nachrücker startet, sobald
/// *irgendein* Auftrag fertig ist, nicht erst wenn der älteste antwortet. Die erste Fassung
/// wartete der Reihe nach und hatte damit genau den Fehler, den sie beheben sollte: Ein
/// langsamer erster Auftrag ließ fünf freigewordene Plätze leer stehen, und der Lauf fiel auf
/// einen aktiven Nachschlag zurück — ausgerechnet bei schwankender Netzlatenz, also dem Fall,
/// für den es dieses Fenster gibt.
///
/// **Gemeldet wird, sobald ein Ergebnis da ist** — nicht in Auftragsreihenfolge.
///
/// Die zweite Fassung sortierte die Ergebnisse noch zurück in die Reihenfolge der Karten. Das war
/// eine Erfindung ohne Anforderung: Der Aufrufer aktualisiert seine Karten über den
/// Poster-Schlüssel (`applyResolvedPoster`), nicht über eine Position — welche Antwort zuerst
/// eintrifft, ändert am Ergebnis auf dem Bildschirm nichts, nur den Zeitpunkt der einzelnen
/// Bildaktualisierung. Erkauft war die Sortierung mit einem Zwischenspeicher, der genau dann
/// unbegrenzt wuchs, wenn er nicht sollte: Hing der erste Auftrag, sammelten sich dahinter die
/// Ergebnisse **aller** übrigen an. Ein Planer, der „begrenzt" heißt, darf das nicht.
///
@MainActor
public enum BoundedArtworkRun {
    /// Arbeitet `jobs` mit höchstens `concurrency` gleichzeitig laufenden Aufträgen ab und meldet
    /// jedes nicht-leere Ergebnis, sobald es vorliegt.
    ///
    /// - Parameters:
    ///   - jobs: Die abzuarbeitenden Aufträge. Gestartet werden sie in dieser Reihenfolge;
    ///     gemeldet werden sie in der Reihenfolge ihrer Antworten.
    ///   - concurrency: Fenstergröße; Werte unter 1 gelten als 1 (sonst liefe gar nichts).
    ///   - resolve: Löst einen Auftrag auf; `nil` heißt „nichts Neues", nicht „Fehler".
    ///   - onResult: Bekommt jedes Ergebnis unmittelbar. Bewusst OHNE `@MainActor`: Eine so
    ///     markierte Funktionsart ist automatisch `Sendable`, und dann nähme dieser Parameter
    ///     keine gewöhnliche Closure eines Bildschirms mehr an. Aufgerufen wird er ohnehin nur
    ///     hier, auf dem Hauptakteur.
    ///
    /// **Abbruch:** Die Aufträge laufen als **strukturierte** Kinder einer Aufgabengruppe. Ein
    /// abgebrochener Aufrufer bricht sie damit von selbst mit ab — das ist keine Zusage dieser
    /// Funktion, sondern eine Eigenschaft der Gruppe. Die erste Fassung startete unstrukturierte
    /// `Task`s, die den Abbruch gar nicht erbten: Bis zu sechs überholte TMDB-Suchen liefen
    /// weiter und gingen auf das Konto des geteilten Schlüssels. Nach einem Abbruch wird nichts
    /// mehr gemeldet und nichts mehr nachgestartet.
    public static func run<Job: Sendable, Value: Sendable>(
        _ jobs: [Job],
        concurrency: Int,
        resolve: @escaping @MainActor (Job) async -> Value?,
        onResult: (Value) -> Void
    ) async {
        guard !jobs.isEmpty else { return }
        let window = min(max(1, concurrency), jobs.count)
        var naechsterAuftrag = 0

        await withTaskGroup(of: Value?.self) { group in
            func nachrueckenLassen() {
                guard naechsterAuftrag < jobs.count else { return }
                let job = jobs[naechsterAuftrag]
                naechsterAuftrag += 1
                group.addTask { await resolve(job) }
            }

            for _ in 0..<window { nachrueckenLassen() }

            while let wert = await group.next() {
                // VOR dem Nachrücken prüfen: Nach einem Abbruch soll kein weiterer Nachschlag
                // mehr beginnen, und gemeldet wird auch nichts mehr.
                guard !Task.isCancelled else {
                    group.cancelAll()
                    return
                }
                nachrueckenLassen()
                if let wert { onResult(wert) }
            }
        }
    }
}
