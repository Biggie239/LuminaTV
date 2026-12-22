import Foundation
import SwiftData
import IPTVModels

/// Der explizite Abschluss-Marker (B-604) — ausgelagert aus `WatchProgressRepository.swift`
/// (Datei- und Typlängen-Schwelle, T-007-Muster). Reine Struktur-Aufteilung; die vier geteilten
/// Helfer (`matches`, `WriteIdentity`, `SnapshotFields`, `mergeSnapshot`) wurden dafür von
/// `private` auf modulintern geweitet (SE-0169: Swifts `private` ist datei-scoped).
extension WatchProgressRepository {
    /// Markiert eine Serienfolge explizit als **fertig geschaut** (B-604) — der Weg für das echte
    /// Wiedergabeende, unabhängig von der 95-%-Schwelle.
    ///
    /// **Warum `record()` dafür nicht reicht:** Die Schwelle braucht eine bekannte, positive Dauer
    /// als Nenner. VLC-Streams mit toter Laufzeit-Uhr (B-509) liefern keine — eine solche Folge
    /// konnte bisher **nie** als abgeschlossen gelten, ganz gleich wie vollständig sie lief. Das
    /// Ende-Ereignis der Engine ist aber die stärkere Aussage: Das Medium IST durchgelaufen, ein
    /// Nenner ist nicht mehr nötig.
    ///
    /// `title` (B-908 P5a): die Behauptung des festgehaltenen Items, siehe `record`. Ohne Wert läuft wörtlich der Code
    /// von vor P5a. (Die Filmzweige unten bleiben unverändert — kein Aufrufer übergibt `.vod`.)
    ///
    /// Bewusst nur für `.series` sinnvoll (Filme bleiben selbstreinigend wie in `record()`); die
    /// Identitäts-, Duplikat- und Snapshot-Merge-Semantik ist dieselbe wie dort. Upsert auch ohne
    /// bestehende Zeile — eine sehr kurze Folge kann enden, bevor der erste 10-Sekunden-Tick je
    /// geschrieben hat. Position/Dauer bleiben auf dem letzten bekannten Stand der Zeile (bzw. 0
    /// bei Neuanlage): maßgeblich ist der Marker, nicht die Zahl.
    ///
    /// **Unter dem Nutzerdaten-Tor mit Lebensdauer-Prüfung** (B-731): Derselbe Anlage-Weg wie
    /// `record`. Eine kurze Folge kann enden, nachdem die Löschung die alten Fortschritte schon
    /// weggeräumt hat — ohne Tor entstünde hier die verwaiste Zeile, die niemand mehr räumt.
    /// Die Prüfung greift nur beim Anlegen; ein Film, der nur noch seinen Eintrag löscht, bleibt
    /// wie die anderen Entfernen-Wege ungeprüft.
    public func markFinished(
        streamID: String, sourceID: UUID, kind: ChannelKind,
        displayTitle: String? = nil, episodeSeriesTitle: String? = nil, containerExtension: String? = nil,
        title: ProgressTitleClaim? = nil
    ) async throws {
        let identity = WriteIdentity(streamID: streamID, sourceID: sourceID, kind: kind)
        // Das Serienverzeichnis für den Nachweis wird vor dem Tor gelesen; im Tor liest der Stempel nie.
        let directory = prepareStampDirectory(title, identity: identity)
        TitleStampProbe.current?.afterDirectoryPrepared?()
        try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: .syncedUserData) {
            // Sperrkette: wie `record` — Körper in der Katalogklammer, wenn ein Stempel fehlt.
            try await withStampPlan(title, identity: identity, directory: directory) { plan in
                try markFinishedLocked(
                    identity: identity,
                    snapshot: SnapshotFields(
                        displayTitle: displayTitle,
                        episodeSeriesTitle: episodeSeriesTitle,
                        containerExtension: containerExtension
                    ),
                    title: title, plan: plan
                )
            }
        }
    }

    /// Hebt einen Abschluss-Marker wieder auf — die **bewusste Nutzerabsicht** „ich schaue das
    /// nochmal" (B-604).
    ///
    /// **Warum das eine eigene Methode braucht:** Seit der Abschluss-Konservierung in `record()`
    /// nimmt ein Schnappschuss ohne bekannte Dauer den Marker nicht mehr zurück — das schließt die
    /// Fehlerklasse, dass nachlaufende Ticker- und Abschluss-Schreiber einen frisch gesetzten
    /// Marker wieder wegwischen. Die Kehrseite: Bei einem VLC-Stream ohne Laufzeit-Uhr gäbe es
    /// dann gar keinen Weg mehr zurück in den „läuft gerade"-Zustand. Den liefert diese Methode —
    /// aber nur dort, wo die Absicht wirklich bekannt ist (erster Wiedergabestart einer Folge,
    /// Replay nach dem Ende), nicht als Nebenwirkung eines passiven Schnappschusses.
    ///
    /// Duplikat-tolerant wie der Rest (Regel 5); ohne bestehende Zeile ein No-op — es gibt dann
    /// keinen Abschluss, der aufzuheben wäre, und der erste Fortschritts-Schreibvorgang legt die
    /// Zeile ohnehin als unfertig an.
    ///
    /// `round` (B-908 P5a): die Film-Runde, die diese Rücknahme am Rundenbeginn auslöste. Mit Wert hebt der
    /// Aufruf nur auf, solange die Runde **aktuell** ist und noch keinen eigenen Abschluss gesetzt hat — geprüft hier im Aktor,
    /// unmittelbar vor der Änderung. Ein verspäteter Aufruf einer abgelösten Runde oder einer Runde mit eigener Marke ändert nichts.
    /// Es gibt keine Zeitschranke: weder `updatedAt` noch die Wanduhr ordnen etwas.
    public func reactivate(
        streamID: String, sourceID: UUID, kind: ChannelKind, round: FilmRoundGuard? = nil
    ) throws {
        if let round, !round.mayLift { return }
        let matches = try matches(streamID: streamID, sourceID: sourceID, kind: kind)
        let lifting = matches.filter(\.finished)
        guard !lifting.isEmpty else { return }
        let now = Date.now
        for match in lifting {
            match.finished = false
            match.updatedAt = now
        }
        try modelContext.saveUnlessResetting()
    }

    private func markFinishedLocked(
        identity: WriteIdentity, snapshot: SnapshotFields, title: ProgressTitleClaim?, plan: StampPlan
    ) throws {
        guard identity.kind == .series else {
            // Filme und andere Arten bleiben selbstreinigend — Eintrag löschen, wie es die
            // 95-%-Regel in `record()` täte.
            let matches = try matches(
                streamID: identity.streamID, sourceID: identity.sourceID, kind: identity.kind
            )
            guard !matches.isEmpty else { return }
            for match in matches { modelContext.delete(match) }
            try modelContext.saveUnlessResetting()
            return
        }
        let matches = try matches(
            streamID: identity.streamID, sourceID: identity.sourceID, kind: identity.kind
        )
        let now = Date.now
        if matches.isEmpty {
            try requireSourceExists(identity.sourceID, in: modelContext)
            modelContext.insert(WatchProgress(
                streamID: identity.streamID, sourceID: identity.sourceID, kind: identity.kind,
                positionSeconds: 0, durationSeconds: 0,
                finished: true, displayTitle: snapshot.displayTitle,
                episodeSeriesTitle: snapshot.episodeSeriesTitle, containerExtension: snapshot.containerExtension
            ))
        } else {
            for match in matches {
                match.finished = true
                match.updatedAt = now
                mergeSnapshot(into: match, snapshot: snapshot)
            }
        }
        stampTitle(title, identity: identity, plan: plan)
        try modelContext.saveUnlessResetting()
    }
}
