import Foundation
import IPTVEPG
import IPTVModels
import IPTVPlayback
import IPTVSync

/// **„Laufende Sendung von vorn" (B-891, PR 3: Neuabruf-Weg K4a).**
///
/// Ein Sitzungszustand, kein neues `PlayableItem` (Plan K1): Die Identität bleibt der Live-Sender,
/// `currentItem.kind` bleibt `.live`. Damit gelten ohne Zusatzcode Jugendschutz, kein
/// Weiterschauen-Eintrag, kein Anbieter-Warten und der Live-Startwächter.
///
/// **Jeder Dateiwechsel ist ein neuer Wiedergabeversuch** (`resolveAttempt += 1`, Plan K4a): Start
/// von vorn, Sprung außerhalb der Datei, Dateiende (nächster Abschnitt), vorzeitiges Ende und
/// zurück zu Live. Sprünge INNERHALB der geladenen Datei gehen direkt an die Engine (Position).
/// Anschluss (PR 3b) und Vorausladen (PR 3c) wohnen in eigenen Dateien; ohne sie gilt dieser Weg.
///
/// **Keine Adresse verlässt den Arbeitsspeicher** (ADR 0002): Die Archiv-Adresse trägt die
/// Zugangsdaten im Pfad; sie wird weder gespeichert noch protokolliert.
extension PlayerSessionModel {
    // MARK: - Abhängigkeiten

    /// Was die Sitzung für das Archiv von außen braucht. Programm und Serverzeitzone liest sie
    /// selbst aus dem lokalen Katalog (`modelContainer`, Plan K6).
    public struct ArchiveAccess: Sendable {
        /// Die Build-Entscheidung (`ArchivePlaybackReleaseGate`). `false` → kein Angebot und keine
        /// einzige Lesung von Programm oder Zeitzone.
        let isOffered: Bool
        /// Wanduhr für Angebot, Abschnitte und die Anzeige-Uhr — im Test kontrolliert.
        let now: @Sendable () -> Date
        let resolveURL: @Sendable (PlayableItem, SourceSnapshot, Date, Int, TimeZone) async throws -> URL

        init(
            isOffered: Bool,
            now: @escaping @Sendable () -> Date,
            resolveURL: @escaping @Sendable (PlayableItem, SourceSnapshot, Date, Int, TimeZone) async throws -> URL
        ) {
            self.isOffered = isOffered
            self.now = now
            self.resolveURL = resolveURL
        }

        /// Der Produktionsweg: Gate, Systemuhr, Archivauflösung des geteilten Resolvers.
        public static let live = ArchiveAccess(
            isOffered: ArchivePlaybackReleaseGate.isOfferedInThisBuild,
            now: { Date() },
            resolveURL: { item, source, start, minutes, timeZone in
                try await PlayerSessionModel.sharedResolver.resolveArchiveStream(
                    item: item, source: source, start: start, durationMinutes: minutes,
                    serverTimeZone: timeZone
                )
            }
        )
    }

    // MARK: - Werte für die Oberfläche

    /// Das Angebot „Von vorn" für den gerade laufenden Live-Sender.
    public struct ArchiveOffer: Sendable, Equatable {
        public let streamID: String
        public let programme: ArchiveAvailability.Programme
        /// Titel der Sendung aus dem EPG — die Oberfläche zeigt ihn eingefroren (PR 4/5).
        public let programmeTitle: String
        let serverTimeZone: TimeZone
    }

    /// Die zeitversetzte Wiedergabe. `nil` in `archivePlayback` heißt Live.
    public struct ArchivePlayback: Sendable, Equatable {
        public let streamID: String
        /// Die beim Start eingefrorene Sendung — ihre Zeitleiste ändert sich danach nicht mehr.
        public let programme: ArchiveAvailability.Programme
        /// Titel der eingefrorenen Sendung; ändert sich wie die Zeitleiste nicht mehr.
        public let programmeTitle: String
        /// Der Abschnitt (die Datei), den der laufende Versuch spielt.
        public internal(set) var segment: ArchiveTimeline.Segment
        /// Wechselt mit jedem Übergang und jedem Sprung; entwertet gesammelte Sprünge.
        var generation = 0
        /// Neuabrufe ohne Fortschritt erkennen — überlebt die Versuche (keine Schleife).
        var history = ArchiveTimeline.RefetchHistory()
        let serverTimeZone: TimeZone
        /// Sekunden in der Datei, die nach dem ersten Bild angesprungen werden (Rest unter 60 s
        /// nach einem Neuabruf oder ein Sprung, bevor das Bild da war).
        var pendingStartOffset: TimeInterval?
        /// Ziel des letzten Sprungs in diesem Abschnitt — beim Ende maßgeblich (Plan 10.5).
        var lastSeekTarget: Date?
        /// Die Landung dieses Sprungs ist durch eine passende Positionsprobe belegt. Nur eine
        /// beobachtete Landung entwertet das Sprungziel — ein Zeitablauf allein nie.
        var seekLanded = false
        /// Ob der laufende Abschnitt schon ein erstes Bild hatte (trennt `archiveUnavailable` vom
        /// vorzeitigen Ende).
        var didShowFirstImage = false
        /// Der Versuch (`playbackAttemptID`), der diesen Abschnitt spielt. `nil` zwischen Übergang
        /// und Aufbau: Meldungen der abgelösten Engine zählen dann nicht — ein Nachzügler-Ende darf
        /// nie als Ende des neuen Abschnitts gelten.
        var attemptID: Int?
        /// Anker der eigenen Uhr seit dem letzten Sprung (Plan 13).
        var clock: ArchivePlaceClock
    }

    /// Die Stelle in der Sendung für die Anzeige (PR 4/5 lesen sie): Sekunden ab Sendungsbeginn
    /// und die Sendungslänge.
    public struct ArchivePosition: Sendable, Equatable {
        public let offset: TimeInterval
        public let programmeDuration: TimeInterval
    }

    /// Koordinationszustand ohne Anzeigewert (`@ObservationIgnored` in der Sitzung).
    struct ArchiveRuntime {
        var seekCollectTask: Task<Void, Never>?
        var collectedTarget: Date?
        var placeTask: Task<Void, Never>?
        var offerTask: Task<Void, Never>?
        /// Zuletzt belegte Stelle, gebunden an den Versuch, der sie gemessen hat.
        var lastPlace: (attemptID: Int, place: Date)?
        /// Welcher Abschnitt für welchen Versuch aufgelöst wurde — nur ein passender Versuch bindet.
        var resolvedSegment: (attemptID: Int, segment: ArchiveTimeline.Segment)?
        /// F3: Sender, deren Abschnitt ohne erstes Bild scheiterte — bis zum Schließen kein Angebot.
        var refusedStreamIDs: Set<String> = []
        /// Was der nächste Versuch vom Vorgänger übernimmt; nur ein Archiv-Übergang setzt es.
        var carryOver: ArchiveCarryOver?
        /// Anschluss im laufenden Versuch (PR 3b, `PlayerSessionModel+ArchiveSeamless.swift`).
        var seamless = ArchiveSeamlessRuntime()
        var pendingAnnouncement: PendingArchiveAnnouncement?
    }

    /// Bildformat und ausdrückliche Pause-Absicht über einen Neuabruf hinweg (Plan 9.1, 10.2).
    /// Die Spurwahl fällt auf die Vorgabe zurück — bekannte Grenze von K4a.
    struct ArchiveCarryOver {
        let gravity: VideoGravity
        let startsPaused: Bool
    }

    /// Eigene Uhr der Anzeige: VLCs Zeit stimmt nach einem Positionssprung nicht (M0, bis zu 47 s
    /// daneben). Maßgeblich ist die Position × Abschnittslänge; bis sie nach einem Sprung beim
    /// Ziel angekommen ist (höchstens `landingWindow`), zeigt die Anzeige die eigene Uhr.
    struct ArchivePlaceClock: Sendable, Equatable {
        static let landingTolerance: TimeInterval = 5
        static let landingWindow: TimeInterval = 10
        /// Sekunden in der Datei am Anker.
        let anchorOffset: TimeInterval
        let anchoredAt: Date
        /// Der Anker ist ein Sprungziel, das VLC erst noch erreichen muss. Ein Anker ohne Sprung
        /// (erstes Bild am Dateianfang) vertraut der Position sofort.
        var awaitsLanding = true

        /// Sekunden in der Datei. `isAdvancing` nur, solange die Engine spielt; im Landungsfenster
        /// ist das eine Näherung (eine Pause darin zählt die bis dahin gelaufene Zeit nicht).
        func offset(
            fraction: Double?, segmentDuration: TimeInterval, now: Date, isAdvancing: Bool
        ) -> TimeInterval {
            let sinceAnchor = max(0, now.timeIntervalSince(anchoredAt))
            let own = anchorOffset + (isAdvancing ? sinceAnchor : 0)
            var value = own
            if let fraction, fraction.isFinite, fraction > 0, fraction <= 1.01 {
                let fromFile = fraction * segmentDuration
                if !awaitsLanding || sinceAnchor >= Self.landingWindow
                    || abs(fromFile - own) <= Self.landingTolerance {
                    value = fromFile
                }
            }
            return min(max(value, 0), segmentDuration)
        }

        /// Passt diese Positionsprobe zum Sprung am Anker (Ziel plus seither gelaufene Zeit)? Ohne
        /// offenen Sprung immer. Kein Zeitfenster: Das Landungsfenster gilt nur für die Anzeige,
        /// es ist kein Beleg einer Landung.
        func matchesSeekTarget(fraction: Double?, segmentDuration: TimeInterval, now: Date) -> Bool {
            guard awaitsLanding else { return true }
            guard let fraction, fraction.isFinite, fraction > 0, fraction <= 1.01 else { return false }
            let sinceAnchor = max(0, now.timeIntervalSince(anchoredAt))
            return abs(fraction * segmentDuration - (anchorOffset + sinceAnchor)) <= Self.landingTolerance
        }
    }

    // MARK: - Anzeige

    // `archivePosition` wohnt bei den übrigen Werten der Bedienung (`+ArchiveControls.swift`).
    func archiveNow() -> Date { dependencies?.archive.now() ?? Date() }

    // MARK: - Angebot (Plan K6)

    /// Berechnet das Angebot für den laufenden Sender neu. Ohne Gate, ohne Archivtage, ohne
    /// Xtream-Quelle, nach einem Fehlschlag (F3) oder im Archiv: kein Angebot und keine Lesung.
    /// Die Oberfläche (PR 4/5) ruft das im Takt; die Sitzung selbst beim ersten Live-Bild und nach
    /// einem Senderwechsel.
    public func refreshArchiveOffer() async {
        let item = currentItem
        guard let dependencies, dependencies.archive.isOffered, archivePlayback == nil,
              item.kind == .live, item.archiveDays > 0,
              !archiveRuntime.refusedStreamIDs.contains(item.streamID),
              let source, source.kind == .xtream,
              let lookup = item.epgChannelLookup else {
            clearArchiveOffer()
            return
        }
        let sourceID = item.sourceID ?? source.id
        let now = dependencies.archive.now()
        let container = dependencies.modelContainer
        // Lesungen aus losgelösten Aufgaben, nie auf dem Hauptthread (Muster `PlayerNowNextCache`).
        let identifier = await Task.detached(priority: .userInitiated) {
            try? await ChannelCacheRepository.makeBackground(modelContainer: container)
                .storedServerTimeZoneID(sourceID: sourceID)
        }.value
        // B-905 (Plan §4.3, §13): Das Archiv liest nur den eigenen Bestand über den heutigen Pfad —
        // eine externe EPG-Quelle ändert das Archiv-Angebot nie.
        let running = await Task.detached(priority: .userInitiated) {
            try? await ProgrammeStore.makeBackground(modelContainer: container)
                .ownStoreNowNext(lookup: lookup, sourceID: sourceID, at: now).now
        }.value
        // Ein Senderwechsel oder Archivstart während der Lesung macht das Ergebnis wertlos.
        guard !Task.isCancelled, currentItem == item, archivePlayback == nil else { return }
        let timeZone = identifier.flatMap(TimeZone.init(identifier:))
        let programme = running.map { ArchiveAvailability.Programme(start: $0.start, end: $0.stop) }
        let decision = ArchiveAvailability.evaluate(
            archiveDays: item.archiveDays, programme: programme,
            serverTimeZoneKnown: timeZone != nil, now: now
        )
        guard decision == .offered, let programme, let timeZone else {
            clearArchiveOffer()
            return
        }
        let offer = ArchiveOffer(
            streamID: item.streamID, programme: programme, programmeTitle: running?.title ?? "",
            serverTimeZone: timeZone
        )
        if archiveOffer != offer { archiveOffer = offer }
    }

    /// Nach dem ersten Live-Bild und nach einem Senderwechsel. Ohne Gate entsteht keine Aufgabe.
    func scheduleArchiveOfferRefresh() {
        archiveRuntime.offerTask?.cancel()
        archiveRuntime.offerTask = nil
        clearArchiveOffer()
        guard dependencies?.archive.isOffered == true else { return }
        archiveRuntime.offerTask = Task { [weak self] in await self?.refreshArchiveOffer() }
    }

    /// Schreibt nur bei einer Änderung: Die Oberfläche ruft `refreshArchiveOffer` im Takt.
    private func clearArchiveOffer() {
        if archiveOffer != nil { archiveOffer = nil }
    }

    // MARK: - Aktionen

    /// „Von vorn": Neuabruf ab der vollen Minute vor dem Sendungsbeginn, Rest nach dem ersten Bild.
    public func startCurrentProgrammeFromBeginning() {
        guard archivePlayback == nil, !isDisplaced, let offer = archiveOffer,
              offer.streamID == currentItem.streamID else { return }
        let now = archiveNow()
        guard case let .refetch(segmentStart, rest) = ArchiveTimeline.classify(
            target: offer.programme.start, in: nil, now: now
        ), case let .segment(segment) = ArchiveTimeline.segment(
            from: segmentStart, reference: now, programmeEnd: offer.programme.end
        ) else { return }
        archiveOffer = nil
        archivePlayback = ArchivePlayback(
            streamID: offer.streamID, programme: offer.programme, programmeTitle: offer.programmeTitle,
            segment: segment,
            serverTimeZone: offer.serverTimeZone, pendingStartOffset: rest > 0 ? rest : nil,
            clock: ArchivePlaceClock(anchorOffset: rest, anchoredAt: now)
        )
        beginArchiveTransition(startsPaused: archiveTransitionStartsPaused)
        armArchiveAnnouncement(.timeShifted)
    }

    /// Sprung auf `offset` Sekunden ab Sendungsbeginn. In der Datei sofort über die Position;
    /// außerhalb (oder an der Live-Kante) werden Sprünge 700 ms gesammelt, bevor ein Neuabruf
    /// entsteht (B-664: jeder Neuabruf ist eine Anfrage beim Anbieter).
    public func seekArchive(toOffset offset: TimeInterval) {
        guard let archive = archivePlayback, offset.isFinite, !isDisplaced else { return }
        let programme = archive.programme
        let duration = programme.end.timeIntervalSince(programme.start)
        let target = programme.start.addingTimeInterval(min(max(offset, 0), duration))
        // Im Anschlussfenster gehört die Datei der Engine noch nicht sicher: Neuabruf am Ziel.
        if archiveRuntime.seamless.window != nil {
            refetchArchiveSeamlessWindow(at: target)
            return
        }
        if case let .inFile(_, fileOffset) = ArchiveTimeline.classify(
            target: target, in: archive.segment, now: archiveNow()
        ) {
            applyInFileArchiveSeek(fileOffset)
            return
        }
        archiveRuntime.collectedTarget = target
        archiveRuntime.seekCollectTask?.cancel()
        let generation = archive.generation
        let sleep = attachedDependencies.sleep
        archiveRuntime.seekCollectTask = Task { [weak self] in
            do { try await sleep(.milliseconds(700)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.performCollectedArchiveSeek(generation: generation)
        }
    }

    /// „Zurück zu Live" — aus dem Archiv und aus dessen Fehleransicht (F3). Neuer Versuch, das
    /// Bildformat wandert mit; Live startet immer spielend.
    public func returnToLive() {
        guard archivePlayback != nil || isArchiveFailure, !isDisplaced else { return }
        endArchivePlayback()
        beginArchiveTransition(startsPaused: false)
        armArchiveAnnouncement(.live)
    }

    // MARK: - Eingriffe in den Versuch (aus `PlayerSessionModel.swift`)

    /// Auflösung der Archiv-Adresse für `resolvePlaybackURL()`. Ein Fehler setzt die Phase wie
    /// der Live-Weg und beendet den Archivzustand: „Erneut versuchen" führt dann zu Live.
    func resolveArchiveStream(_ archive: ArchivePlayback, source: SourceSnapshot) async -> ResolvedStream? {
        do {
            let url = try await attachedDependencies.archive.resolveURL(
                currentItem, source, archive.segment.start, archive.segment.minutes, archive.serverTimeZone
            )
            archiveRuntime.resolvedSegment = (playbackAttemptID, archive.segment)
            // Archiv-Abschnitte tragen nie Anfrage-Header: Die gibt es nur bei M3U (B-893).
            return ResolvedStream(url: url)
        } catch {
            endArchivePlayback()
            phase = .failed((error as? ResolveError).map(PlayerFailure.resolve) ?? .addressUnavailable)
            return nil
        }
    }

    /// Die frische Engine des Versuchs `attemptID`: bindet den Abschnitt an ihn, wenn er genau
    /// diesen Abschnitt aufgelöst hat und noch der jüngste Versuch ist, und übernimmt Bildformat
    /// und Pause-Absicht des Vorgängers (nur nach einem Archiv-Übergang; sonst wie bisher `.fit`).
    func bindArchiveAttempt(_ attemptID: Int, engine newEngine: any PlaybackEngine) {
        // Ein neuer Versuch spielt; nur ein pausierter Archiv-Übergang (unten) oder der Hintergrund
        // (`pauseNewEngineIfNotAudible`) setzen die Absicht auf „pausiert".
        playbackIntent = .playing
        if let archive = archivePlayback, attemptID == playbackAttemptID,
           let resolved = archiveRuntime.resolvedSegment, resolved.attemptID == attemptID,
           resolved.segment == archive.segment {
            archivePlayback?.attemptID = attemptID
        }
        guard let carry = archiveRuntime.carryOver else { return }
        archiveRuntime.carryOver = nil
        newEngine.setVideoGravity(carry.gravity)
        setVideoGravity(carry.gravity)
        if carry.startsPaused {
            playbackIntent = .paused
            newEngine.pause()
        }
    }

    /// Das erste Bild eines Versuchs. Im Archiv: Rest anspringen, Uhr verankern, Stellenmerker
    /// starten. Live: Angebot neu berechnen.
    func noteFirstImageForArchive(engine newEngine: any PlaybackEngine) {
        deliverArchiveAnnouncementIfConfirmed()
        guard var archive = archivePlayback else {
            if currentItem.kind == .live { scheduleArchiveOfferRefresh() }
            return
        }
        let now = archiveNow()
        archive.didShowFirstImage = true
        let startOffset = archive.pendingStartOffset ?? 0
        archive.pendingStartOffset = nil
        archive.clock = ArchivePlaceClock(anchorOffset: startOffset, anchoredAt: now, awaitsLanding: startOffset > 0)
        if startOffset > 0 {
            archive.lastSeekTarget = archive.segment.start.addingTimeInterval(startOffset)
            archive.seekLanded = false
            newEngine.seek(to: startOffset)
        }
        archivePlayback = archive
        startArchivePlaceTracking()
        startArchiveStandbyWatch()
    }

    /// Fängt Ende und Fehler im Archiv VOR dem Zap-Zaun ab (Plan 9.4 Schritt 1); gerufen von
    /// `PlayerZapCoordinator.applyIncomingPlaybackState`, also nicht veröffentlicht.
    /// - Returns: `nil` = nicht abgefangen; `false` = weiter beobachten (ein neuer Versuch baut
    ///   diese Engine ab); `true` = Beobachtung mit Fehler beenden.
    func interceptArchiveTermination(_ state: PlaybackState, from observed: (any PlaybackEngine)?) -> Bool? {
        guard let archive = archivePlayback else { return nil }
        // Abgelöste oder nie gebundene Engine (ein Übergang läuft): Nichts davon wird veröffentlicht.
        guard archive.attemptID == playbackAttemptID, let observed, observed === engine else { return false }
        if let routed = routeStateThroughArchiveSeamlessWindow(state) { return routed }
        switch state {
        case .ended where !archive.didShowFirstImage, .failed where !archive.didShowFirstImage:
            failArchiveWithoutFirstImage(state)
            return true
        case .ended, .failed:
            return continueArchiveAfterEnd()
        default:
            return nil
        }
    }

    /// Engine-Fehler über den Zaun (`applyZapEngineFailure`): `true`, wenn das Archiv ihn
    /// übernommen hat. Ohne erstes Bild `archiveUnavailable`, danach vorzeitiges Ende.
    func handleArchiveEngineFailure(_ error: PlaybackError) -> Bool {
        guard let archive = archivePlayback else { return false }
        // Ein verspäteter Fehler aus der Zeit vor dem Übergang gehört keinem Abschnitt mehr.
        guard archive.attemptID == playbackAttemptID else { return true }
        if let window = archiveRuntime.seamless.window {
            // Im Fenster: auflösend gehört der Fehler der beendeten Engine, umgeschaltet ist er
            // ein Fehler des neuen Mediums → vorzeitiges Ende (Neuabruf).
            if window.stage == .switched { _ = closeArchiveSeamlessWindowAfterFailure() }
            return true
        }
        if archive.didShowFirstImage {
            _ = continueArchiveAfterEnd()
        } else {
            failArchiveWithoutFirstImage(.failed(error))
        }
        return true
    }

    /// Startwächter im Archiv (`applyLiveStartupTimeout`): `true`, wenn das Archiv ihn übernommen
    /// hat. Den Abbau der Engine übernimmt der Aufrufer wie bei Live.
    func handleArchiveStartupTimeout() -> Bool {
        guard let archive = archivePlayback else { return false }
        guard archive.attemptID == playbackAttemptID else { return true }
        if archive.didShowFirstImage {
            _ = continueArchiveAfterEnd()
        } else {
            failArchiveWithoutFirstImage(playbackState)
        }
        return true
    }

    /// Beendet den Archivzustand ohne neuen Versuch: Zap, Sperre, Verdrängung, Fehler.
    func endArchivePlayback() {
        cancelArchiveWork()
        archiveRuntime.carryOver = nil
        archiveRuntime.pendingAnnouncement = nil
        archivePlayback = nil
    }

    /// Bricht die Hilfsaufgaben ab (auch beim Schließen des Players).
    func cancelArchiveWork() {
        invalidateArchiveSeamless()
        archiveRuntime.resolvedSegment = nil
        archiveRuntime.seekCollectTask?.cancel()
        archiveRuntime.seekCollectTask = nil
        archiveRuntime.collectedTarget = nil
        archiveRuntime.placeTask?.cancel()
        archiveRuntime.placeTask = nil
        archiveRuntime.lastPlace = nil
    }

    // MARK: - Übergänge

    /// Jeder Übergang ist ein neuer Versuch (Plan K4a). `prepareForNewPlaybackAttempt` baut die
    /// alte Engine ab, bevor `loadEngine` die neue öffnet — nie zwei Verbindungen.
    private func beginArchiveTransition(startsPaused: Bool) {
        revokeUnboundStart()
        cancelArchiveWork()
        archiveRuntime.carryOver = ArchiveCarryOver(gravity: videoGravity, startsPaused: startsPaused)
        resolveAttempt += 1
    }

    /// Wechselt auf einen neuen Abschnitt (Neuabruf) und startet den Versuch.
    func refetchArchive(
        _ archive: ArchivePlayback, segment: ArchiveTimeline.Segment, rest: TimeInterval, seekTarget: Date?
    ) {
        var next = archive
        next.segment = segment
        next.generation += 1
        next.pendingStartOffset = rest > 0 ? rest : nil
        next.lastSeekTarget = seekTarget
        next.seekLanded = false
        next.didShowFirstImage = false
        next.attemptID = nil
        next.clock = ArchivePlaceClock(anchorOffset: rest, anchoredAt: archiveNow())
        let startsPaused = archiveTransitionStartsPaused
        archivePlayback = next
        beginArchiveTransition(startsPaused: startsPaused)
    }

    private func applyInFileArchiveSeek(_ fileOffset: TimeInterval) {
        guard var archive = archivePlayback else { return }
        archiveRuntime.seekCollectTask?.cancel()
        archiveRuntime.seekCollectTask = nil
        archiveRuntime.collectedTarget = nil
        archive.generation += 1
        // Ein Sprung der Nutzerin ist echter Fortschritt im Sinne der Schleifenerkennung.
        archive.history.reset()
        archive.lastSeekTarget = archive.segment.start.addingTimeInterval(fileOffset)
        archive.seekLanded = false
        archive.clock = ArchivePlaceClock(anchorOffset: fileOffset, anchoredAt: archiveNow())
        if archive.didShowFirstImage {
            invalidateArchiveSeamless() // PR 3c: B vor dem Sprung verwerfen (Plan 11.5)
            engine?.seek(to: fileOffset)
        } else {
            archive.pendingStartOffset = fileOffset
        }
        archivePlayback = archive
    }

    private func performCollectedArchiveSeek(generation: Int) {
        guard var archive = archivePlayback, archive.generation == generation,
              let target = archiveRuntime.collectedTarget else { return }
        archiveRuntime.seekCollectTask = nil
        archiveRuntime.collectedTarget = nil
        let now = archiveNow()
        switch ArchiveTimeline.classify(target: target, in: archive.segment, now: now) {
        case .inFile(_, let fileOffset):
            applyInFileArchiveSeek(fileOffset)
        case .live:
            returnToLive()
        case let .refetch(segmentStart, rest):
            guard case let .segment(segment) = ArchiveTimeline.segment(
                from: segmentStart, reference: now, programmeEnd: archive.programme.end
            ) else {
                returnToLive()
                return
            }
            archive.history.reset()
            refetchArchive(archive, segment: segment, rest: rest, seekTarget: target)
        }
    }

    /// Dateiende oder Abbruch nach dem ersten Bild: natürlich → nächster Abschnitt, Sendungsende →
    /// Live (F2), vorzeitig → Neuabruf an der Stelle, zweimal ohne Fortschritt → Fehler.
    /// - Returns: `true` bei Fehler (keine Schleife): Der Aufrufer beendet die Beobachtung.
    func continueArchiveAfterEnd() -> Bool {
        guard var archive = archivePlayback else { return false }
        let now = archiveNow()
        // Ein gelandeter Sprung ist Vergangenheit: Dann gilt die belegte Stelle, sonst würde ein
        // längst abgespielter Sprung das natürliche Ende in einen Rücksprung verwandeln.
        let landed = archive.seekLanded || archive.clock.matchesSeekTarget(
            fraction: engine?.mediaPositionFraction, segmentDuration: archive.segment.duration, now: now
        )
        let place = ArchiveTimeline.Place(
            seekTarget: landed ? nil : archive.lastSeekTarget, lastPlace: archivePlaceForContinuation(archive)
        )
        let outcome = ArchiveTimeline.continuation(
            after: archive.segment, place: place, now: now,
            programmeEnd: archive.programme.end, history: &archive.history
        )
        switch outcome {
        case .next(let segment):
            continueAtNextArchiveSegment(archive, segment: segment)
        case .backToLive:
            returnToLive()
        case let .refetch(segmentStart, rest):
            if case let .segment(segment) = ArchiveTimeline.segment(
                from: segmentStart, reference: now, programmeEnd: archive.programme.end
            ) {
                refetchArchive(archive, segment: segment, rest: rest, seekTarget: nil)
            } else {
                returnToLive()
            }
        case .failed:
            failArchiveWithoutFirstImage(playbackState)
            return true
        }
        return false
    }

    /// Die zuletzt belegte Stelle: frische Position der Engine, sonst der Stellenmerker dieses
    /// Versuchs, sonst der Anker. Die eigene Uhr zählt hier nicht — die Engine spielt nicht mehr.
    private func archivePlaceForContinuation(_ archive: ArchivePlayback) -> Date {
        if let fraction = engine?.mediaPositionFraction, fraction.isFinite, fraction > 0, fraction <= 1.01 {
            return archive.segment.start.addingTimeInterval(min(fraction, 1) * archive.segment.duration)
        }
        if let measured = archiveRuntime.lastPlace, measured.attemptID == playbackAttemptID {
            return measured.place
        }
        return archive.segment.start.addingTimeInterval(archive.clock.anchorOffset)
    }

    /// F3: ohne erstes Bild (oder ohne Fortschritt) Fehleransicht mit „Zurück zu Live"; der Sender
    /// bietet „Von vorn" bis zum Schließen nicht erneut an. Keine Anbieter-Probe: Sie öffnete eine
    /// weitere Verbindung zur Archiv-Adresse (B-664).
    func failArchiveWithoutFirstImage(_ state: PlaybackState) {
        if let archive = archivePlayback { archiveRuntime.refusedStreamIDs.insert(archive.streamID) }
        endArchivePlayback()
        clearArchiveOffer()
        cancelLiveStreamStartupWatch()
        if case .failed = state { publishPlaybackState(state) }
        phase = .failed(.archiveUnavailable)
    }

    /// Stellenmerker (Plan 2.5): alle 2 s die Stelle, solange die Engine spielt — nur für die
    /// Fortsetzung, nie gespeichert. Über die Schlaf-Naht, damit Tests die Zeit steuern.
    private func startArchivePlaceTracking() {
        archiveRuntime.placeTask?.cancel()
        let sleep = attachedDependencies.sleep
        let attemptID = playbackAttemptID
        archiveRuntime.placeTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await sleep(.seconds(2)) } catch { return }
                guard !Task.isCancelled, let self, self.playbackAttemptID == attemptID,
                      let archive = self.archivePlayback else { return }
                guard self.engine?.state == .playing, let position = self.archivePosition else { continue }
                // Landung eines offenen Sprungs nur aus einer passenden Probe belegen.
                if archive.lastSeekTarget != nil, !archive.seekLanded, archive.clock.matchesSeekTarget(
                    fraction: self.engine?.mediaPositionFraction,
                    segmentDuration: archive.segment.duration, now: self.archiveNow()
                ) {
                    self.archivePlayback?.seekLanded = true
                }
                let place = archive.programme.start.addingTimeInterval(position.offset)
                self.archiveRuntime.lastPlace = (attemptID, place)
            }
        }
    }
}
