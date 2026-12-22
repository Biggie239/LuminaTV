import Foundation
import SwiftData
import IPTVModels

/// Selbstheilung des Serien-Verzeichnisses (B-425/B-503) — ausgelagert aus `SeriesDirectory.swift`
/// (B-528, T-007-Muster: file_length-Cap dieser Datei, reine Struktur-Aufteilung, keine
/// Verhaltensänderung). Läuft, wenn der Serienbestand der Quelle mit einer VERALTETEN Ableitung
/// gebaut wurde (`CachedSeriesDerivation`-Stempel fehlt oder ist kleiner als
/// `SeriesGrouping.derivationVersion`) — deckt beide Legacy-Fälle ab:
/// - vor B-425 importiert: Kanäle ohne `seriesKey`, kein Verzeichnis;
/// - mit B-425 importiert: Marker `S01 E01` nicht erkannt → voller Episodenname als
///   Schlüssel, eine Verzeichnis-Zeile pro Episode, keine Staffelnummern.
/// Die Ableitung wird deshalb IMMER neu gerechnet und überschreibt abweichende Kanal-Felder
/// (deterministische Funktion — für korrekte Bestände ein No-Op). Kanal-Scan gedeckelt in
/// Batches über die Serien-Teilmenge (Regel 7); Xtream-Quellen (kein `normalizedStreamKey`)
/// tragen keine M3U-Episoden und stempeln nur. Idempotent: Folgeaufrufe treffen den
/// Versions-Kurzschluss; ein frischer Import stempelt in `replaceSeriesDirectory` selbst.
///
/// **Bewusste Grenze:** Der Heal GRUPPIERT nur bereits als `.series`
/// klassifizierte Einträge neu — er KLASSIFIZIERT nicht um. Einträge, deren einziges
/// Serien-Signal der erst ab v2 erkannte Marker war (vor B-503 als `.vod`/`.live` einsortiert,
/// nur möglich ohne `/series/`-Pfad und ohne Serien-Gruppen-Präfix), bleiben bis zum nächsten
/// Quellen-Refresh im alten Kind: eine Lesezeit-Umklassifizierung müsste den KOMPLETTEN
/// M3U-Katalog aller Kinds scannen und Kind-Wechsel samt Gruppen-Verzeichnissen quer über
/// Live-/Film-/Serien-Tabs zur Laufzeit umbauen — unverhältnismäßig gegenüber dem Refresh,
/// der ohnehin vollständig neu klassifiziert (Design-Doc: „ein Quellen-Refresh heilt
/// ebenfalls vollständig"). Der belegte Gerätebestand ist pfad-klassifiziert und braucht
/// diese Umklassifizierung nicht.
extension ChannelCacheRepository {
    /// Öffentlich für Launch-/UI-Gating: `true`, wenn eine angestoßene Heilung dieser Quelle
    /// einen Voll-Scan der Serien-Teilmenge starten würde.
    public func needsSeriesDirectoryHeal(sourceID: UUID) throws -> Bool {
        try storedDerivationVersion(sourceID: sourceID) < SeriesGrouping.derivationVersion
    }

    /// Intern statt private: Einstiegspunkt für den `SeriesDirectoryHealCoordinator` und für
    /// `healSeriesDirectoryIfNeeded(sourceIDs:)` — das sind seit B-615 die **einzigen** beiden
    /// Auslöser. Lesepfade stoßen die Heilung nicht mehr an; der Bedarf des Favoriten-Pfads
    /// (ein gesyncter Serienfavorit darf auf einem Gerät mit
    /// Alt-Cache nicht unsichtbar bleiben) wird dort über den ausdrücklichen Aufruf gedeckt.
    ///
    /// `async` mit Yields zwischen Batches: der Kaltstart darf die Heilung nicht als einen
    /// ununterbrochenen SQL-Block abwarten (tvOS-Watchdog 0x8BADF00D); parallele Lese-Aufrufe
    /// auf demselben Store können zwischen Batches zum Zuge kommen.
    func healSeriesIfNeeded(sourceID: UUID) async throws {
        // Der Rederive-Pfad schreibt zwischen seinen Batches Kanäle und am Ende Verzeichnis,
        // Gruppen und Versionsstempel. Die gemeinsame Sperre umschließt deshalb den gesamten
        // Lebenszyklus, nicht nur den Abschluss-Commit: Der exklusive Legacy-Scan darf keine
        // seiner Offset-Seiten neben einer solchen Mutation lesen.
        try await CacheTableMutationGate.withSharedAccess {
            try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: sourceWriteGate) {
                try requireSourceRow(sourceID)
                try await healSeriesIfNeededWhileHoldingCacheGate(sourceID: sourceID)
            }
        }
    }

    private func healSeriesIfNeededWhileHoldingCacheGate(sourceID: UUID) async throws {
        // Import-Sperre (B-609): Während eines Imports ist der fehlende Stempel kein
        // Reparaturauftrag, sondern der Zwischenstand des laufenden Schreibens — der Import baut
        // das Verzeichnis am Ende selbst vollständig auf (Begründung: `ImportActivityRegistry`).
        //
        // Bewusst HIER und nicht nur im `SeriesDirectoryHealCoordinator`: Auch der öffentliche
        // Einstieg `healSeriesDirectoryIfNeeded(sourceIDs:)` umgeht den Coordinator. Ein Guard an
        // der Mutation trägt, einer am Auslöser nicht — genau daran ist die erste Fassung dieser
        // Sperre gescheitert. Mit B-615 sind die Lesepfade zwar keine Auslöser mehr, aber die
        // Zusicherung darf nicht daran hängen, WER hier ankommt.
        guard !ImportActivityRegistry.shared.isImporting(sourceID: sourceID) else { return }
        guard try storedDerivationVersion(sourceID: sourceID) < SeriesGrouping.derivationVersion else {
            return
        }

        // Token VOR dem Scan — siehe `ImportActivityRegistry.mayCommit`.
        let token = ImportActivityRegistry.shared.beginScan(sourceID: sourceID)
        // Einmal lesen, für Scan und alle drei Stempel (B-612) — wie beim Gruppen-Heal, und aus
        // demselben Grund: Was gescannt wurde, muss auch das sein, was gestempelt wird.
        let scannedGeneration = try ChannelFetch.activeGeneration(
            sourceID: sourceID, kind: .series, in: modelContext
        )
        let (order, builders) = try await rederiveSeriesChannels(
            sourceID: sourceID, scannedGeneration: scannedGeneration, token: token
        )

        // **Commit-Validierung**. Der Guard am
        // Anfang allein trägt nicht: Startet dieser Heal kurz VOR einem Import, kommt er durch —
        // und `rederiveSeriesChannels` gibt zwischen den Batches nach, läuft also über Minuten.
        // Ein direkt über `healSeriesDirectoryIfNeeded(sourceIDs:)` gestarteter Lauf steht zudem
        // nicht in der `inFlight`-Tabelle des Coordinators, `beginImport` kann ihn also gar nicht
        // abbrechen.
        //
        // Eine Momentaufnahme („läuft gerade ein Import?") reicht hier ebenfalls nicht: Ein
        // Import, der komplett INNERHALB des Scans lag, wäre am Ende vorbei — der Heal würde
        // dessen frisches Verzeichnis löschen, seine veralteten Bausteine schreiben und sie als
        // aktuell **stempeln**. Der Stempel macht es hier schlimmer als beim Gruppen-Heal: Er
        // blockiert jede künftige Selbstheilung. Deshalb der Token-Vergleich über das gesamte
        // Scan-Fenster (`ImportActivityRegistry.mayCommit`).
        guard ImportActivityRegistry.shared.mayCommit(token) else { return }

        // Idempotent-Schreiben wie `ChannelGroupDirectory.heal`: unmittelbar vor dem eigenen
        // Insert räumen — parallele Heiler desselben unversorgten Bestands erzeugen so keinen
        // doppelten Zeilensatz (Restfenster deckt die Lese-Sortierung stabil ab).
        // Nur die eigene Generation (B-612 PR 2) — Begründung ausführlich am Gruppen-Heal. Das
        // Schreibtor serialisiert den heutigen Pfad mit dem Import; die Eingrenzung schützt
        // weiterhin gegen Altbestände und künftige Aufrufer außerhalb dieses Lebenszyklus.
        // **Die vorhandenen Datums-Stempel VOR dem Löschen retten** (B-726, Bedeutung an
        // `CachedSeries.firstSeenAt`). Der Heal ist
        // kein Import: Er beobachtet keinen Zugang, sondern rechnet eine Ableitung neu. Er darf
        // deshalb keinen Stempel erfinden — täte er es, sprängen beim ersten Start nach einem
        // Update sämtliche Bestandsserien in der Datumssortierung nach oben. Was er kann, ist die
        // bereits belegten Zeitpunkte durch den Neuaufbau tragen; unbekannt bleibt `nil`, und das
        // heißt hier wie überall „war schon vor Beobachtungsbeginn da".
        let bisherigeStempel = try existingSeriesFirstSeen(
            sourceID: sourceID, generation: scannedGeneration
        )
        // B-908: Die neu aufgebauten Zeilen tragen ihre Titel-Kennung sofort — der Stempel des
        // Verzeichnisses bliebe sonst auf einem Stand stehen, dem die Spalte nicht mehr entspricht.
        let titleKeys = Self.directoryTitleKeys(
            displayTitles: order.map { builders[$0]?.displayTitle ?? "" }
        )
        // **Ab der ersten Vormerkung räumt jeder Fehlerpfad auf (B-908 A3).** Die Einfügungen,
        // der Gruppenaustausch und der Stempel liegen bis zum `save()` nur vorgemerkt im
        // langlebigen Kontext; ein werfender Abruf dazwischen ließe sie liegen, und ein
        // sachfremdes `save()` schriebe sie mit.
        do {
            // Löschen der alten Zeilen nur vorgemerkt, im selben `save()` wie der Neuaufbau.
            try markSeriesForDeletion(sourceID: sourceID, generation: scannedGeneration)
            for (offset, identity) in order.enumerated() {
                guard let builder = builders[identity] else { continue }
                modelContext.insert(
                    CachedSeries(
                        sourceID: sourceID, groupTitle: identity.groupTitle, seriesKey: identity.seriesKey,
                        displayTitle: builder.displayTitle,
                        sortTitle: TitleSanitizer.catalogTitle(builder.displayTitle, isLive: false),
                        logoURL: builder.logoURL,
                        episodeCount: builder.episodeCount, importOrder: offset,
                        // `?? nil` ist bewusst kein Rauschen: Der Wörterbuch-Zugriff liefert `Date??`,
                        // und beide leeren Fälle bedeuten hier dasselbe (kein Stempel).
                        firstSeenAt: bisherigeStempel[identity] ?? nil,
                        // Stempel des gescannten Bestands (B-612) — ohne ihn wären diese Zeilen für
                        // den Serien-Lesepfad unsichtbar und der Heal liefe endlos.
                        generation: scannedGeneration,
                        plot: builder.plot,
                        titleKey: titleKeys[offset]
                    )
                )
            }
            if !order.isEmpty {
                try refreshSeriesGroupCounts(
                    sourceID: sourceID, identities: order, scannedGeneration: scannedGeneration
                )
            }
            try stampDerivationVersion(sourceID: sourceID)
            try failBeforeGroupSaveForTest?()
            try modelContext.saveUnlessResetting()
        } catch {
            modelContext.rollback()
            throw error
        }
    }

    /// Batch-Scan über die M3U-Serien-Teilmenge der Quelle: rechnet die Ableitung neu, schreibt
    /// abweichende Kanal-Felder zurück und sammelt die Verzeichnis-Bausteine in der Reihenfolge
    /// ihrer ersten Sichtung. Zwischen-Save pro Batch (Muster `insertChannels`) hält den
    /// ungespeicherten Change-Set beim sechsstelligen Gerätebestand klein.
    private func rederiveSeriesChannels(
        sourceID: UUID, scannedGeneration: UUID?, token: ImportActivityScanToken
    ) async throws -> (order: [SeriesIdentity], builders: [SeriesIdentity: SeriesBuilder]) {
        // Deterministische Batch-Reihenfolge; der Verzeichnis-Aufbau erhält daraus die erste
        // Playlist-Position jeder Serie — Deskriptor samt Begründung in `ChannelFetch+Scans`.
        var descriptor = ChannelFetch.seriesRederiveScan(
            sourceID: sourceID, generation: scannedGeneration, limit: Self.healBatchSize
        )

        var order: [SeriesIdentity] = []
        var builders: [SeriesIdentity: SeriesBuilder] = [:]
        var offset = 0
        while true {
            try Task.checkCancellation()
            // Früher Ausstieg, sobald ein Import dazwischenkommt (B-609): Das Ergebnis
            // wäre am Commit ohnehin verworfen — hier spart es bei großen Beständen Minuten
            // Scan-Arbeit und, wichtiger, die Kanal-Rückschreibungen je Batch mitten in einen
            // laufenden Import hinein. Ein Guard, kein Messpunkt.
            guard ImportActivityRegistry.shared.mayCommit(token) else { break }
            descriptor.fetchOffset = offset
            let batch = try modelContext.fetch(descriptor)
            if batch.isEmpty { break }
            for channel in batch {
                let derivation = SeriesGrouping.derive(name: channel.name)
                applyDerivationIfChanged(derivation, to: channel)
                let identity = SeriesIdentity(
                    groupTitle: Self.foldEmptySeriesGroupTitle(channel.groupTitle),
                    seriesKey: derivation.seriesKey
                )
                if var builder = builders[identity] {
                    builder.episodeCount += 1
                    // B-528 Fall B (Heal-/Rederive-Pfad): dieselbe Nachtrage-Regel wie
                    // `replaceSeriesDirectory` — die erste gesichtete Episode entscheidet nicht
                    // endgültig über das Logo.
                    if builder.logoURL == nil, let logo = Self.nonEmptySeriesLogoURL(channel.logoURL) {
                        builder.logoURL = logo
                    }
                    if builder.plot == nil, let plot = Self.nonEmptySeriesPlot(channel.plot) {
                        builder.plot = plot
                    }
                    builders[identity] = builder
                } else {
                    order.append(identity)
                    builders[identity] = SeriesBuilder(
                        displayTitle: derivation.displayTitle,
                        logoURL: Self.nonEmptySeriesLogoURL(channel.logoURL), episodeCount: 1,
                        plot: Self.nonEmptySeriesPlot(channel.plot)
                    )
                }
            }
            try modelContext.saveUnlessResetting()
            offset += batch.count
            // Kooperativ: Watchdog-/Terminate-Fenster und andere Store-Leser zwischen Batches.
            await Task.yield()
        }
        return (order, builders)
    }

    /// Nur bei Abweichung schreiben — hält den Change-Set klein, wenn Teile des Bestands
    /// bereits korrekt abgeleitet waren.
    private func applyDerivationIfChanged(_ derivation: SeriesGrouping.Derivation, to channel: CachedChannel) {
        if channel.seriesKey != derivation.seriesKey {
            channel.seriesKey = derivation.seriesKey
        }
        if channel.seasonNumber != derivation.seasonNumber {
            channel.seasonNumber = derivation.seasonNumber
        }
        if channel.episodeNumber != derivation.episodeNumber {
            channel.episodeNumber = derivation.episodeNumber
        }
    }

    /// Batchgröße des Heal-Scans — gleicher Wert wie `replaceChannels`' Insert-Batches.
    private static let healBatchSize = 2000

    /// 0 = kein Stempel (Legacy-Bestand vor B-503).
    private func storedDerivationVersion(sourceID: UUID) throws -> Int {
        try existingDerivation(sourceID: sourceID)?.version ?? 0
    }

    /// Migrierte Gruppen-Zähler nachziehen: Bestands-Stores tragen
    /// `.series`-Gruppenzeilen mit EPISODEN-Zahlen (vor der Serien-Zähl-Regel gebaut) — nach
    /// dem Heal zählen sie Serien, wie ein frischer Import.
    private func refreshSeriesGroupCounts(
        sourceID: UUID, identities: [SeriesIdentity], scannedGeneration: UUID?
    ) throws {
        var seriesPerGroup: [String?: Int] = [:]
        for identity in identities {
            seriesPerGroup[identity.groupTitle, default: 0] += 1
        }
        // Ebenfalls nur die eigene Generation (B-612 PR 2) — siehe Gruppen-Heal. Löschen und
        // Neuanlage werden nur vorgemerkt; das `save()` des Aufrufers macht beides in einem Zug
        // sichtbar (B-908 F1a), und das Erkennungs-Urteil der Altzeilen wandert mit (A2).
        // Dritter Stempel desselben Laufs (B-612): ungestempelte Zeilen wären für den Lesepfad
        // unsichtbar.
        _ = try replaceGroupRowsPending(
            sourceID: sourceID, kind: .series, generation: scannedGeneration, counts: seriesPerGroup
        )
    }
}
