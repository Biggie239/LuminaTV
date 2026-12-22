import SwiftUI
import IPTVModels
import IPTVSync

/// **Der Folgenstand der Xtream-Serienseite** (B-908 P5d-4, Plan §29.29.2 C): hinter dem Lese-Tor zeigt die Seite je Folge
/// den jüngsten Stand des Titels über alle freien Fassungen. Die Seite **liest nur**; Schalter aus, Tor zu, eine Fassung oder
/// eine leere Lesung heißt wörtlich die heutige Seite. Der eigene Stand (`ownProgress…`) wird nie von einem fremden Wert
/// überschrieben; die **Überlagerung** entsteht an genau einer Schreibstelle (`commitEpisodeStand`) und gilt nur unter der
/// Identität ihrer Entstehung (Stempel mit `SeriesEpisodeListEpoch`, Standlauf, Besuch).
extension SeriesDetailScreen {
    // MARK: Identität und Lese-Eigenschaften

    /// Gilt der Folgenstand auf dieser Seite überhaupt? Nur mit arbeitender Fassungswahl, offenem Lese-Tor und lebendem Besuch
    /// und Einstieg (die Betriebsart ist je Besuch eingefroren, D3).
    var standApplies: Bool {
        guard let versionSwitch else { return false }
        return versionGateOpen && versionSwitch.isCurrentVisit() && versionSwitch.entryLives()
    }

    /// Der Stempel von jetzt — an jeder Stelle frisch gelesen, nie gemerkt. Die Ausblendungen werden **live über die Hülle**
    /// gelesen (N3), nie aus einem Wert der Seitenstruktur. Bei `standApplies` liest die Seite `SeriesEpisodeListSignal`
    /// als reinen Wecker mit (E17); verglichen wird immer nur `SeriesEpisodeListEpoch.current`.
    var episodeStamp: TitleEpisodeStamp {
        if standApplies { _ = SeriesEpisodeListSignal.shared.generation }
        return TitleEpisodeStamp(
            deck: deckStamp, listEpoch: SeriesEpisodeListEpoch.current,
            hiddenGroups: versionSwitch?.hiddenGroupsNow() ?? [], loadRun: loadRun
        )
    }

    /// Die Identität von jetzt: Stempel, Standlauf des Fachs und Besuch.
    var standIdentity: EpisodeStandIdentity {
        EpisodeStandIdentity(stamp: episodeStamp, standRun: standState.slot.run, visit: versionSwitch?.visit ?? 0)
    }

    /// Die Überlagerung, **wenn sie unter der Identität von jetzt gilt** (zwei kleine Vergleiche, keine Rechnung, ES-H19).
    var currentOverlay: EpisodeStandOverlay? {
        guard standApplies, let overlay = standState.overlay, overlay.identity == standIdentity,
              overlayRevision == currentHiddenRevision else { return nil }
        return overlay
    }

    /// Der Stand je Folge, den die Seite zeigt: die Überlagerung oder der eigene Stand.
    var progressSnapshots: [String: WatchProgressSnapshot] { currentOverlay?.snapshots ?? ownProgressSnapshots }

    /// Das Ergebnis (Zeilen, Knopf, Startstaffel), das die Seite zeigt.
    var progressResult: SeriesEpisodeProgressResolver.Result { currentOverlay?.result ?? ownProgressResult }

    /// Die gezeigte Staffel: bei einer automatisch aus dem Titelstand gewählten Staffel und ungültiger Überlagerung **im selben
    /// Zeichnen** die eigene Startstaffel (E14, ES-S1).
    var selectedSeasonLabel: String? { seasonSelection.shown(titleStandValid: currentOverlay != nil) }

    /// Die Bindung der Staffelleiste und des Apple-TV-Layouts: Ein Tipp des Nutzers setzt die Herkunft `.user`.
    var seasonSelectionBinding: Binding<String?> {
        Binding(get: { selectedSeasonLabel }, set: { seasonSelection.setUser($0) })
    }

    /// Ob die geladene Folgenliste steht: Erst dann arbeitet der Task (der Ladelauf liest vorher).
    var listReady: Bool {
        if case .loaded = phase { return true }
        return false
    }

    /// Die geladenen Folgen der aktuellen Phase (leer vor `.loaded`).
    var loadedEpisodeEntries: [LoadedEpisode] {
        if case .loaded(let info) = phase { return episodeEntries(for: info) }
        return []
    }

    /// Was den Lese-Task auslöst: ein anderer Stempel, ein anderer Tor-Zustand oder die fertige Liste.
    var standTaskKey: EpisodeStandTaskKey {
        EpisodeStandTaskKey(stamp: episodeStamp, gateOpen: versionGateOpen, listReady: listReady)
    }

    /// Was den Lese-Task auslöst (inklusive Revisionszähler der Ausblendungen).
    var standRunKey: EpisodeStandRunKey { EpisodeStandRunKey(key: standTaskKey, hiddenRevision: currentHiddenRevision) }

    /// Der Auftrag des Tasks, beim Auslöser erfasst.
    var taskOrder: EpisodeStandOrder { EpisodeStandOrder(loadRun: loadRun, request: nil, fromTask: true) }

    // MARK: Auftrag

    /// Gilt der Auftrag noch? Besuch, Einstieg, Ladelauf (und im Ladelauf die Anforderung, im Task die fertige Liste) und kein
    /// Abbruch — **vor dem ersten `begin`**, nach dem Leser und vor der Wiederholung (F4).
    func orderHolds(_ order: EpisodeStandOrder) -> Bool {
        guard !Task.isCancelled, RestartingTaskRun.isCurrentRun, standApplies, order.loadRun == loadRun else { return false }
        if let request = order.request, request != progressRequest { return false }
        if order.fromTask, !listReady { return false }
        return true
    }

    // MARK: Lesen

    /// **Die eine Standlesung beider Auslöser** (Ladelauf, Sitzungsspeicher und Task): `begin` vor dem ersten `await`,
    /// höchstens eine Wiederholung, wenn allein der Stempel wechselte. Ein Auftrag, der nicht mehr gilt, mutiert nichts.
    func loadEpisodeStand(order: EpisodeStandOrder, episodes: [LoadedEpisode]? = nil) async {
        guard let versionSwitch else { return }
        let interval = TitleStandSignpost.begin("EpisodeStandPage")
        defer { TitleStandSignpost.end(interval) }
        let recorder = versionSwitch.probe?.stand
        let ownEpisodes = episodes ?? loadedEpisodeEntries
        for attempt in 0..<2 {
            // Vor dem ersten `begin` (und vor dem zweiten) prüfen — ein Halter der Prüfnaht kann hier anhalten.
            await recorder?.pass(attempt == 0 ? .beforeBegin : .beforeRetry)
            guard orderHolds(order) else {
                recorder?.noteRunEnd()
                return
            }
            _ = freshHiddenGroups() // nach dem Auftrag, vor dem Stempel von `begin` und vor der Wiederholung
            let stamp = episodeStamp
            if standState.slot.isSettled(now: stamp), standRevision == currentHiddenRevision {
                recorder?.noteRunEnd()
                return
            }
            let run = standState.slot.begin(stamp)
            standRevision = currentHiddenRevision
            recorder?.noteBegin()
            // Der Stempel steht vor dem Sperrstand: Steigt die Revision dazwischen, ist das Ergebnis älter als der Stempel und
            // wird an `finish` verworfen (ES-H22).
            let locks = parentalControl.lockSnapshot
            let reading = await readStand(
                ownEpisodeStreamIDs: ownEpisodes.map(\.resolverEpisode.streamID),
                locks: locks, versionSwitch: versionSwitch, recorder: recorder
            )
            await recorder?.pass(.afterReader)
            // Auch die gemeinsame Laufnummer: Hat ein neuerer Lauf (etwa die Ansichtsaufgabe neben dem Seitenlader) seither `begin`
            // gerufen, frischt dieser Lauf die Ausblendungen nicht mehr auf und leert dessen Überlagerung nicht (B-985).
            let holds = orderHolds(order) && standState.slot.run == run
            // Vor dem Vergleich an `finish`, nur für einen Lauf, der noch gilt. Scheitert der Abruf, gilt nur der eigene Stand:
            // erledigt ohne Wert.
            let fresh = holds ? freshHiddenGroups() : true
            // Das Ergebnis gilt nur, wenn die Marke seines Versuchs der von jetzt gleicht und die Revision seit `begin` nie stieg;
            // sonst wird verworfen und — wie beim Stempelwechsel — einmal wiederholt.
            let markerHolds = reading?.hiddenGroups.map { $0 == versionSwitch.hiddenGroupsNow() } ?? true
            let consistent = markerHolds && standRevision == currentHiddenRevision
            let accepted = consistent && standState.slot.finish(
                run: run, now: episodeStamp, result: fresh ? reading : nil, isCancelled: Task.isCancelled || !RestartingTaskRun.isCurrentRun || !holds
            )
            recorder?.noteFinish(accepted: accepted)
            if accepted {
                // Im Ladelauf entsteht die Überlagerung in `commitProgress` (der eigene Stand ist dort noch nicht geschrieben).
                if order.request == nil { commitEpisodeStandAndSeason(episodes: loadedEpisodeEntries) }
                recorder?.noteRunEnd()
                return
            }
            // Wiederholung nur, wenn allein der Stempel wechselte: derselbe Lauf, nicht abgebrochen, Auftrag gilt.
            guard attempt == 0, holds, standState.slot.run == run else {
                recorder?.noteRunEnd()
                return
            }
        }
    }

    /// Ruft den Leser der Hülle; ein Fehler ist „erledigt ohne Wert“ (die Seite zeigt den eigenen Stand).
    private func readStand(
        ownEpisodeStreamIDs: [String], locks: ContentLockSnapshot, versionSwitch: SeriesVersionSwitch,
        recorder: EpisodeStandRecorder?
    ) async -> TitleEpisodeStandReading? {
        recorder?.noteRead()
        do {
            return try await versionSwitch.readEpisodeStand(
                modelContext.container, .series(sourceID: source.id, streamID: seriesStreamID), nil,
                ownEpisodeStreamIDs, locks, true
            )
        } catch {
            return nil
        }
    }

    // MARK: Schreibstelle S-ES

    /// **Die eine Schreibstelle der Überlagerung** (S-ES): synchron, liest alles frisch. Ohne gültige Lesung, bei leerer
    /// Lesung oder wenn die Abbildung dem eigenen Stand gleicht, gibt es keine Überlagerung.
    func commitEpisodeStand(episodes: [LoadedEpisode]) {
        guard standApplies else {
            standState.overlay = nil
            return
        }
        // Nur wer einen fremden Wert braucht oder hält, fragt die Ausblendungen ab.
        let holdsForeign = pinCapture != nil || standState.slot.reading(now: episodeStamp).map { !$0.isOwn } == true
        let fresh = holdsForeign ? freshHiddenGroups() : true
        // Ein Pin aus einem Titelstand gilt nur unter seiner Erfassung; sonst wird er **dauerhaft** verworfen — vor allen frühen
        // Rückwegen, damit eine einmal beobachtete Entwertung nicht durch die Rückkehr zur gleichen Menge verschwindet.
        if let capture = pinCapture, !fresh || capture != currentPinCapture {
            standState.pin = nil
            pinCapture = nil
        }
        guard fresh, standRevision == currentHiddenRevision,
              let reading = standState.slot.reading(now: episodeStamp), !reading.isOwn,
              reading.hiddenGroups.map({ $0 == versionSwitch?.hiddenGroupsNow() }) ?? true
        else {
            standState.overlay = nil
            return
        }
        let resolverEpisodes = episodes.map(\.resolverEpisode)
        let shown = TitleEpisodeMapping.shown(
            episodes: resolverEpisodes, own: ownProgressSnapshots, reading: reading, sourceID: source.id
        )
        guard shown != ownProgressSnapshots else {
            standState.overlay = nil
            return
        }
        overlayRevision = currentHiddenRevision
        standState.overlay = EpisodeStandOverlay(
            identity: standIdentity, snapshots: shown,
            result: SeriesEpisodeProgressResolver.resolve(episodes: resolverEpisodes, snapshots: shown, pin: standState.pin)
        )
        versionSwitch?.probe?.stand.noteOverlayBuild()
    }

    /// S-ES und danach die Staffel: Eine automatisch gewählte Startstaffel folgt der Überlagerung, sonst der eigenen (E14).
    func commitEpisodeStandAndSeason(episodes: [LoadedEpisode]) {
        commitEpisodeStand(episodes: episodes)
        if let overlay = currentOverlay {
            seasonSelection.adoptTitleStand(overlay.result.initialSeasonLabel)
        } else {
            seasonSelection.dropTitleStand()
        }
    }

    // MARK: Startwahl (F2, N1)

    /// Das Angebot einer Startwahl für **diese** Folge unter dem Stand von jetzt; `nil`, wenn nichts anzubieten ist.
    func episodeStartOffer(for episodeID: String) -> EpisodeStartOffer? {
        // Das Angebot hängt nur an Besuch, Einstieg und der vorhandenen Folge: Bei geschlossenem Tor bleibt die Bedienung
        // mit dem eigenen Stand (`stand == nil`) erhalten; eine festgehaltene Antwort mit altem Stand scheitert am Vergleich.
        guard let versionSwitch, versionSwitch.isCurrentVisit(), versionSwitch.entryLives(),
              Self.hasEpisode(episodeID, in: phase)
        else { return nil }
        return EpisodeStartOffer(episodeID: episodeID, visit: versionSwitch.visit, stand: currentOverlay?.identity)
    }

    /// Steht die Folge mit dieser Zeilenkennung in der geladenen Liste? Dieselbe Menge wie `loadedEpisodeEntries` (Zeilenkennung
    /// ist die Anbieterkennung als Text), aber ohne die Liste aufzubauen: Jede Folgenzeile fragt das bei jeder Auswertung (B-1001).
    static func hasEpisode(_ episodeID: String, in phase: Phase) -> Bool {
        guard case .loaded(let info) = phase, let id = Int(episodeID), String(id) == episodeID else { return false }
        return info.episodesBySeasonNumber.values.contains { episodes in episodes.contains { $0.id == id } }
    }

    /// Die Bindung einer Zeile: Das Angebot ist immer das der **eigenen** Folge der Zeile.
    func startChoice(forRow episodeID: String) -> StartChoiceBinding? {
        guard versionSwitch != nil else { return nil }
        return StartChoiceBinding(
            now: { episodeStartOffer(for: episodeID) },
            answer: { policy, offer in playOffered(policy, offer, fromButton: false) }
        )
    }

    /// Die Bindung des Hauptknopfs: Das Angebot ist das **jetzige Ziel** des Knopfes (N1), bei der Antwort neu bestimmt.
    var startChoiceForButton: StartChoiceBinding? {
        guard versionSwitch != nil else { return nil }
        return StartChoiceBinding(
            now: { progressResult.cta.flatMap { episodeStartOffer(for: $0.episode.id) } },
            answer: { policy, offer in playOffered(policy, offer, fromButton: true) }
        )
    }

    /// **Die Antwort des Dialogs:** Gestartet wird nur die **angebotene** Folge (nie das Ziel von jetzt), und nur, wenn das
    /// Angebot von jetzt für dieselbe Folge dem festgehaltenen gleicht und Besuch und Einstieg leben.
    func playOffered(_ policy: PlaybackResumePolicy, _ offer: EpisodeStartOffer?, fromButton: Bool) {
        guard let offer else { return }
        // Die Gültigkeit jetzt, nur wenn ein fremder Stand im Spiel ist; scheitert der Abruf, startet ein Angebot mit
        // Überlagerungsstand nicht.
        let needsForeign = offer.stand != nil || standState.overlay != nil
        let fresh = needsForeign ? freshHiddenGroups() : true
        if !fresh, offer.stand != nil { return }
        guard let now = episodeStartOffer(for: offer.episodeID), now == offer else { return }
        playEpisode(episodeID: offer.episodeID, in: loadedEpisodeEntries, resumePolicy: policy, fromButton: fromButton)
    }

    // MARK: Herkunft (F3, N2)

    /// Woher das Ziel eines Starts stammt: **Titelstand**, wenn der Hauptknopf auf ein Ziel zeigt, das die Überlagerung gewählt
    /// hat (es weicht vom Ziel des eigenen Ergebnisses ab); sonst eigen.
    func targetOrigin(forButtonStart fromButton: Bool) -> SeriesVersionCarry.Origin {
        fromButton ? shownTargetOrigin : .own
    }

    /// **Die eine Herkunftsprüfung** für den normalen Wechsel (`capturedCarry`) und den angenommenen Start (`Andere Fassung`):
    /// `.titleStand`, wenn das gezeigte Knopfziel von der Überlagerung stammt (es weicht vom eigenen Ziel ab).
    var shownTargetOrigin: SeriesVersionCarry.Origin {
        currentOverlay != nil && progressResult.cta?.episode.id != ownProgressResult.cta?.episode.id ? .titleStand : .own
    }

    /// Die Erfassung des Ziels eines Starts vom Hauptknopf: nur für ein Ziel aus einem Titelstand.
    func targetCapture(forButtonStart fromButton: Bool) -> PinCapture? {
        targetOrigin(forButtonStart: fromButton) == .titleStand ? currentPinCapture : nil
    }

    /// Die Erfassung von jetzt für einen Pin aus einem Titelstand: Deck-Stempel (Sperrrevision, Katalog, Tor) und Ausblendungen.
    var currentPinCapture: PinCapture {
        let stamp = deckStamp
        return PinCapture(
            revision: stamp.revision, catalogEpoch: stamp.catalogEpoch, gateGeneration: stamp.gateGeneration,
            hiddenRevision: currentHiddenRevision
        )
    }

    /// Die Revision der Ausblendungen von jetzt (live über die Hülle).
    var currentHiddenRevision: Int { versionSwitch?.hiddenRevisionNow() ?? 0 }

    /// **Die Gültigkeit jetzt**: frischt die Ausblendungen synchron auf — nur, wenn die Seite überhaupt einen fremden
    /// Wert braucht (Tor offen, Besuch und Einstieg leben). `false` heißt: Der Abruf scheiterte, es gilt nur der eigene Stand.
    func freshHiddenGroups() -> Bool {
        guard standApplies, let versionSwitch else { return true }
        guard versionSwitch.refreshHiddenGroups() else {
            // Ein Abruffehler lässt nur den eigenen Stand gelten — auch in der Anzeige, im selben Zeichnen.
            standState.overlay = nil
            return false
        }
        return true
    }

    /// Die Herkunft der gezeigten Staffel: Titelstand, solange eine automatisch gewählte Staffel unter geltender Überlagerung steht.
    var seasonOrigin: SeriesVersionCarry.Origin {
        if case .titleStand = seasonSelection.origin, currentOverlay != nil { return .titleStand }
        return .own
    }

    /// Meldet die gezeigten Werte samt Ansagen an die Prüfnaht (nur Tests; sonst nichts).
    func observeStandImage() {
        guard let recorder = versionSwitch?.probe?.stand else { return }
        var rows: [String: String] = [:]
        for item in presentations(entries: loadedEpisodeEntries) {
            #if os(tvOS)
            rows[item.episode.streamID] = TVSeriesEpisodeRow.accessibilityLabel(for: item)
            #else
            rows[item.episode.streamID] = SeriesEpisodeRow.accessibilityLabel(for: item)
            #endif
        }
        recorder.observeShown(EpisodeStandRecorder.Shown(
            snapshots: progressSnapshots, rowAnnouncements: rows,
            buttonTarget: progressResult.cta?.episode.streamID, buttonAnnouncement: callToActionAccessibilityLabel
        ))
    }
}
