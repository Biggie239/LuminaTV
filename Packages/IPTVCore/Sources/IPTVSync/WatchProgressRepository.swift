import Foundation
import SwiftData
import IPTVModels

/// Sendable-Schnappschuss eines `WatchProgress`-Datensatzes — analog zu `FavoriteSnapshot`,
/// für Reads über die Aktor-Grenze (Player-Ticker, Weiterschauen-Rail, Tests).
public struct WatchProgressSnapshot: Sendable, Equatable {
    public let streamID: String
    public let sourceID: UUID?
    public let kind: ChannelKind
    public let positionSeconds: Double
    public let durationSeconds: Double
    public let updatedAt: Date
    public let finished: Bool
    /// Titel-/Artwork-/Extension-Snapshot (B-213) — nur für Episoden-Fortschritt gefüllt, siehe
    /// `WatchProgress.displayTitle`/`.episodeSeriesTitle`/`.containerExtension`-Doku.
    public let displayTitle: String?
    public let episodeSeriesTitle: String?
    public let containerExtension: String?
}

/// Schreib-/Leseseite des Wiedergabe-Fortschritts. Muster `FavoriteRepository`: Identität =
/// streamID+sourceID+kind (Xtream-Nummernkreis-Kollision, siehe `FavoriteChannel`-Doku),
/// Scoping über `sourceID` (B-440 „Quelle = Space"; das frühere Profil-Scoping/-Suppression
/// entfällt), duplikat-tolerant (kein `@Attribute(.unique)` auf dem synced Modell, Regel 5).
///
/// „Fertig geschaut" (Fortschritt >= 95 % einer BEKANNTEN Dauer) bleibt für Serienfolgen als
/// Abschluss-Marker erhalten. Andere Arten löschen den Eintrag weiterhin. `progress` und `recent`
/// blenden fertige Marker aus. Live schreibt nie (Aufrufer-Gate im Player, siehe `PlayerScreen`).
@ModelActor
public actor WatchProgressRepository {
    /// Öffentlicher Konstruktor (Muster `FavoriteRepository.make`): die Sichtbarkeit des von
    /// `@ModelActor` synthetisierten `init(modelContainer:)` variiert zwischen Toolchain-Ständen.
    public static func make(modelContainer: ModelContainer) -> WatchProgressRepository {
        WatchProgressRepository(modelContainer: modelContainer)
    }

    /// Anteil der Dauer, ab dem ein Titel als „fertig geschaut" gilt.
    private static let finishedThreshold = 0.95

    /// Upsert (Identität streamID+sourceID+kind): der Player schreibt alle paar Sekunden implizit
    /// alle Treffer dieser Identität auf denselben Stand. Bei einem Fortschritt >= 95 % einer
    /// bekannten (positiven) Dauer wird eine Serienfolge als `finished` gespeichert; andere Arten
    /// werden wie bisher gelöscht. `duration == nil`/`0` (unbekannte Dauer, z.B. VLC ohne `length`)
    /// überspringt die Abschluss-Regel bewusst — es gibt keinen Nenner für die 95-%-Grenze.
    /// `displayTitle`/`episodeSeriesTitle`/`containerExtension` (B-213):
    /// Titel-/Artwork-/Extension-Snapshot fürs Weiterschauen-Rail — der Aufrufer
    /// (`PlayerScreen`) füllt sie NUR für Serien-Episoden (kein Cache-Join möglich, siehe
    /// `WatchProgress`-Doku); Kanal-/Film-Fortschritt übergibt weiterhin `nil`, dort liefert der
    /// Home-Join gegen `CachedChannel` Titel/Artwork/Extension wie bisher.
    ///
    /// MERGE-Semantik statt Overwrite: ein `nil` hier löscht einen bereits
    /// gespeicherten Snapshot-Wert NICHT. Grund: der Direct-Resume-Tap im Weiterschauen-Rail
    /// (`HomeScreen.playEpisode`) baut sein `PlayableItem` NEU aus der `WatchProgress`-Zeile,
    /// aber nur aus den Feldern, die für den Wiedergabe-Start selbst nötig sind (`streamID`,
    /// `title`, `sourceID`) — NICHT aus `seriesTitle`/`containerExtension` (die stecken nur in
    /// der ursprünglichen `PlayableItem(episode:)`-Instanz aus `SeriesDetailScreen`, nicht in der
    /// DB-Zeile). Der erste Fortschritts-Schreibvorgang der resumten Session würde die Snapshot-
    /// Felder sonst mit `nil` überschreiben und die Karte nach EINEM Resume aus dem Rail werfen
    /// (bzw. beim NÄCHSTEN Resume auf den `"mp4"`-Extension-Default zurückfallen). Die Merge-
    /// Semantik schützt strukturell auch künftige Aufrufer, die denselben Fehler machen würden —
    /// robuster als jede einzelne Baustelle einzeln zu flicken.
    /// `title` (B-908 P5a): Behauptung des Items; ohne Wert läuft der alte Code. Stempel, Film-Marke: `+TitleStamp`.
    /// `round`: die Film-Runde der Sitzung (`FilmRoundGuard`); ohne Wert (immer bei geschlossenem Gate) wörtlich der alte Code.
    /// **Unter dem Nutzerdaten-Tor** (B-731): Ohne es fiele ein Tick zwischen Räumung und
    /// Quellenlöschung und hinterließe eine verwaiste Zeile. Die Lebensdauer-Prüfung greift nur
    /// beim Anlegen — Fortschreiben oder Wegräumen fragt die Quelle nicht extra. Der Writer
    /// verschluckt den Fehler bewusst.
    public func record(
        streamID: String, sourceID: UUID, kind: ChannelKind,
        position: TimeInterval, duration: TimeInterval?,
        displayTitle: String? = nil, episodeSeriesTitle: String? = nil, containerExtension: String? = nil,
        title: ProgressTitleClaim? = nil, round: FilmRoundGuard? = nil
    ) async throws {
        // Das Serienverzeichnis für den Nachweis wird vor dem Tor gelesen; im Tor liest der Stempel nie.
        let directory = prepareStampDirectory(title, identity: WriteIdentity(streamID: streamID, sourceID: sourceID, kind: kind))
        TitleStampProbe.current?.afterDirectoryPrepared?()
        try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: .syncedUserData) {
            let identity = WriteIdentity(streamID: streamID, sourceID: sourceID, kind: kind)
            // Sperrkette: Fehlt ein Stempel, läuft der Körper in der Katalogklammer (Sofortversuch), sonst ohne Stempel.
            try await withStampPlan(title, identity: identity, directory: directory) { plan in
                let normalizedPosition = Self.normalizedPosition(position)
                let knownDuration = Self.knownDuration(duration)
                let matches = try matches(streamID: streamID, sourceID: sourceID, kind: kind)
                let snapshot = SnapshotFields(
                    displayTitle: displayTitle, episodeSeriesTitle: episodeSeriesTitle, containerExtension: containerExtension
                )

                if let knownDuration, normalizedPosition >= knownDuration * Self.finishedThreshold {
                    if kind == .series || keepsFinishedFilm(title, identity: identity) {
                        if matches.isEmpty { try requireSourceExists(sourceID, in: modelContext) }
                        let state = WriteState(
                            position: normalizedPosition,
                            durationSeconds: knownDuration,
                            finished: true
                        )
                        upsert(matches, identity: identity, state: state, snapshot: snapshot)
                        stampTitle(title, identity: identity, plan: plan)
                        if kind == .vod { round?.noteFinished() }
                        try modelContext.saveUnlessResetting()
                        return
                    }

                    // Filme und andere Arten bleiben selbstreinigend und verschwinden nach Abschluss.
                    guard !matches.isEmpty else { return }
                    for match in matches { modelContext.delete(match) }
                    try modelContext.saveUnlessResetting()
                    return
                }

                // Duplikat-tolerant (CloudKit kann auf dem synced Modell mehrere Treffer erzeugen,
                // Regel 5): ALLE Treffer werden auf denselben Stand gebracht, sonst liefen sie beim
                // nächsten Fetch mit unterschiedlichem Fortschritt auseinander.
                //
                // ABSCHLUSS-KONSERVIERUNG (B-604 — die strukturelle Schließung einer
                // ganzen Fehlerklasse): Ein Schnappschuss OHNE bekannte Dauer nimmt einen bestehenden
                // Abschluss-Marker NICHT zurück (`finished: nil` heißt „Wert stehen lassen"). Er trägt
                // schlicht keine Evidenz, dass die Folge unfertig wäre — es fehlt der Nenner für die
                // 95-%-Grenze, und genau dafür existiert `markFinished`: Das Ende-Ereignis der Engine ist
                // die stärkere Aussage. Damit werden die Schreibvorgänge VERTAUSCHBAR: Ob ein
                // nachlaufender Ticker-Schnappschuss vor oder nach `markFinished` landet, ist egal. Das
                // ersetzt die vorherige Konstruktion aus Versiegelungs-Flags in Player UND PiP-Halter,
                // die die Reihenfolge über zwei Besitzer hinweg erzwingen musste — und die bei jedem
                // Besitzerwechsel neu übergeben werden musste (Kern der Runde-3/4-Funde).
                //
                // Ein Schnappschuss MIT bekannter Dauer unter 95 % darf weiterhin reaktivieren: Der trägt
                // echte Evidenz eines laufenden erneuten Anschauens. Die bewusste Nutzerabsicht
                // „nochmal schauen" läuft ansonsten über `reactivate(…)` an den zwei Stellen, an denen
                // sie bekannt ist (erster Wiedergabestart und Replay nach dem Ende).
                if matches.isEmpty { try requireSourceExists(sourceID, in: modelContext) }
                let state = WriteState(
                    position: normalizedPosition,
                    durationSeconds: knownDuration ?? 0,
                    // Film-Runde: Eine aktuelle Runde ohne eigenen Abschluss trägt keinen alten Abschluss weiter.
                    finished: knownDuration == nil ? (kind == .vod && round?.dropsOldFinish == true ? false : nil) : false
                )
                upsert(matches, identity: identity, state: state, snapshot: snapshot)
                stampTitle(title, identity: identity, plan: plan)
                try modelContext.saveUnlessResetting()
            }
        }
    }

    /// „Aus Weiterschauen entfernen" (B-436): setzt den synced Marker `hiddenFromContinueWatching`
    /// auf ALLEN Treffern der Identität (streamID+sourceID+kind, duplikat-tolerant wie der Rest) —
    /// KEIN Löschen, die Position bleibt erhalten. Erneutes Abspielen (`record`) setzt ihn zurück.
    /// Kein Treffer → No-Op (dieselbe stille Sackgasse wie beim Routing verwaister Karten).
    public func setHiddenFromContinueWatching(streamID: String, sourceID: UUID, kind: ChannelKind) throws {
        let rows = try matches(streamID: streamID, sourceID: sourceID, kind: kind)
        guard !rows.isEmpty else { return }
        // ALLE Duplikate ausblenden (duplikat-tolerant, Regel 5) …
        for row in rows { row.hiddenFromContinueWatching = true }
        // … aber `updatedAt` NUR auf der kanonisch autoritativen Zeile bumpen. So bleibt bei
        // gleich datierten CloudKit-Duplikaten die höhere maßgebliche Position erhalten, während
        // alle Lesewege den Hidden-Marker sehen und ältere sichtbare Stände nicht durchscheinen.
        if let authoritative = authoritativeRow(in: rows) {
            authoritative.updatedAt = Date.now
        }
        try modelContext.saveUnlessResetting()
    }

    /// Identität gebündelt (siehe `record`-Doku) — reduziert die Parameterliste von `upsert`.
    struct WriteIdentity {
        let streamID: String
        let sourceID: UUID
        let kind: ChannelKind
    }

    /// Fortschritts-Zustand für einen Insert/Update gebündelt (siehe `record`-Doku) — `duration`
    /// ist hier immer schon aufgelöst (`?? 0` bzw. der bekannte, positive Wert des Abschluss-Pfads).
    /// `finished == nil` heißt „bestehenden Abschluss-Marker unangetastet lassen" (Abschluss-
    /// Konservierung, Begründung ausführlich in `record`); bei einer Neuanlage gilt dann `false`.
    private struct WriteState {
        let position: TimeInterval
        let durationSeconds: Double
        let finished: Bool?
    }

    /// Titel-/Artwork-/Extension-Snapshot als ein Wert gebündelt (siehe `record`-Doku) — reduziert
    /// die Parameterliste von `upsert`/`mergeSnapshot` auf einen Durchreich-Wert statt drei
    /// Einzelparameter.
    struct SnapshotFields {
        let displayTitle: String?
        let episodeSeriesTitle: String?
        let containerExtension: String?
    }

    /// Insert-oder-Update für `record()` — identisch für den Abschluss-Marker-Pfad (`state.
    /// finished == true`, `matches` bereits eigenscope-gefiltert) und den normalen Upsert-Pfad
    /// (`state.finished == false`), nur `state` unterscheidet sich zwischen den Aufrufern.
    private func upsert(
        _ matches: [WatchProgress], identity: WriteIdentity, state: WriteState, snapshot: SnapshotFields
    ) {
        if matches.isEmpty {
            modelContext.insert(WatchProgress(
                streamID: identity.streamID, sourceID: identity.sourceID, kind: identity.kind,
                positionSeconds: state.position, durationSeconds: state.durationSeconds,
                finished: state.finished ?? false, displayTitle: snapshot.displayTitle,
                episodeSeriesTitle: snapshot.episodeSeriesTitle, containerExtension: snapshot.containerExtension
            ))
        } else {
            let now = Date.now
            for match in matches {
                match.positionSeconds = state.position
                match.durationSeconds = state.durationSeconds
                if let finished = state.finished { match.finished = finished }
                // Re-Play blendet einen zuvor „aus Weiterschauen entfernten" Titel wieder ein
                // (B-436, Netflix-Verhalten) — jeder Fortschritts-Schreibvorgang setzt den Marker
                // zurück. Neu-Inserts sind per Default `false` (sichtbar).
                match.hiddenFromContinueWatching = false
                match.updatedAt = now
                mergeSnapshot(into: match, snapshot: snapshot)
            }
        }
    }

    /// Merge-Semantik für den Titel-/Artwork-/Extension-Snapshot (siehe `record`-Doku): ein
    /// übergebenes `nil` lässt den bereits gespeicherten Wert unangetastet, nur ein NICHT-`nil`
    /// überschreibt. Position/Dauer/`finished`/`updatedAt` bleiben davon unberührt (immer der
    /// neueste Stand, siehe Aufrufer) — nur die drei Snapshot-Felder laufen über diesen Pfad.
    func mergeSnapshot(into match: WatchProgress, snapshot: SnapshotFields) {
        if let displayTitle = snapshot.displayTitle { match.displayTitle = displayTitle }
        if let episodeSeriesTitle = snapshot.episodeSeriesTitle { match.episodeSeriesTitle = episodeSeriesTitle }
        if let containerExtension = snapshot.containerExtension { match.containerExtension = containerExtension }
    }

    /// Sendable-Snapshot des JÜNGSTEN Treffers: Zeilen desselben Titels können koexistieren
    /// (Sync-Duplikate) — der Resume muss deterministisch auf dem neuesten Stand landen, nicht
    /// auf einem beliebigen ersten Treffer. Ist der jüngste Stand ein Abschluss-Marker
    /// (`finished`), gibt es kein Resume (`nil`).
    public func progress(
        streamID: String, sourceID: UUID, kind: ChannelKind
    ) throws -> WatchProgressSnapshot? {
        authoritativeRow(in: try matches(streamID: streamID, sourceID: sourceID, kind: kind))
            .flatMap { $0.finished ? nil : snapshot($0) }
    }

    /// Jüngster Stand je angefragter Stream-ID innerhalb derselben Quelle und Art. Anders als
    /// `progress` enthält diese Batch-Abfrage auch Abschluss-Marker, damit Serienfolgen ihren
    /// „Gesehen"-Zustand darstellen können. Bei CloudKit-Duplikaten gewinnt `updatedAt`; bei
    /// exaktem Gleichstand entscheiden Ausblenden, Abschluss, normalisierte Position/Dauer und
    /// zuletzt die Snapshot-Felder in dieser Reihenfolge.
    public func progressSnapshots(
        streamIDs: [String], sourceID: UUID, kind: ChannelKind
    ) throws -> [String: WatchProgressSnapshot] {
        let requestedIDs = Set(streamIDs)
        guard !requestedIDs.isEmpty else { return [:] }

        let kindRaw = kind.rawValue
        let rows = try modelContext.fetch(FetchDescriptor<WatchProgress>(
            predicate: #Predicate {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw
            }
        ))
        var newestByStreamID: [String: WatchProgress] = [:]
        for row in rows where requestedIDs.contains(row.streamID) {
            guard let current = newestByStreamID[row.streamID] else {
                newestByStreamID[row.streamID] = row
                continue
            }
            if Self.isPreferred(row, over: current) {
                newestByStreamID[row.streamID] = row
            }
        }
        return newestByStreamID.mapValues(snapshot)
    }

    /// Jüngste Einträge (updatedAt absteigend) für sichtbare Quellen — Basis des Weiterschauen-
    /// Rails. `#Predicate` unterstützt kein zuverlässiges Array-`.contains` auf einem optionalen
    /// Feld (Design-Doc-Warnung) — daher werden ALLE Zeilen gefetcht und Quellen-Sichtbarkeit,
    /// Autoritätswahl sowie Sortierung danach in reinem Swift angewendet. Bewusst OHNE `fetchLimit`
    /// vor dem Swift-Filter (Klassen-Schließung mit `HomeScreen`):
    /// ein Limit vor dem Filter könnte ältere gültige Zeilen hinter vielen jüngeren unsichtbaren
    /// Quellen dauerhaft abschneiden — `limit` greift erst nach dem Filter. Der volle Fetch ist
    /// unkritisch: die Fortschrittstabelle bleibt auf einen logischen Eintrag pro Titelidentität
    /// begrenzt; nur Serienfolgen behalten zusätzlich ihren kompakten Abschlussstatus.
    public func recent(limit: Int, visibleSourceIDs: [UUID]) throws -> [WatchProgressSnapshot] {
        guard limit > 0, !visibleSourceIDs.isEmpty else { return [] }
        let visible = Set(visibleSourceIDs)
        var authoritativeByIdentity: [String: WatchProgress] = [:]
        for row in try modelContext.fetch(FetchDescriptor<WatchProgress>()) {
            guard let sourceID = row.sourceID, visible.contains(sourceID) else { continue }
            let key = Self.identityKey(row, sourceID: sourceID)
            guard let current = authoritativeByIdentity[key] else {
                authoritativeByIdentity[key] = row
                continue
            }
            if Self.isPreferred(row, over: current) {
                authoritativeByIdentity[key] = row
            }
        }

        // Erst den autoritativen Stand je Identität bestimmen, DANN finished/hidden filtern —
        // ältere sichtbare Duplikate dürfen nicht durch einen neueren Marker hindurchscheinen.
        return authoritativeByIdentity.values
            .sorted(by: Self.recencyOrder)
            .lazy
            .filter { !$0.finished && !$0.hiddenFromContinueWatching }
            .prefix(limit)
            .map(snapshot)
    }

    // MARK: - Intern

    private static func normalizedPosition(_ position: TimeInterval) -> TimeInterval {
        guard position.isFinite else { return 0 }
        return max(position, 0)
    }

    private static func knownDuration(_ duration: TimeInterval?) -> TimeInterval? {
        guard let duration, duration.isFinite, duration > 0 else { return nil }
        return duration
    }

    /// Kanonische geräteunabhängige Autoritätsregel für alle Fortschritts-Lesewege.
    private static func isPreferred(_ candidate: WatchProgress, over current: WatchProgress) -> Bool {
        if candidate.updatedAt != current.updatedAt {
            return candidate.updatedAt > current.updatedAt
        }
        if candidate.hiddenFromContinueWatching != current.hiddenFromContinueWatching {
            return candidate.hiddenFromContinueWatching
        }
        if candidate.finished != current.finished {
            return candidate.finished
        }

        let candidatePosition = normalizedPosition(candidate.positionSeconds)
        let currentPosition = normalizedPosition(current.positionSeconds)
        if candidatePosition != currentPosition {
            return candidatePosition > currentPosition
        }

        let candidateDuration = knownDuration(candidate.durationSeconds) ?? 0
        let currentDuration = knownDuration(current.durationSeconds) ?? 0
        if candidateDuration != currentDuration {
            return candidateDuration > currentDuration
        }

        let candidateFields = lexicalSnapshotFields(candidate)
        let currentFields = lexicalSnapshotFields(current)
        guard let differingFields = zip(candidateFields, currentFields).first(where: { $0 != $1 }) else {
            return false
        }
        return differingFields.0 > differingFields.1
    }

    private static func recencyOrder(_ lhs: WatchProgress, _ rhs: WatchProgress) -> Bool {
        if isPreferred(lhs, over: rhs) { return true }
        if isPreferred(rhs, over: lhs) { return false }
        let lhsSourceID = lhs.sourceID?.uuidString ?? ""
        let rhsSourceID = rhs.sourceID?.uuidString ?? ""
        return identityKey(lhs, sourceIDString: lhsSourceID) < identityKey(rhs, sourceIDString: rhsSourceID)
    }

    private func authoritativeRow(in rows: [WatchProgress]) -> WatchProgress? {
        rows.reduce(nil) { current, candidate in
            guard let current else { return candidate }
            return Self.isPreferred(candidate, over: current) ? candidate : current
        }
    }

    private static func identityKey(_ row: WatchProgress, sourceID: UUID) -> String {
        identityKey(row, sourceIDString: sourceID.uuidString)
    }

    private static func identityKey(_ row: WatchProgress, sourceIDString: String) -> String {
        "\(row.streamID)|\(sourceIDString)|\(row.kindRawValue)"
    }

    private static func lexicalSnapshotFields(_ row: WatchProgress) -> [String] {
        [row.displayTitle, row.episodeSeriesTitle, row.containerExtension].map {
            $0.map { "1\($0)" } ?? "0"
        }
    }

    /// Treffer der Identität streamID+sourceID+kind — Basis für `record`, `progress` und
    /// `matchCount`. Duplikat-Toleranz bleibt: mehrere Zeilen (CloudKit, Regel 5) werden
    /// gemeinsam angeglichen/gelöscht.
    func matches(
        streamID: String, sourceID: UUID, kind: ChannelKind
    ) throws -> [WatchProgress] {
        let kindRaw = kind.rawValue
        return try modelContext.fetch(FetchDescriptor<WatchProgress>(
            predicate: #Predicate {
                $0.streamID == streamID && $0.sourceID == sourceID && $0.kindRawValue == kindRaw
            }
        ))
    }

    private func snapshot(_ row: WatchProgress) -> WatchProgressSnapshot {
        WatchProgressSnapshot(
            streamID: row.streamID, sourceID: row.sourceID, kind: row.kind,
            positionSeconds: row.positionSeconds, durationSeconds: row.durationSeconds,
            updatedAt: row.updatedAt, finished: row.finished,
            displayTitle: row.displayTitle, episodeSeriesTitle: row.episodeSeriesTitle,
            containerExtension: row.containerExtension
        )
    }
}
