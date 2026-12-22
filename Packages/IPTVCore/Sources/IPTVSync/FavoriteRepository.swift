import Foundation
import SwiftData
import IPTVModels

/// Sendable-Schnappschuss eines `FavoriteChannel`-Datensatzes — analog zu `CachedChannelSnapshot`,
/// für Reads über die Aktor-Grenze (Tests, UI-Code außerhalb von `@Query`).
public struct FavoriteSnapshot: Sendable, Equatable {
    public let channelStreamID: String
    public let sourceID: UUID?
    public let kind: ChannelKind
    public let addedAt: Date
}

/// Schreibseite der Favoriten — die UI liest via `@Query` (Hausregel). CloudKit kann auf dem
/// synced Modell Duplikate erzeugen (kein `@Attribute(.unique)` erlaubt, Regel 5) — Toggle ist
/// deshalb duplikat-tolerant: „ist Favorit" = mindestens ein Treffer (streamID+sourceID+kind);
/// Entfernen löscht ALLE Treffer. Scoping läuft über `sourceID` (B-440 „Quelle = Space"; das
/// frühere Profil-Scoping entfällt).
@ModelActor
public actor FavoriteRepository {
    /// Öffentlicher Konstruktor für Clients außerhalb des Moduls (Muster `SourceRepository`/
    /// `ChannelCacheRepository`/`ProgrammeStore`): die Sichtbarkeit des von `@ModelActor`
    /// synthetisierten `init(modelContainer:)` variiert zwischen Toolchain-Ständen — auf der
    /// aktuellen Beta ist er public, auf anderen modul-intern. Die Factory ist auf allen Ständen stabil.
    public static func make(modelContainer: ModelContainer) -> FavoriteRepository {
        FavoriteRepository(modelContainer: modelContainer)
    }

    /// Prüfnähte für die Sperrordnung der Einzel-Favoriten (nur Tests, B-933). Produktionscode bindet sie nie.
    struct SingleFavoriteProbe: Sendable {
        /// Unmittelbar nach Erfassung der Reset-Epoche und vor dem Katalogklammer-Sofortversuch.
        var beforeCatalogBracket: (@Sendable () -> Void)?
        /// Unmittelbar vor der Anmeldung an Reset-Tor und Sperrkiste (nach Urteil und Lesungen).
        var beforeOrderedWrite: (@Sendable () -> Void)?
        /// Im angemeldeten Abschnitt, vor dem Speichern.
        var insideOrderedWrite: (@Sendable () -> Void)?

        @TaskLocal static var current: SingleFavoriteProbe?
    }

    /// Fügt hinzu, wenn kein Treffer existiert; entfernt sonst ALLE Treffer (streamID+sourceID+kind,
    /// Duplikat-Räumung — siehe Typ-Dokumentation). Liefert den neuen Zustand (true = ist jetzt
    /// Favorit) — für ein späteres UI-Feedback.
    ///
    /// **Unter dem Nutzerdaten-Tor mit Lebensdauer- und Sperrprüfung** (B-731, B-933):
    /// - Ein Favorit für eine gelöschte Quelle wirft beim Anlegen `ImportError.sourceRemoved`.
    /// - Ist der Eintrag unter `lockBox` gesperrt oder ändert sich der Sperrstand vor dem Speichern,
    ///   schreibt die Methode nichts und meldet den unveränderten Favoritenzustand zurück.
    @discardableResult
    public func toggle(
        channelStreamID: String, sourceID: UUID, kind: ChannelKind,
        lockBox: ContentLockSnapshotBox
    ) async throws -> Bool {
        try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: .syncedUserData) {
            try await toggleLocked(
                channelStreamID: channelStreamID, sourceID: sourceID, kind: kind, lockBox: lockBox
            )
        }
    }

    private func toggleLocked(
        channelStreamID: String, sourceID: UUID, kind: ChannelKind,
        lockBox: ContentLockSnapshotBox
    ) async throws -> Bool {
        let target = ContentLockTarget.channel(
            LockedChannelKey(sourceID: sourceID, kind: kind, streamID: channelStreamID)
        )
        let outcome = try await withCatalogBracketIfEnforcing(sourceID: sourceID, lockBox: lockBox) { reading, resetEpoch -> Bool in
            let matches = try existingMatches(
                channelStreamID: channelStreamID, sourceID: sourceID, kind: kind
            )
            let wasFavorite = !matches.isEmpty
            guard ContentLockResolver.verdict(for: target, snapshot: reading.snapshot, in: modelContext) == .allowed else {
                return wasFavorite
            }
            let willAdd = matches.isEmpty
            if willAdd {
                try requireSourceExists(sourceID, in: modelContext)
            }
            let applied = try performLockOrderedWrite(
                resetEpoch: resetEpoch, lockBox: lockBox, revision: reading.revision
            ) {
                if willAdd {
                    modelContext.insert(
                        FavoriteChannel(channelStreamID: channelStreamID, sourceID: sourceID, kind: kind)
                    )
                } else {
                    for match in matches { modelContext.delete(match) }
                }
                try modelContext.saveUnlessResetting()
            }
            return applied ? willAdd : wasFavorite
        }
        if let outcome { return outcome }
        return try !existingMatches(
            channelStreamID: channelStreamID, sourceID: sourceID, kind: kind
        ).isEmpty
    }

    // MARK: - Zustand setzen (B-908 P6-8b)

    /// Der Ausgang von „Zustand setzen“.
    public enum SetOutcome: Sendable, Equatable {
        /// Der gewünschte Zustand wurde hergestellt (Zeile angelegt beziehungsweise alle Treffer gelöscht).
        case applied
        /// Der gewünschte Zustand bestand schon; nichts wurde geschrieben.
        case unchanged
        /// Der Annahmepunkt, die Jugendschutz-Sperre oder ein laufender Katalogimport lehnte ab; nichts wurde geschrieben.
        case declined
    }

    /// **Setzt** den Zustand der eigenen Zeile (Stream-Identität) auf `favorite`, idempotent: Prüfung und Schreiben liegen in **einem**
    /// Schritt unter demselben Nutzerdaten-Tor wie `toggle`; ist der Zustand schon erreicht, schreibt die Funktion nichts. Zwei überlappende
    /// Aufträge mit derselben Absicht können sich so nie gegenseitig umkehren (der Umschalter legte die eben entfernte Zeile wieder an).
    /// Dieselben Lebensdauer-, Reset- und Sperrprüfungen wie `toggle` (B-933): Das Anlegen wirft `sourceRemoved`, das Speichern lehnt
    /// während eines Resets mit `ActivityQuiesced` ab und unter greifender Sperre, laufendem Katalogimport oder Sperrwechsel mit `.declined`.
    /// `accept` ist der **Annahmepunkt**: Er wird unter dem Tor vor der Lesung und erneut im angemeldeten Abschnitt gefragt; `false` heißt `.declined`.
    /// Keine Schema- oder Synchronisationsänderung; Duplikate (CloudKit) werden beim Entfernen alle gelöscht.
    @discardableResult
    public func setFavorite(
        channelStreamID: String, sourceID: UUID, kind: ChannelKind, favorite: Bool,
        lockBox: ContentLockSnapshotBox,
        accept: @Sendable () -> Bool = { true }
    ) async throws -> SetOutcome {
        try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: .syncedUserData) {
            guard accept() else { return .declined }
            let target = ContentLockTarget.channel(
                LockedChannelKey(sourceID: sourceID, kind: kind, streamID: channelStreamID)
            )
            return try await withCatalogBracketIfEnforcing(sourceID: sourceID, lockBox: lockBox) { reading, resetEpoch -> SetOutcome in
                guard accept(),
                      ContentLockResolver.verdict(for: target, snapshot: reading.snapshot, in: modelContext) == .allowed
                else { return .declined }
                let matches = try existingMatches(channelStreamID: channelStreamID, sourceID: sourceID, kind: kind)
                if favorite == !matches.isEmpty { return .unchanged }
                if favorite {
                    try requireSourceExists(sourceID, in: modelContext)
                }
                return try performLockOrderedSet(
                    resetEpoch: resetEpoch, lockBox: lockBox, revision: reading.revision, accept: accept
                ) {
                    if favorite {
                        modelContext.insert(FavoriteChannel(channelStreamID: channelStreamID, sourceID: sourceID, kind: kind))
                    } else {
                        for match in matches { modelContext.delete(match) }
                    }
                    try modelContext.saveUnlessResetting()
                }
            } ?? .declined
        }
    }

    /// Wie `setFavorite` für die eigene Zeile einer M3U-Serie (Verzeichnisidentität, Gruppen-Fold wie `toggleSeries`).
    @discardableResult
    public func setSeriesFavorite(
        sourceID: UUID, groupTitle: String?, seriesKey: String, favorite: Bool,
        lockBox: ContentLockSnapshotBox,
        accept: @Sendable () -> Bool = { true }
    ) async throws -> SetOutcome {
        try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: .syncedUserData) {
            guard accept() else { return .declined }
            let group = Self.foldedSeriesGroup(groupTitle)
            let target = ContentLockTarget.group(
                HiddenGroupKey(sourceID: sourceID, kind: .series, groupTitle: group)
            )
            return try await withCatalogBracketIfEnforcing(sourceID: sourceID, lockBox: lockBox) { reading, resetEpoch -> SetOutcome in
                guard accept(),
                      ContentLockResolver.verdict(for: target, snapshot: reading.snapshot, in: modelContext) == .allowed
                else { return .declined }
                let matches = try seriesMatches(sourceID: sourceID, groupTitle: group, seriesKey: seriesKey)
                if favorite == !matches.isEmpty { return .unchanged }
                if favorite {
                    try requireSourceExists(sourceID, in: modelContext)
                }
                return try performLockOrderedSet(
                    resetEpoch: resetEpoch, lockBox: lockBox, revision: reading.revision, accept: accept
                ) {
                    if favorite {
                        modelContext.insert(FavoriteChannel(
                            channelStreamID: "", sourceID: sourceID, kind: .series, seriesKey: seriesKey, seriesGroupTitle: group
                        ))
                    } else {
                        for match in matches { modelContext.delete(match) }
                    }
                    try modelContext.saveUnlessResetting()
                }
            } ?? .declined
        }
    }

    public func isFavorite(
        channelStreamID: String, sourceID: UUID, kind: ChannelKind
    ) throws -> Bool {
        try !existingMatches(channelStreamID: channelStreamID, sourceID: sourceID, kind: kind).isEmpty
    }

    /// Sendable-Snapshot des ersten Treffers (falls vorhanden) — für Aufrufer außerhalb der UI
    /// (z.B. Tests, die `addedAt` prüfen wollen).
    public func favorite(
        channelStreamID: String, sourceID: UUID, kind: ChannelKind
    ) throws -> FavoriteSnapshot? {
        try existingMatches(channelStreamID: channelStreamID, sourceID: sourceID, kind: kind)
            .first.map {
                FavoriteSnapshot(
                    channelStreamID: $0.channelStreamID, sourceID: $0.sourceID, kind: $0.kind,
                    addedAt: $0.addedAt
                )
            }
    }

    /// `kind` gehört zur Identität: Xtream vergibt Live-/VOD-/Serien-IDs in
    /// getrennten Nummernkreisen — ohne kind würde ein Favorit auf Kanal 42 auch Film/Serie 42
    /// treffen. Raw-Vergleich wegen der #Predicate-Enum-Limitation. Scoping über `sourceID`
    /// (B-440; das frühere Profil-Sichtbarkeits-Prädikat entfällt).
    private func existingMatches(
        channelStreamID: String, sourceID: UUID, kind: ChannelKind
    ) throws -> [FavoriteChannel] {
        let kindRaw = kind.rawValue
        return try modelContext.fetch(FetchDescriptor<FavoriteChannel>(
            predicate: #Predicate {
                $0.channelStreamID == channelStreamID && $0.sourceID == sourceID && $0.kindRawValue == kindRaw
            }
        ))
    }

    // MARK: - M3U-Serienfavoriten (B-463)

    /// Leerer Alt-Gruppentitel fällt in den nil-Bucket — dieselbe Fold-Regel wie das
    /// Serien-Verzeichnis: Snapshots aus Legacy-Zeilen können `""`
    /// tragen, das Gruppen-Grid nutzt `nil` für denselben Bucket — ohne Normalisierung an der
    /// API-Grenze entstünden zwei getrennte Favoriten für DIESELBE Serie.
    public nonisolated static func foldedSeriesGroup(_ raw: String?) -> String? {
        raw.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Serien-Pendant zu `toggle`: Identität ist `(sourceID, kind .series, seriesGroupTitle,
    /// seriesKey)` — `channelStreamID` bleibt leer (kein Kanal-Datensatz). Duplikat-tolerant
    /// wie der Kanal-Bestand: Entfernen räumt ALLE Treffer der Serien-Identität.
    ///
    /// Dieselbe Lebensdauer- und Sperrzusage wie `toggle` (Tor + Lebensdauer- + Sperrprüfung, B-933).
    @discardableResult
    public func toggleSeries(
        sourceID: UUID, groupTitle: String?, seriesKey: String,
        lockBox: ContentLockSnapshotBox
    ) async throws -> Bool {
        try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: .syncedUserData) {
            try await toggleSeriesLocked(
                sourceID: sourceID, groupTitle: groupTitle, seriesKey: seriesKey, lockBox: lockBox
            )
        }
    }

    private func toggleSeriesLocked(
        sourceID: UUID, groupTitle: String?, seriesKey: String,
        lockBox: ContentLockSnapshotBox
    ) async throws -> Bool {
        let group = Self.foldedSeriesGroup(groupTitle)
        let target = ContentLockTarget.group(
            HiddenGroupKey(sourceID: sourceID, kind: .series, groupTitle: group)
        )
        let outcome = try await withCatalogBracketIfEnforcing(sourceID: sourceID, lockBox: lockBox) { reading, resetEpoch -> Bool in
            let matches = try seriesMatches(sourceID: sourceID, groupTitle: group, seriesKey: seriesKey)
            let wasFavorite = !matches.isEmpty
            guard ContentLockResolver.verdict(for: target, snapshot: reading.snapshot, in: modelContext) == .allowed else {
                return wasFavorite
            }
            let willAdd = matches.isEmpty
            if willAdd {
                try requireSourceExists(sourceID, in: modelContext)
            }
            let applied = try performLockOrderedWrite(
                resetEpoch: resetEpoch, lockBox: lockBox, revision: reading.revision
            ) {
                if willAdd {
                    modelContext.insert(FavoriteChannel(
                        channelStreamID: "", sourceID: sourceID, kind: .series,
                        seriesKey: seriesKey, seriesGroupTitle: group
                    ))
                } else {
                    for match in matches { modelContext.delete(match) }
                }
                try modelContext.saveUnlessResetting()
            }
            return applied ? willAdd : wasFavorite
        }
        if let outcome { return outcome }
        return try !seriesMatches(sourceID: sourceID, groupTitle: group, seriesKey: seriesKey).isEmpty
    }

    public func isSeriesFavorite(sourceID: UUID, groupTitle: String?, seriesKey: String) throws -> Bool {
        try !seriesMatches(
            sourceID: sourceID, groupTitle: Self.foldedSeriesGroup(groupTitle), seriesKey: seriesKey
        ).isEmpty
    }

    /// Der Gruppen-Scope gehört zur Identität (Sprach-/Qualitätsvarianten bleiben getrennt);
    /// `nil` trifft den Ohne-Gruppe-Bucket — inklusive per CloudKit gesyncter Alt-Zeilen mit
    /// `""` (Fold-Regel siehe `foldedSeriesGroup`). DB-seitig über drei Bedingungen, der
    /// Gruppen-Vergleich läuft in Swift — eine vierte Predicate-Bedingung sprengt den
    /// Type-Checker (dokumentierte Klasse, Muster `SeriesDirectory.fetchEpisodes`); die
    /// Treffer-Menge EINER Serien-Identität ist winzig.
    private func seriesMatches(
        sourceID: UUID, groupTitle: String?, seriesKey: String
    ) throws -> [FavoriteChannel] {
        let kindRaw = ChannelKind.series.rawValue
        let matches = try modelContext.fetch(FetchDescriptor<FavoriteChannel>(
            predicate: #Predicate {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.seriesKey == seriesKey
            }
        ))
        return matches.filter { Self.foldedSeriesGroup($0.seriesGroupTitle) == groupTitle }
    }

    /// Test-Seam (intern, keine öffentliche API-Oberfläche): direktes Einfügen, um Duplikate zu
    /// simulieren, die im Produktionscode nur durch CloudKit-Sync-Konflikte entstehen können.
    func insertForTest(_ favorite: FavoriteChannel) throws {
        modelContext.insert(favorite)
        try modelContext.saveUnlessResetting()
    }

    /// Test-Seam (intern): Anzahl Treffer für die Duplikat-Räumungs-Prüfung.
    func matchCount(channelStreamID: String, sourceID: UUID, kind: ChannelKind) throws -> Int {
        try existingMatches(channelStreamID: channelStreamID, sourceID: sourceID, kind: kind).count
    }
}

private extension FavoriteRepository {
    /// Hält bei greifender Jugendschutz-Sperre die Katalog-Schreibklammer per Sofortversuch
    /// (`SourceWriteGate.withCatalogBracketIfFree`), damit kein paralleler Katalogimport das Urteil
    /// zwischen Lesung und Speichern entwerten kann (B-933). Ist die Klammer besetzt, liefert die
    /// Methode `nil` ohne zu warten und ohne zu schreiben. Ohne greifende Sperre entfällt die Klammer;
    /// ein zwischenzeitliches Sperren wird durch `performOrderedMutation(at:)` abgewiesen.
    func withCatalogBracketIfEnforcing<T>(
        sourceID: UUID, lockBox: ContentLockSnapshotBox,
        _ work: (ContentLockSnapshotBox.Reading, UInt64) throws -> T
    ) async throws -> T? {
        let resetEpoch = ActivityQuiesce.current.epoch
        let initial = lockBox.reading
        guard initial.snapshot.isEnforcing else {
            return try work(initial, resetEpoch)
        }
        SingleFavoriteProbe.current?.beforeCatalogBracket?()
        return try await SourceWriteGate.withCatalogBracketIfFree(sourceID: sourceID) {
            let fresh = lockBox.reading
            return try work(fresh, resetEpoch)
        }
    }

    /// Führt die Schreiboperation in der verbindlichen Sperrordnung aus (B-933): Reset-Tor außen
    /// (erhält `.resetInProgress` und `.resetIncomplete`), `ContentLockSnapshotBox.performOrderedMutation` innen.
    func performLockOrderedWrite(
        resetEpoch: UInt64, lockBox: ContentLockSnapshotBox, revision: UInt64,
        _ body: () throws -> Void
    ) throws -> Bool {
        SingleFavoriteProbe.current?.beforeOrderedWrite?()
        var entered = false
        try ActivityQuiesce.current.performGuardedWriteOrThrow(sinceEpoch: resetEpoch) {
            entered = try lockBox.performOrderedMutation(at: revision) {
                SingleFavoriteProbe.current?.insideOrderedWrite?()
                try body()
            }
        }
        return entered
    }

    /// Wie `performLockOrderedWrite`, prüft zusätzlich `accept()` synchron im angemeldeten Abschnitt.
    func performLockOrderedSet(
        resetEpoch: UInt64, lockBox: ContentLockSnapshotBox, revision: UInt64,
        accept: @Sendable () -> Bool,
        _ body: () throws -> Void
    ) throws -> SetOutcome {
        var outcome: SetOutcome = .declined
        _ = try performLockOrderedWrite(resetEpoch: resetEpoch, lockBox: lockBox, revision: revision) {
            guard accept() else { return }
            try body()
            outcome = .applied
        }
        return outcome
    }
}
