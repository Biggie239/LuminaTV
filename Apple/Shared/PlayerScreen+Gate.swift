import AVKit
import SwiftUI
import IPTVModels
import IPTVSync
import IPTVPlayerSession

/// **Der Player hinter dem Tor der harten Grenze** (B-876 PR 6, Plan Abschnitt 3).
///
/// Jede Wiedergabe der App läuft über `PlayerScreen`; das Tor sitzt deshalb hier und nicht an den
/// Aufrufstellen — ein vergessener Einstieg kann nichts abspielen. Der eigentliche Player
/// (`PlayerScreenContent`) entsteht erst nach der Freigabe: Bis dahin gibt es keine Engine, keinen
/// Auflöse-Aufruf und keine Anmeldung beim Anbieter.
///
/// - **Die Sitzung gehört diesem Wrapper.** Das Tor prüft immer die *laufende* Wiedergabe
///   (`session.currentItem`), nicht den Titel, mit dem der Player gestartet wurde: Zappen und
///   „nächste Folge" tauschen den Inhalt, und jeder Wechsel verlangt eine neue Prüfung. Der Player
///   wird dabei nicht neu aufgebaut, nur verdeckt, bis das Ergebnis da ist.
/// - **Gesperrt beim Start:** Es erscheint das Tor („Gesperrt", „PIN eingeben", „Schließen").
///   Eine aus Bild-in-Bild übergebene Sitzung wird dabei beendet (`terminateForParentalLock`, ein
///   einziger Abschlussweg, gleich in welcher Reihenfolge Tor und Verschwinden kommen): Nach der PIN
///   startet ein frischer Ladevorgang mit eigener Engine (kein zweites Übernehmen der abgebauten).
/// - **Hintergrund:** Die Sitzung sperrt, Bild-in-Bild läuft weiter, nichts wird abgebaut oder
///   pausiert. Erst bei der Rückkehr verdeckt das Tor den Player und pausiert ihn, bis feststeht,
///   ob der Titel gesperrt ist: erlaubt, dann läuft er weiter; gesperrt, dann ersetzt das Tor ihn.
/// B-908 P5e: M3U-Verzeichniskontext für den titelweiten Folgenstand beim Folgenstart (falls von der M3U-Serienseite geöffnet).
struct TitleEpisodeDirectoryContext: Sendable, Equatable {
    let ref: SeriesDirectoryRef
    let titleKey: String?
}

struct PlayerScreen: View {
    @State private var session: PlayerSessionModel
    /// Der AVKit-Controller des Restore (nur für den ersten Aufbau; nach der Sperre irrelevant).
    private let resumeController: AVPlayerViewController?
    /// Die Quelle, falls der Player keine kennt (lokale Datei): für das Prüfziel.
    private let fallbackSourceID: UUID?
    /// B-908 P4b / P5e: „titelweit lesen: ja“ — nur ein Wahrheitswert von der Seite, nie eine Position.
    private let titleResume: Bool
    /// B-908 P5e: optionaler M3U-Verzeichnisanker für den titelweiten Folgenstart.
    private let titleEpisodeDirectory: TitleEpisodeDirectoryContext?
    /// B-907 PR 5b: Der Serienkontext, nur bei frischem Start. Aus einer Rückkehr aus Bild-in-Bild wird er verworfen
    /// (Grenzliste Zeile 3): Dort geht nichts ins Netz, der Player liest nur den Speicher.
    private let segmentContext: SeriesSegmentContext?
    private let onPlaybackBegan: ((PlayableItem) -> Void)?
    /// B-908 P4e-2: das Angebot „Andere Fassung wählen“ der Detailseite für die Fehleransicht; Vorgabe `nil`.
    private let versionOffer: PlayerVersionOffer?
    /// B-908 P4e-2: die Fehleridentität dieses Starts, außerhalb des austauschbaren Inhalts.
    @State private var errorGate = PlayerErrorActionGate()

    init(
        item: PlayableItem,
        source: SourceSnapshot?,
        resumePolicy: PlaybackResumePolicy = .automatic,
        resumeSession: PiPPlaybackHolder.Session? = nil,
        context: PlayerOverlayContext? = nil,
        autoplayQueue: EpisodeAutoplayQueue? = nil,
        titleResume: Bool = false,
        titleEpisodeDirectory: TitleEpisodeDirectoryContext? = nil,
        segmentContext: SeriesSegmentContext? = nil,
        onPlaybackBegan: ((PlayableItem) -> Void)? = nil,
        versionOffer: PlayerVersionOffer? = nil
    ) {
        self.onPlaybackBegan = onPlaybackBegan
        // Die Rückkehr aus Bild-in-Bild bekommt nie ein Angebot (die Seite, die es gäbe, ist nicht mehr die des Starts).
        self.versionOffer = PlayerOfferRule.carried(versionOffer, isRestoringFromPiP: resumeSession != nil)
        self.segmentContext = SeriesSegmentContextRule.carried(segmentContext, isRestoringFromPiP: resumeSession != nil)
        resumeController = resumeSession.flatMap(\.controller)
        fallbackSourceID = source?.id
        self.titleResume = titleResume
        self.titleEpisodeDirectory = titleEpisodeDirectory
        _session = State(initialValue: PlayerSessionModel(
            item: item,
            source: source,
            resumePolicy: resumePolicy,
            resumeSession: resumeSession.map { .init(engine: $0.engine, downloadLease: $0.downloadLease) },
            context: context,
            autoplayQueue: autoplayQueue,
            // B-777: Anmeldung und Abmeldung beim Tracker liegen als Paar im Sitzungsmodell.
            presence: PlayerPresencePort(
                began: { PlayerPresenceTracker.shared.register() },
                ended: { PlayerPresenceTracker.shared.unregister() }
            )
        ))
    }

    /// Das Ziel folgt der laufenden Wiedergabe. Quelle, Art, Kennung und — wo bekannt — Gruppe und
    /// Serientitel genügen für die Prüfung; das Tor zeigt den Titel nie.
    private var lockTarget: ContentLockTarget {
        let item = session.currentItem
        return .playable(
            sourceID: item.sourceID ?? fallbackSourceID, kind: item.kind, streamID: item.streamID,
            groupTitle: item.groupTitle, seriesTitle: item.seriesTitle,
            allowsMissingRow: item.localDownloadID != nil, parentSeriesStreamID: item.parentSeriesStreamID,
            isXtreamEpisode: item.isXtreamEpisode
        )
    }

    var body: some View {
        ParentalTargetGate(
            target: lockTarget, showsCloseButton: true, followsTarget: true, defersInBackground: true,
            onLocked: { session.terminateForParentalLock() },
            content: { isCovered in
                // Das Tor spiegelt sich live in die Fehleridentität: Abgedeckt wirkt keine gebundene Aktion.
                // swiftlint:disable:next redundant_discardable_let
                let _ = errorGate.setCovered(isCovered)
                PlayerScreenContent(
                    session: session, resumeController: resumeController, isCovered: isCovered, titleResume: titleResume,
                    titleEpisodeDirectory: titleEpisodeDirectory,
                    segmentContext: segmentContext, onPlaybackBegan: onPlaybackBegan,
                    versionOffer: versionOffer.map { PlayerBoundOffer(offer: $0, gate: errorGate) }
                )
            }
        )
        // Der Bildschirm geht weg, während das Tor noch prüft: ein nicht übernommener Restore endet hier.
        .onDisappear { session.finishUnadoptedRestore() }
    }
}
extension PlayerScreenContent {
    /// Alles, was das Sitzungsmodell aus der App-Umgebung braucht.
    var playerDependencies: PlayerSessionModel.Dependencies {
        var dependencies = PlayerSessionModel.Dependencies(
            engineFactory: engineFactory,
            pipHolder: pipHolder,
            downloadFileLeasing: downloadUIController,
            sourceHolding: downloadUIController,
            modelContainer: modelContext.container,
            onDismissRequested: { dismiss() },
            onZapAnnouncement: { title in
                #if os(iOS)
                AccessibilityNotification.Announcement(
                    String(localized: "Sender: \(String(title))")
                ).post()
                #endif
            }
        )
        // B-876: Der Zapp-Kern überspringt einzeln gesperrte Sender (ohne Jugendschutz: `.off`).
        dependencies.contentLock = parentalControl.snapshotBox
        // B-907 PR 5b: Der Zugang zu den Abschnittsmarken. In DEBUG hat der lokale Testanbieter Vorrang (nur mit
        // Startargument, ohne Netz). Sonst gibt es ihn nur mit Dienst **und** eingeschaltetem Schalter; ohne ihn
        // gibt es keinen Knopf und keinen Kontakt zu IntroDB. Die Folgenbindung gilt seit B-931 auch ohne Zugang.
        #if DEBUG
        // `weak`: Die Sitzung hält die Abhängigkeiten, der Anbieter darf sie nicht zurückhalten.
        let uiTestAccess = UITestEpisodeSegments.access(
            durationSource: { [weak session] in session?.engine?.playbackTime?.duration }
        )
        #else
        let uiTestAccess: EpisodeSegmentsAccess? = nil
        #endif
        dependencies.episodeSegments = EpisodeSegmentAccessAttachment.access(
            service: episodeSegmentService, defaults: .standard, context: segmentContext, override: uiTestAccess
        )
        if titleResume {
            dependencies.titleResume = titleResumeAccess
            dependencies.titleEpisodeResume = titleEpisodeResumeAccess
        }
        return dependencies
    }
}

extension PlayerScreenContent {
    /// **Der Zugang zum Titelstand** (B-908 P4b): Das Ticket wird bei jedem Aufruf frisch gelesen (Stempel aus
    /// Einstieg, Sperr- und Katalogzähler und Tor-Generation, dazu der Sperrstand) und ist `nil`, solange das
    /// Lese-Tor zu ist — dann geht der Start den Basisweg. Der Nutzerschalter ist eingefroren (die Seite arbeitete).
    var titleResumeAccess: TitleResumeAccess {
        TitleResumeAccess(
            ticket: { [parentalControl] entry in
                let gate = TitleGroupingReadGate.snapshot
                guard gate.isOpen else { return nil }
                return TitleResumeAccess.Ticket(
                    stamp: TitleDeckStamp(
                        entry: entry, revision: parentalControl.revision, catalogEpoch: parentalControl.catalogEpoch,
                        gateGeneration: gate.generation
                    ),
                    locks: parentalControl.lockSnapshot
                )
            },
            read: { container, entry, locks in
                try await DetailVersionReading.liveStand(container, entry, locks, true)
            }
        )
    }

    /// **Der Zugang zum titelweiten Folgenstand beim Folgenstart** (B-908 P5e, D6, A8):
    /// Xtream liest über `parentSeriesStreamID` samt `SeriesEpisodeListEpoch.current`, M3U über den
    /// Verzeichnisanker (`titleEpisodeDirectory`) mit `listEpoch == 0`.
    var titleEpisodeResumeAccess: TitleEpisodeResumeAccess {
        let directory = titleEpisodeDirectory
        return TitleEpisodeResumeAccess(
            ticket: { [parentalControl] item in
                let gate = TitleGroupingReadGate.snapshot
                guard gate.isOpen, item.kind == .series, let sourceID = item.sourceID else { return nil }
                let entry: TitleEntryRef
                let listEpoch: Int
                if let parent = item.parentSeriesStreamID {
                    entry = .series(sourceID: sourceID, streamID: parent)
                    listEpoch = SeriesEpisodeListEpoch.current
                } else if let directory, directory.ref.sourceID == sourceID {
                    entry = .directory(directory.ref)
                    listEpoch = 0
                } else {
                    return nil
                }
                return TitleEpisodeResumeAccess.Ticket(
                    deck: TitleDeckStamp(
                        entry: entry, revision: parentalControl.revision, catalogEpoch: parentalControl.catalogEpoch,
                        gateGeneration: gate.generation
                    ),
                    listEpoch: listEpoch,
                    locks: parentalControl.lockSnapshot
                )
            },
            read: { container, item, ticket in
                let directoryTitleKey = directory?.titleKey
                return try await ChannelCacheRepository.make(modelContainer: container).titleEpisodeStands(
                    entry: ticket.deck.entry,
                    directoryTitleKey: directoryTitleKey,
                    ownEpisodeStreamIDs: [item.streamID],
                    locks: ticket.locks,
                    userEnabled: true
                )
            }
        )
    }
}

/// **Wann die Sitzung einen Zugang zu den Abschnittsmarken bekommt** (B-907 PR 5b, Grenzliste Zeilen 11 und 25).
/// Eigene Funktion, damit die Regel ohne View prüfbar ist: Ein Testanbieter (`override`, nur DEBUG) gewinnt; sonst
/// braucht es den Dienst und den eingeschalteten Schalter. Die IMDb-Nummer liest der Zugang erst beim Start der
/// Folge aus dem Kontext (R2), nicht hier.
enum EpisodeSegmentAccessAttachment {
    @MainActor
    static func access(
        service: (any EpisodeSegmentProviding)?, defaults: UserDefaults, context: SeriesSegmentContext?,
        override: EpisodeSegmentsAccess?
    ) -> EpisodeSegmentsAccess? {
        if let override { return override }
        guard let service, SkipOfferSetting.isEnabled(defaults) else { return nil }
        return EpisodeSegmentsAccess(provider: service, seriesIMDbID: { context?.imdbID })
    }
}
