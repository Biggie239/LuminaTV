import Foundation
import SwiftData
import IPTVModels

/// **Der Stempel an der eigenen Fortschrittszeile** (B-908 P5a, Plan §29.2, Korrekturen A2 und A7): Behauptung
/// (`ProgressTitleClaim`, aus dem beim Auslöser festgehaltenen Item) **und** Nachweis (die Kennung, die der Katalog
/// von jetzt dem Anker trägt). Nur wenn beides übereinstimmt, füllt der Trichter (`SyncedTitleFields`) die leeren
/// Titel-Felder der Zeile. Der Fortschritt selbst wird in jedem Fall gespeichert; **jeder Zweifel heißt kein Stempel.**
///
/// **Sperrkette:** Der Aufrufer hält das Nutzerdaten-Tor; fehlt ein Stempel, läuft sein ganzer Körper (Zeilen frisch,
/// Upsert, Beleg, Revision bestätigen, Zuweisen, ein Speichern) in der Katalogklammer der Quelle per Sofortversuch
/// (`SourceWriteGate.withCatalogBracketIfFree`, siehe dort die Regel für Titelfelder). Ist sie besetzt, läuft derselbe Körper ohne
/// Stempel und der Ausfall-Zähler (`StampOutageCounter`) steigt; der Fortschritt wird in jedem Zweig gespeichert.
///
/// Läuft **im Nutzerdaten-Tor, synchron, ohne `await`** vor dem einen `saveUnlessResetting` des Aufrufers. **Eine Lesung hält das
/// Tor nie:** Das Serienverzeichnis einer M3U-Folge liest `prepareStampDirectory` vor dem Tor; im Tor gilt es nur,
/// wenn Generation und Verzeichnisstempel frisch noch gleich sind, sonst gibt es keinen Stempel (das Nachstempeln holt ihn nach):
/// 1. `TitleTarget.make` mit dem Schalterstand von jetzt (Gate, Schalter, Kennung, Art). Nichts: fertig, ohne
///    jeden Datenbankzugriff — der heutige Weg.
/// 2. Tragen alle Zeilen der Identität schon die vollständige Identität der Inhaltsart (Film: Kennung; Folge: Kennung,
///    Staffel und Nummer, bei Xtream die Elternserie): fertig, ohne Katalogzugriff.
/// 3. **Vorab (A2):** Die gesamte bereits gesetzte Identität jeder Zeile — Kennung, Staffel/Folge als Paar, Elternserie —
///    muss zur Behauptung passen. Ein Widerspruch an irgendeiner Zeile (auch bei Duplikaten) heißt: kein Identitätsfeld
///    wird ergänzt. Sonst entstünde aus Staffel 1 und einem neuen Beleg 2/3 ein falsches 1/3.
/// 4. **Nachweis in einer Klammer** über den Baustein `TitleProof` (P7-3a-0; Generationsmarker davor und danach, dazu der
///    Kennungs-Stempel der Art davor und danach). Film: Zeilen des Streams. Xtream-Folge: Zeilen der Elternserie und
///    die gespeicherte Folgenliste (A7). M3U-Folge: Zeile des Streams, dann die Verzeichniszeile.
/// 5. Jeder Fehler und jeder unbelegte Fall (auch ein Abbruch) heißt: kein Stempel.
///
/// **Gemeinsame Belegregel (A7):** Ein aktueller Widerspruch verhindert den Stempel — auch eine Folgenliste, die die
/// Folge mit anderen Nummern oder gar nicht nennt. Eine beschädigte oder nicht lesbare Liste und eine mehrdeutige
/// Folgen-Kennung gelten weder als Bestätigung noch als harmlos fehlend. Nur eine **fehlende** Liste widerspricht nicht:
/// Die Serienseite hat die Folge eben aus einer geladenen Liste gebaut.
extension WatchProgressRepository {
    /// Prüfnähte des Nachweises (nur Tests, Muster `TitleGroupingReleaseGate.testOverride`): Produktionscode bindet sie nie.
    /// Die Haken des Nachweises reicht sie als `TitleProof.Hooks` an den Baustein durch.
    struct TitleStampProbe: Sendable {
        /// Ersetzt die Lesung des Generationsmarkers der Klammer.
        var generationReader: ChannelFetch.GenerationReader?
        /// Haken nach der Ankerlesung, vor der zweiten Stempel-Lesung (hier ändert ein Test den Katalog „mitten in der Lesung“).
        var afterAnchor: (@Sendable () -> Void)?
        /// Haken unmittelbar nach der Lesung der Folgenliste (hier ändert ein Test den Katalog „nach der Listenlesung“).
        var afterList: (@Sendable () -> Void)?
        /// Haken bei jedem Beginn eines Nachweises (Zählnaht: Katalogzugriffe je Schreibvorgang).
        var proofStarted: (@Sendable () -> Void)?
        /// Haken unmittelbar nach der Lesung des Verzeichnisses vor dem Tor, vor der zweiten Stempel-Lesung.
        var afterDirectoryRead: (@Sendable () -> Void)?
        /// Haken nach dem Vorlesen (`prepareStampDirectory`), unmittelbar vor dem Nutzerdaten-Tor (hier ändert ein Test den Katalog
        /// „zwischen Lesung und Schreibstelle“).
        var afterDirectoryPrepared: (@Sendable () -> Void)?
        /// Haken in der Klammer nach der letzten Prüfung, unmittelbar vor dem Zuweisen und Speichern (hier startet ein Test einen
        /// Katalogschreiber, der warten muss).
        var beforeSave: (@Sendable () -> Void)?
        @TaskLocal static var current: TitleStampProbe?

        var hooks: TitleProof.Hooks {
            TitleProof.Hooks(
                generationReader: generationReader, afterAnchor: afterAnchor, afterList: afterList,
                afterDirectoryRead: afterDirectoryRead
            )
        }
    }

    /// **Vor dem Nutzerdaten-Tor**: Liest das Serienverzeichnis, das der Nachweis einer M3U-Folge braucht, damit
    /// das Tor nie eine Verzeichnislesung hält. Nur für eine Serienfolge einer M3U-Quelle mit offener Behauptung und noch
    /// unvollständiger Zeile (ein Verzeichnis je Quelle bleibt im Speicher, siehe `StampDirectoryCache`); sonst, bei Fehler oder unbeständigem Stand `nil` (kein Beleg, der Fortschritt wird trotzdem
    /// gespeichert). Der Rückgabewert ist nur ein Vorwissen: Generation und Verzeichnisstempel prüft der Nachweis im Tor frisch.
    func prepareStampDirectory(_ claim: ProgressTitleClaim?, identity: WriteIdentity) -> TitleProof.StampDirectory? {
        guard let claim, claim.kind == .series, identity.kind == .series, claim.parentSeriesStreamID == nil,
              claim.episode != nil,
              claim.target(sourceID: identity.sourceID, userEnabled: TitleGroupingUserSetting.isEnabled()) != nil
        else { return nil }
        do {
            guard try ChannelFetch.sourceKind(sourceID: identity.sourceID, in: modelContext) == .m3uURL else { return nil }
            let rows = try matches(streamID: identity.streamID, sourceID: identity.sourceID, kind: identity.kind)
            guard rows.isEmpty || !rows.allSatisfy({ TitleProof.isComplete($0, claim: claim) }) else { return nil }
            return try TitleProof.cachedDirectory(
                sourceID: identity.sourceID, in: modelContext, hooks: TitleStampProbe.current?.hooks
            )
        } catch {
            logQuietFailure(error, "WatchProgressRepository.prepareStampDirectory")
            return nil
        }
    }

    /// **Was der Schreibweg mit dem Stempel vorhat** (Sperrkette): `none` — kein Stempel (nichts fehlt, oder die Katalogklammer
    /// war besetzt); `inBracket` — der Körper läuft **in** der Katalogklammer, mit dem vorgelesenen Verzeichnis (M3U).
    enum StampPlan {
        case none
        case inBracket(TitleProof.StampDirectory?)
    }

    /// Fehlt der Zeile überhaupt ein Stempel? Nur Nutzerzeilen und die Behauptung, kein Katalogzugriff: Vollständige Zeilen (und
    /// Wege ohne Behauptung, Tor oder Schalter zu) nehmen keine Klammer. Eine noch nicht angelegte Zeile gilt als fehlend.
    func needsStamp(_ claim: ProgressTitleClaim?, identity: WriteIdentity) throws -> Bool {
        guard let claim, claim.kind == identity.kind,
              claim.target(sourceID: identity.sourceID, userEnabled: TitleGroupingUserSetting.isEnabled()) != nil
        else { return false }
        // Dauerhafte Ausschlussgründe vor dem Sofortversuch, synchron und nur auf Nutzerzeilen und Behauptung:
        // eine Behauptung aus einer früheren Öffnung des Schreib-Tors und jede Zeile, deren gesetzte Identität widerspricht
        // (abweichende Kennung, halbes Folgenpaar, andere Nummern oder Elternserie). Sie bekommen nie einen Stempel, also auch
        // keine Klammer und keinen Ausfall.
        guard TitleGroupingReleaseGate.generation == claim.generation else { return false }
        let rows = try matches(streamID: identity.streamID, sourceID: identity.sourceID, kind: identity.kind)
        guard rows.allSatisfy({ TitleProof.agrees($0, with: claim) }) else { return false }
        return rows.isEmpty || !rows.allSatisfy { TitleProof.isComplete($0, claim: claim) }
    }

    /// **Die Sperrkette des Stempels:** Aufruf im Nutzerdaten-Tor. Fehlt ein Stempel, läuft `body` in der Katalogklammer der Quelle
    /// per Sofortversuch (`SourceWriteGate.withCatalogBracketIfFree`); ist sie besetzt, läuft derselbe Körper **ohne** Stempel und
    /// der Ausfall-Zähler steigt. Der Fortschritt wird in jedem Zweig gespeichert.
    func withStampPlan(
        _ claim: ProgressTitleClaim?, identity: WriteIdentity, directory: TitleProof.StampDirectory?,
        _ body: (StampPlan) throws -> Void
    ) async throws {
        guard try needsStamp(claim, identity: identity) else { return try body(.none) }
        let ran: Void? = try await SourceWriteGate.withCatalogBracketIfFree(sourceID: identity.sourceID) {
            try body(.inBracket(directory))
        }
        if ran == nil {
            StampOutageCounter.shared.note(sourceID: identity.sourceID)
            try body(.none)
        }
    }

    func stampTitle(_ claim: ProgressTitleClaim?, identity: WriteIdentity, plan: StampPlan) {
        guard case .inBracket(let directory) = plan, let claim, claim.kind == identity.kind,
              claim.target(sourceID: identity.sourceID, userEnabled: TitleGroupingUserSetting.isEnabled()) != nil
        else { return }
        do {
            let rows = try matches(streamID: identity.streamID, sourceID: identity.sourceID, kind: identity.kind)
            guard !rows.isEmpty, !rows.allSatisfy({ TitleProof.isComplete($0, claim: claim) }) else { return }
            guard rows.allSatisfy({ TitleProof.agrees($0, with: claim) }) else { return }
            TitleStampProbe.current?.proofStarted?()
            let proof = try proof(claim, identity: identity, directory: .prepared(directory))
            guard proof == .proven else {
                // Nur ein vorübergehendes Scheitern zählt als Ausfall; ein Widerspruch des Katalogs bleibt einer.
                if proof == .transient { StampOutageCounter.shared.note(sourceID: identity.sourceID) }
                return
            }
            // Herkunft: Eine Behauptung aus einer früheren Öffnung des Schreib-Tors stempelt nicht, auch wenn
            // das Tor jetzt offen ist. Synchron vor dem Trichter, ohne `await` seit dem Nachweis; der Fortschritt wird gespeichert.
            guard TitleGroupingReleaseGate.generation == claim.generation else { return }
            TitleStampProbe.current?.beforeSave?()
            for row in rows {
                SyncedTitleFields.fill(
                    row, titleKey: claim.titleKey, seasonNumber: claim.episode?.season,
                    episodeNumber: claim.episode?.episode, parentSeriesStreamID: claim.parentSeriesStreamID
                )
            }
        } catch {
            // Kein Nachweis heißt kein Stempel; der Fortschritt des Aufrufers wird trotzdem gespeichert. Ein Wurf ist vorübergehend.
            StampOutageCounter.shared.note(sourceID: identity.sourceID)
            logQuietFailure(error, "WatchProgressRepository.stampTitle")
        }
    }

    /// D1 (b): Ein Film behält ab 95 % seine Zeile mit `finished = true`, wenn die Fabrik zur Behauptung ein Ziel liefert.
    /// Das braucht keinen Katalognachweis (die Marke betrifft nur die eigene Zeile); ohne Ziel — immer bei geschlossenem
    /// Gate oder ausgeschaltetem Schalter — wird wie heute gelöscht und nichts gelesen.
    func keepsFinishedFilm(_ claim: ProgressTitleClaim?, identity: WriteIdentity) -> Bool {
        guard identity.kind == .vod, let claim, claim.kind == .vod else { return false }
        return claim.target(sourceID: identity.sourceID, userEnabled: TitleGroupingUserSetting.isEnabled()) != nil
    }

    // MARK: - Nachweis (Regeln in `TitleProof`)

    /// Der Nachweis gilt genau dann, wenn die Kennung, die der Katalog dem Anker trägt (`TitleProof`), die behauptete ist.
    func proves(
        _ claim: ProgressTitleClaim, identity: WriteIdentity, directory: TitleProof.DirectoryRead = .inline
    ) throws -> Bool {
        try proof(claim, identity: identity, directory: directory) == .proven
    }

    /// Ein fehlender aktueller Stempel kann sich erholen, ein belegter Widerspruch zählt nie als Ausfall.
    enum StampProof { case proven, permanent, transient }

    private func anchorProof(_ verdict: TitleProof.AnchorVerdict, claim: ProgressTitleClaim) -> StampProof {
        switch verdict {
        case .proven(let key): key == claim.titleKey ? .proven : .permanent
        case .permanent: .permanent
        case .transient: .transient
        }
    }

    func proof(
        _ claim: ProgressTitleClaim, identity: WriteIdentity, directory: TitleProof.DirectoryRead = .inline
    ) throws -> StampProof {
        let sourceID = identity.sourceID
        let hooks = TitleStampProbe.current?.hooks
        switch claim.kind {
        case .vod:
            let verdict = try TitleProof.anchorVerdict(
                sourceID: sourceID, kind: .vod, anchorStreamID: identity.streamID, in: modelContext, hooks: hooks
            )
            return anchorProof(verdict, claim: claim)
        case .series:
            switch try ChannelFetch.sourceKind(sourceID: sourceID, in: modelContext) {
            case .xtream:
                guard let parent = claim.parentSeriesStreamID, let episode = claim.episode else { return .permanent }
                // Die Folgenliste wird in derselben Klammer gelesen — Marker und Stempel stehen davor und danach.
                let verdict = try TitleProof.anchorVerdict(
                    sourceID: sourceID, kind: .series, anchorStreamID: parent, in: modelContext, hooks: hooks
                ) {
                    TitleProof.episodeListAllows(
                        try TitleProof.episodeListVerdict(
                            streamID: identity.streamID, parent: parent, sourceID: sourceID, in: self.modelContext, hooks: hooks
                        ),
                        claimed: episode, requireList: false
                    )
                }
                return anchorProof(verdict, claim: claim)
            case .m3uURL:
                guard claim.parentSeriesStreamID == nil, let episode = claim.episode else { return .permanent }
                return try m3uProof(claim, identity: identity, episode: episode, directory: directory, hooks: hooks)
            case .stalker:
                return .permanent
            }
        case .live:
            return .permanent
        }
    }

    private func m3uProof(
        _ claim: ProgressTitleClaim, identity: WriteIdentity, episode: EpisodeNumbering,
        directory: TitleProof.DirectoryRead, hooks: TitleProof.Hooks?
    ) throws -> StampProof {
        switch try TitleProof.m3uEpisodeVerdict(
            sourceID: identity.sourceID, streamID: identity.streamID, expected: episode, in: modelContext, hooks: hooks,
            directory: directory
        ) {
        case .proven(let titleKey, _): return titleKey == claim.titleKey ? .proven : .permanent
        case .permanent: return .permanent
        case .transient: return .transient
        }
    }
}
