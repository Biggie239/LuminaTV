import Foundation
import SwiftData
import IPTVModels

/// **Der Episoden-Vergleich, der über den Serienzeitpunkt bekannter Serien entscheidet** (B-726
/// PR2, Umsetzungsschritte B/C/E). Ergänzt `ChannelCacheRepository+SeriesFirstSeen.swift`: Dort
/// entscheidet „stand die Serie schon im Verzeichnis?" — hier entscheidet „hat eine BEKANNTE Serie
/// eine eindeutig neue Episode bekommen?" (Produktregel 1). Die reine Regel-Auslegung liegt in
/// `SeriesEpisodeNewcomerComparison` (Schritt A); diese Datei liefert ihr die beiden Wörterbücher
/// und pflegt `CachedSeriesEpisodeMemory` außerhalb der atomaren Schreibphase. Der eigentliche
/// Schreibvorgang (neue Erinnerungszeilen, Anlaufzeit-Stempel) liegt in Phase ③ des
/// Katalog-Umschwenks (`ChannelCacheRepository+CatalogGenerations.swift`) und ist NICHT Teil
/// dieser Datei.
extension ChannelCacheRepository {

    /// Bündelt die restlichen Parameter des Umschwenks (SwiftLint `function_parameter_count`) —
    /// `stempel`/`serienStempel`/`jetzt` sind bereits VOR dem Umschwenk berechnet (derselbe
    /// Augenblick wie beim Titel-/Serien-Erst-Sichtungs-Stempel, Begründung dort).
    struct CatalogSwapInputs {
        let batchSize: Int
        let onBatch: (@Sendable (Int) -> Void)?
        let stempel: FirstSeenStamping?
        let serienStempel: SeriesFirstSeenStamping?
        let jetzt: Date
    }

    /// Der Katalog-Umschwenk des ungescopten (M3U-)Replace, verdrahtet mit dem Episoden-Vergleich
    /// (B-726 PR2, Schritte B–D) — ausgelagert aus `replaceChannelsLocked`
    /// (`ChannelCacheRepository.swift`, T-007-Muster: SwiftLint `function_body_length`), reine
    /// Struktur-Aufteilung, keine Verhaltensänderung.
    func swapCatalogGenerationWithEpisodeMemory(
        sourceID: UUID, _ channels: [CachedChannelDTO], playlistIdentity: String?,
        inputs: CatalogSwapInputs
    ) throws {
        // `_ =`: `write` gibt den Episoden-Vergleich als Kanal zu `episodeMemoryWrite` zurück
        // (siehe Parameter-Doku an `withCatalogGenerationSwap`) — der Aufrufer braucht das
        // Ergebnis nicht mehr.
        // B-893 PR 3: Der ungescopte Umschwenk ist immer auch ein Live-Umschwenk — die Flagge wird
        // hier mit gesetzt, auch zurück auf `false`.
        let hasChannelNumbers = Self.containsLiveChannelNumbers(channels)
        _ = try withCatalogGenerationSwap(
            sourceID: sourceID,
            scopedKind: nil,
            metaUpdate: { meta in
                self.applyCatalogSwapMetaUpdate(meta, playlistIdentity: playlistIdentity, jetzt: inputs.jetzt)
                meta.liveHasChannelNumbers = hasChannelNumbers
            },
            // B-726 PR2, Schritt D: Der Verschwunden-Diff entsteht vollständig in Phase ② (`write`
            // unten) und kommt hier über den Rückgabewert von `write`
            // an — NICHT über eine gemeinsam eingefangene `var`. Zwei escaping Closures, die
            // dieselbe lokale Variable mutieren, meldet Swift 6 als potenzielles Datenrennen
            // (`SendingRisksDataRace`), obwohl beide nachweislich sequenziell im selben
            // Aktor-Aufruf laufen — der Rückgabewert ist der Region-saubere Kanal dafür.
            episodeMemoryWrite: { (episodeComparison: SeriesEpisodeNewcomerComparison.Result?) in
                self.writeVanishedEpisodeMemory(
                    sourceID: sourceID, episodeComparison, jetzt: inputs.jetzt
                )
            },
            write: { generation in
                try self.writeChannelsGroupsAndSeriesDirectory(
                    sourceID: sourceID, channels, playlistIdentity: playlistIdentity,
                    generation: generation, inputs: inputs
                )
            }
        )
    }

    /// Phase ③, `metaUpdate` — Fingerabdruck und Anlaufzeit-Stempel am selben Meta-Satz.
    ///
    /// **Playlist-Wechsel-Erkennung lokal, an genau der Stelle, die sie braucht**
    /// (Korrektur der ersten Fassung): `meta.playlistIdentityDigest` trägt
    /// hier noch den Wert VOR diesem Import (`consolidatedSourceMeta` liefert dieselbe Zeile, die
    /// auch `episodeMemoryComparability` in Phase ① gelesen hätte) — ein Vergleich mit dem neuen
    /// Wert genügt, ohne das Ergebnis von Phase ① eigens bis hierher durchzureichen. Das vermeidet
    /// die verbotene gemeinsam eingefangene `var` zwischen zwei escaping Closures (`metaUpdate` und
    /// `episodeMemoryWrite`) ebenso wie einen zusätzlichen Parameter, der nur für diesen einen Fall
    /// existierte.
    private func applyCatalogSwapMetaUpdate(
        _ meta: CachedSourceMeta, playlistIdentity: String?, jetzt: Date
    ) {
        let vorherigerAbdruck = meta.playlistIdentityDigest
        // `nil` heißt „unbekannt" und lässt den gespeicherten Abdruck stehen. Ein Überschreiben
        // mit „weiß ich nicht" wäre schlechter als gar nichts: Es machte aus einer belegten
        // Herkunft eine unbelegte.
        if let playlistIdentity {
            meta.playlistIdentityDigest = playlistIdentity
        }
        let playlistWechsel = playlistIdentity != nil
            && vorherigerAbdruck != nil && vorherigerAbdruck != playlistIdentity
        if playlistWechsel {
            // Die Anlaufzeit gilt je PLAYLIST, nicht je Quelle — ohne
            // diesen Neustart gälte die Anlaufzeit der ALTEN Playlist sofort weiter, während die
            // Erinnerung der NEUEN gerade erst bei null anfängt (Begründung an
            // `CachedSourceMeta.episodeMemoryTrackedSinceDate`). Bedingungslos überschrieben, nicht
            // nur „wenn noch fehlend" — ein Wechsel setzt IMMER neu auf, unabhängig vom Stand der
            // alten Anlaufzeit.
            meta.episodeMemoryTrackedSinceDate = jetzt
        } else if meta.episodeMemoryTrackedSinceDate == nil {
            // B-726 PR2, Schritt C: einmalig, wenn noch fehlend (Nutzerentscheid 2026-08-23,
            // strenge Lesart).
            meta.episodeMemoryTrackedSinceDate = jetzt
        }
    }

    /// Phase ③, `episodeMemoryWrite` — nur einfügen, nie löschen (Begründung an
    /// `CachedSeriesEpisodeMemory`) — Wiederaufgetauchtes läuft über die Räumung aus Schritt E
    /// aus. Beim Aussetzen (`suspended`) bleibt die Erinnerung unverändert.
    private func writeVanishedEpisodeMemory(
        sourceID: UUID, _ episodeComparison: SeriesEpisodeNewcomerComparison.Result?, jetzt: Date
    ) {
        guard let episodeComparison, episodeComparison.suspended == false else { return }
        for (identity, seriesKey) in episodeComparison.vanished {
            modelContext.insert(CachedSeriesEpisodeMemory(
                sourceID: sourceID, episodeIdentity: identity, seriesKey: seriesKey, lastSeenAt: jetzt
            ))
        }
    }

    /// Phase ②, `write` — Bekannt-Menge lesen und mit dem Import vergleichen (NUR wenn der
    /// Playlist-Fingerabdruck stimmt; sonst bleibt das Ergebnis `nil`: kein Stempel, keine
    /// Erinnerungszeile, reiner Ausgangsbestand, Produktregel 5), Kanäle/Gruppen/Verzeichnis
    /// schreiben, das Vergleichsergebnis für Phase ③ zurückgeben.
    private func writeChannelsGroupsAndSeriesDirectory(
        sourceID: UUID, _ channels: [CachedChannelDTO], playlistIdentity: String?,
        generation: UUID, inputs: CatalogSwapInputs
    ) throws -> SeriesEpisodeNewcomerComparison.Result? {
        var episodeComparison: SeriesEpisodeNewcomerComparison.Result?
        if case .comparable(let previousGeneration) = try episodeMemoryComparability(
            sourceID: sourceID, playlistIdentity: playlistIdentity
        ) {
            let known = try knownSeriesEpisodeIdentities(sourceID: sourceID, generation: previousGeneration)
            try Task.checkCancellation()
            let imported = Self.importedSeriesEpisodeIdentities(channels)
            episodeComparison = SeriesEpisodeNewcomerComparison.compare(
                visible: known.visible, remembered: known.remembered, imported: imported,
                thresholds: Self.episodeMassThresholds
            )
        }
        try insertChannels(
            channels, sourceID: sourceID, generation: generation,
            batchSize: inputs.batchSize, onBatch: inputs.onBatch, firstSeen: inputs.stempel
        )
        // Ungescopt: `channels` kann gemischte `kind`-Werte tragen (M3U-Import, B-415-Heuristik) —
        // die Gruppen-Tabelle wird für ALLE Kinds dieser Quelle neu aufgebaut, analog zum
        // Kanal-Replace (siehe `replaceChannelGroups`-Doc).
        try replaceChannelGroups(sourceID: sourceID, scopedKind: nil, channels: channels, generation: generation)
        // B-726 PR2, Schritt C: Die Anlaufzeit ist noch der Wert VOR der `metaUpdate`-Zuweisung
        // (die erst in Phase ③ läuft) — exakt richtig: Der erste Import unter der neuen Regel darf
        // noch nicht stempeln, er startet die Anlaufzeit erst für den nächsten.
        let gracePeriodElapsed = try isEpisodeMemoryGracePeriodElapsed(sourceID: sourceID, now: inputs.jetzt)
        let newcomerSeriesKeys = (episodeComparison?.suspended == false) ? episodeComparison?.newcomerSeriesKeys ?? [] : []
        // B-425: Serien-Verzeichnis synchron mitpflegen (siehe `SeriesDirectory.swift`).
        try replaceSeriesDirectory(
            sourceID: sourceID, scopedKind: nil, channels: channels, generation: generation,
            firstSeen: inputs.serienStempel,
            newcomerSeriesKeys: newcomerSeriesKeys, gracePeriodElapsed: gracePeriodElapsed
        )
        return episodeComparison
    }

    /// Ob der Playlist-Fingerabdruck dieser Quelle mit dem laufenden Import übereinstimmt — und
    /// wenn nicht, ob das an einem echten Playlist-WECHSEL liegt (gespeicherter Abdruck vorhanden,
    /// aber ein anderer) oder schlicht daran, dass noch nie einer gespeichert wurde (Erstimport,
    /// Bestand vor B-708/B-726). Nur der erste Fall lässt den Episoden-Vergleich aus (Phase ②) UND
    /// startet die Anlaufzeit neu (Phase ③, `applyCatalogSwapMetaUpdate`); der zweite ist schlicht
    /// nicht vergleichbar. Keiner der beiden Fälle räumt die Erinnerung — das übernimmt
    /// ausschließlich die Ablauf-Räumung (`pruneExpiredSeriesEpisodeMemory`).
    enum EpisodeMemoryComparability: Equatable {
        /// Fingerabdruck stimmt überein — der Vergleich mit dem Vorbestand ist aussagekräftig.
        case comparable(generation: UUID?)
        /// Kein Fingerabdruck bekannt (Erstimport oder unbekannter `playlistIdentity`-Wert) —
        /// nicht vergleichbar, aber auch kein Wechsel.
        case unknown
        /// Ein anderer Fingerabdruck war gespeichert — echter Playlist-Wechsel.
        case playlistChanged
    }

    /// Dieselbe Fingerabdruck-Prüfung wie `seriesFirstSeenStamps`/`firstSeenStamps`, eigenständig
    /// gehalten (Muster der beiden Geschwister-Dateien: jede Frage dieser Klasse liest ihren
    /// eigenen kleinen Meta-Zugriff, statt eine gemeinsame Abstraktion zu erzwingen, die drei
    /// unterschiedliche Rückgabewerte verwischen würde).
    func episodeMemoryComparability(
        sourceID: UUID, playlistIdentity: String?
    ) throws -> EpisodeMemoryComparability {
        guard let playlistIdentity else { return .unknown }
        // **Fingerabdruck und Seriengeneration aus DERSELBEN Zeile** (B-939): die Zeile
        // der gewählten Serien-Generation (`SourceMetaSelection`). Der Fingerabdruck belegt damit genau
        // den Bestand, dessen Episoden verglichen werden. Der Fingerabdruck der jüngsten Zeile neben der
        // Generation einer älteren hätte den Bestand einer anderen Playlist als vergleichbar gelten
        // lassen. Ohne belegte Zeile oder Fingerabdruck: `.unknown`, der Vergleich wird ausgesetzt.
        guard let zeile = try SourceMetaSelection.selectMetaRow(
            for: .catalog(.series), sourceID: sourceID, in: modelContext
        ) else { return .unknown }
        guard let stored = zeile.playlistIdentityDigest else { return .unknown }
        guard stored == playlistIdentity else { return .playlistChanged }
        return .comparable(generation: zeile.activeChannelGeneration(for: .series))
    }

    /// Die beiden Eingabe-Wörterbücher des Episoden-Vergleichs — **bewusst getrennt, nicht
    /// verschmolzen** (Begründung ausführlich an
    /// `SeriesEpisodeNewcomerComparison`): Eine verschmolzene Menge ließe `vanished` bei jedem
    /// Import einer dauerhaft fehlenden Episode eine neue Zeile erzeugen und die Erinnerungsfrist nie
    /// ablaufen.
    struct KnownSeriesEpisodeIdentities {
        /// Episoden-Identität → Bindung des SICHTBAREN Katalogs (Serie + optionale S/E).
        let visible: [String: SeriesEpisodeNewcomerComparison.EpisodeBinding]
        /// Episoden-Identität → zuletzt bekannte Bindung der noch gültigen Erinnerungszeilen
        /// (Schritt E hat abgelaufene bereits vor diesem Aufruf geräumt). Staffel/Folge fehlen hier —
        /// die Erinnerung speichert sie nicht.
        let remembered: [String: SeriesEpisodeNewcomerComparison.EpisodeBinding]
    }

    /// Liest die beiden Eingabe-Wörterbücher des Episoden-Vergleichs (Umsetzungsschritt B).
    /// Episoden ohne `normalizedStreamKey` fehlt die stabile Identität aus Produktregel 4 — sie
    /// tragen zu keinem der beiden Wörterbücher bei und bekommen nie eine Erinnerungszeile.
    func knownSeriesEpisodeIdentities(
        sourceID: UUID, generation: UUID?
    ) throws -> KnownSeriesEpisodeIdentities {
        var visible: [String: SeriesEpisodeNewcomerComparison.EpisodeBinding] = [:]
        let descriptor = ChannelFetch.seriesEpisodeIdentityScan(sourceID: sourceID, generation: generation)
        for zeile in try modelContext.fetch(descriptor) {
            try Task.checkCancellation()
            guard let identity = zeile.normalizedStreamKey, let seriesKey = zeile.seriesKey else { continue }
            visible[identity] = SeriesEpisodeNewcomerComparison.EpisodeBinding(
                seriesKey: seriesKey,
                seasonNumber: zeile.seasonNumber,
                episodeNumber: zeile.episodeNumber
            )
        }
        var remembered: [String: SeriesEpisodeNewcomerComparison.EpisodeBinding] = [:]
        let memoryDescriptor = FetchDescriptor<CachedSeriesEpisodeMemory>(
            predicate: #Predicate { $0.sourceID == sourceID }
        )
        for zeile in try modelContext.fetch(memoryDescriptor) {
            try Task.checkCancellation()
            remembered[zeile.episodeIdentity] = SeriesEpisodeNewcomerComparison.EpisodeBinding(
                seriesKey: zeile.seriesKey
            )
        }
        return KnownSeriesEpisodeIdentities(visible: visible, remembered: remembered)
    }

    /// Import-Menge für den Episoden-Vergleich — aus den ohnehin im Speicher liegenden DTOs, kein
    /// Extra-Scan (Muster `replaceSeriesDirectory`). Episoden ohne `normalizedStreamKey` oder ohne
    /// `seriesKey` fehlt die stabile Identität bzw. Zuordnung; sie bleiben außen vor (Produktregel
    /// 4 — lieber übersehen als falsch hervorheben).
    static func importedSeriesEpisodeIdentities(
        _ channels: [CachedChannelDTO]
    ) -> [String: SeriesEpisodeNewcomerComparison.EpisodeBinding] {
        var imported: [String: SeriesEpisodeNewcomerComparison.EpisodeBinding] = [:]
        for dto in channels where dto.kind == .series {
            guard let identity = dto.normalizedStreamKey, let seriesKey = dto.seriesKey else { continue }
            imported[identity] = SeriesEpisodeNewcomerComparison.EpisodeBinding(
                seriesKey: seriesKey,
                seasonNumber: dto.seasonNumber,
                episodeNumber: dto.episodeNumber
            )
        }
        return imported
    }

    /// `true`, sobald die Episoden-Erinnerung dieser Quelle mindestens 3 Tage geführt wird
    /// (Nutzerentscheid 2026-09-16, verkürzt von 30 Tagen — siehe `CachedSourceMeta
    /// .episodeMemoryTrackedSinceDate`). Vor dem ersten Stempel dieser Art (`nil`) ist die
    /// Anlaufzeit nicht abgelaufen.
    func isEpisodeMemoryGracePeriodElapsed(sourceID: UUID, now: Date) throws -> Bool {
        // Die Anlaufzeit gilt je Playlist (Fingerabdruck) und gehört damit zur Zeile der Serien-Generation
        // (B-939): dieselbe Wahl wie `episodeMemoryComparability`.
        guard let trackedSince = try SourceMetaSelection.selectMetaRow(
            for: .catalog(.series), sourceID: sourceID, in: modelContext
        )?.episodeMemoryTrackedSinceDate
        else { return false }
        return now.timeIntervalSince(trackedSince) >= Self.episodeMemoryGracePeriod
    }

    /// **Phase ① des Katalog-Umschwenks, außerhalb der Transaktion** (Umsetzungsschritt E) — vor
    /// dem Staging, Store-Level-Delete über den vorhandenen `[sourceID, lastSeenAt]`-Index: nur die
    /// abgelaufenen Zeilen räumen (`lastSeenAt` älter als 3 Tage, Produktregel 3).
    ///
    /// **Kein Playlist-spezifisches Verhalten mehr hier (vormals
    /// `maintainSeriesEpisodeMemoryBeforeImport`).** Die erste Fassung räumte bei einem erkannten
    /// Playlist-Wechsel sofort die GESAMTE Erinnerung der Quelle — außerhalb der Transaktion, mit
    /// eigenem `save()`, VOR dem Umschwenk. Scheiterte der Import danach, blieb der alte Katalog
    /// sichtbar, seine Erinnerung war aber schon weg: genau der unwiderrufliche Verlust, den PR 2
    /// verhindern soll.
    ///
    /// Der Fix nimmt das Räumen ersatzlos heraus, statt es nur zu verschieben (Phase ③ darf laut
    /// `withCatalogGenerationSwap` kein `delete(model:where:)` enthalten — Store-Level, nicht Teil
    /// der Transaktion, und ein zeilenweises Löschen dort wäre unbegrenzt viel Arbeit im
    /// Millisekunden-Umschwenk). Das ist folgenlos: Eine Erinnerungszeile kann **ausschließlich**
    /// bewirken, dass eine Identität als bekannt gilt — sie kann also nur einen Stempel
    /// VERHINDERN, nie einen erzeugen (die sichere Fehlerrichtung aus Produktregel 4). Zeilen der
    /// alten Playlist richten deshalb keinen Schaden an:
    /// - Kollidiert eine Identität mit der neuen Playlist, ist es dieselbe Stream-Adresse — dann
    ///   ist „bekannt" sogar richtig.
    /// - Kollidiert sie nicht, ist die Zeile wirkungslos und läuft binnen 3 Tagen über diese
    ///   Räumung aus wie jede andere abgelaufene Zeile auch.
    ///
    /// Die Anlaufzeit startet bei einem Playlist-Wechsel weiterhin neu — das passiert jetzt in
    /// Phase ③ (`applyCatalogSwapMetaUpdate`), im selben `save()` wie der Umschwenk selbst, statt
    /// hier außerhalb der Transaktion.
    ///
    /// Nur relevant für den ungescopten (M3U-)Replace — die kind-gescopte Xtream-Überladung
    /// bleibt unangetastet, dieselbe Begründung wie beim Serien-Verzeichnis selbst (Xtream-Serien
    /// tragen kein `normalizedStreamKey`).
    func pruneExpiredSeriesEpisodeMemory(sourceID: UUID, now: Date) throws {
        let cutoff = now.addingTimeInterval(-Self.episodeMemoryRetention)
        try modelContext.delete(
            model: CachedSeriesEpisodeMemory.self,
            where: #Predicate { $0.sourceID == sourceID && $0.lastSeenAt < cutoff }
        )
        try modelContext.saveUnlessResetting()
    }

    /// 3 Tage — Produktregel 3, wortgleich die Toleranzfrist der Anlaufzeit (Nutzerentscheid
    /// 2026-09-16, zuvor 30 Tage / 2026-08-23).
    static let episodeMemoryGracePeriod: TimeInterval = 3 * 24 * 60 * 60
    /// Dieselbe Frist, als Räumungs-Schwelle gelesen (Umsetzungsschritt E).
    static let episodeMemoryRetention: TimeInterval = episodeMemoryGracePeriod

    /// Die vier Regel-7-/Massen-Neuzugang-/Deckel-Werte, gebündelt für
    /// `SeriesEpisodeNewcomerComparison.compare(visible:remembered:imported:thresholds:)`:
    /// - `massThresholdMinimumKnown` (Regel 7): erst ab dieser Bekannt-Menge greifen die beiden
    ///   relativen Schwellen unten.
    /// - `massDropSurvivalFraction` (Regel 7): bleibt weniger als dieser Anteil des Vorbestands im
    ///   Import erhalten, wird ausgesetzt.
    /// - `massArrivalUnknownFraction` (Spiegelregel, Nutzerentscheid 2026-08-22): sind mehr als
    ///   dieser Anteil des Imports unbekannt, wird ebenfalls ausgesetzt.
    /// - `absoluteVanishedCap` (2026-08-23): absoluter Verschwunden-Deckel je
    ///   Lauf, dieselbe Größenordnung wie `firstSeenStampLimit`/`seriesFirstSeenStampLimit`.
    static let episodeMassThresholds = SeriesEpisodeNewcomerComparison.Thresholds(
        massThresholdMinimumKnown: 1_000,
        massDropSurvivalFraction: 0.2,
        massArrivalUnknownFraction: 0.8,
        absoluteVanishedCap: 100_000
    )
}
