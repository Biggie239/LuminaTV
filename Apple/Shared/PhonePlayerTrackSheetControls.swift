#if os(iOS)
import IPTVDesignSystem
import IPTVPlayerSession
import IPTVEPG
import IPTVPlayback
import SwiftUI

// Ausgelagert aus `PhonePlayerTrackSheet.swift` (Datei-Längen-Gate): Die Anbindung des Blatts
// an `VLCPlayerControls` — Öffnen, Schließen, Overlay-Aufbau und die Weitergabe der Auswahl an
// die Engine. Reine Verschiebung; das Blatt selbst bleibt drüben und kennt weiterhin weder
// Engine noch Auto-Hide-Timer.
// MARK: - VLCPlayerControls-Anbindung

// Extension statt Änderung an `VLCPlayerControls` selbst (Muster `TVPlayerPanels.swift`, s. dortige
// Doku): hält `VLCPlayerControls.swift` schlank. Braucht Zugriff auf zuvor bereits nicht-`private`
// Members (`audioTracks`/`subtitleTracks`/`bump()`/`refreshTracks()`) plus die neuen
/// `isTrackSheetOpen`/`reduceMotion` (dort ebenfalls NICHT `private` deklariert, exakt aus demselben
/// Grund wie `openPanel`).
extension VLCPlayerControls {
    /// Reduce-Motion-bewusste Ein-/Ausblende-Animation fürs Sheet (Task-Vorgabe).
    var trackSheetAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.28)
    }

    /// Öffnet das Sheet: frische Tracks (können nach dem ersten `.playing` nachgemeldet worden
    /// sein, identisch zur bisherigen `Menu`-Refresh-Regel) + Interaktion zählt als Bedienung.
    private func openTrackSheet() {
        bump()
        refreshTracks()
        // Aktive Spur-IDs beim Öffnen aus der Engine seeden — danach führt die
        // Auswahl den State selbst mit (s. `selectedAudioSelection`-Doku in `VLCPlayerControls.swift`).
        selectedAudioSelection = engine.currentAudioSelection
        selectedSubtitleSelection = engine.currentSubtitleSelection
        // B-669: gleiche Begründung, gleicher Weg — die Engine setzt das Tempo bei jedem neuen Titel
        // zurück, also gilt beim Öffnen ihr Wert und nicht der zuletzt angetippte.
        selectedPlaybackRate = engine.playbackRate
        withAnimation(trackSheetAnimation) {
            isTrackSheetOpen = true
        }
    }

    /// Gemeinsamer Schließen-Pfad für X UND Tap-außerhalb.
    private func closeTrackSheet() {
        bump()
        withAnimation(trackSheetAnimation) { isTrackSheetOpen = false }
    }

    /// **Der Sekundentakt umschließt seit B-732 nur noch die Bedienung selbst, nicht die Sheets.**
    ///
    /// Vorher lag er um diesen ganzen ZStack — und damit um die Senderliste mit ihren 95 Zeilen.
    /// Jeder Tick zwang SwiftUI, die komplette Liste neu zu vermessen; das war die gemessene
    /// Ursache des Scroll-Stotterns (Belege am `body` von `VLCPlayerControls`).
    ///
    /// **Warum der Takt trotzdem hier bleibt und nicht tiefer wandert:** Die Live-Fortschritts-
    /// anzeige in `PhonePlayerLiveOverlay` hat keinen eigenen Zeitgeber — sie liest `Date()` und
    /// lebt davon, dass ihr Elternteil sekündlich neu ausgewertet wird. Ein Verschieben des Takts
    /// nach innen hätte den Balken stehen lassen.
    ///
    /// **Die Sheets brauchen die Zeit nicht** — nachgeprüft: weder die beiden Layer noch
    /// `PhonePlayerTrackSheet` oder `PhoneChannelListSheet` lesen `time`. Die Amber-Markierung des
    /// laufenden Senders bleibt über den beobachtbaren `PlayerZapController` aktuell, nicht über
    /// den Takt.
    @ViewBuilder
    func iosOverlay() -> some View {
        ZStack {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                phonePlayerOverlay(time: overlayTime)
                    .playerSurfaceGesture(
                        allowsZap: allowsSurfaceZap,
                        onDecision: { decision in
                            // **Nur der Zap wandert weiter** (B-717): Der Schließ-Wisch
                            // behält die Fläche, die er immer hatte — die nackte Videofläche.
                            // Ließe man ihn hier durch, gälte er neu auch über den sichtbaren
                            // Knöpfen und auf Detailseiten von Filmen, wo gar nicht gezappt wird.
                            // Das wäre eine Verhaltensänderung außerhalb des Auftrags,
                            // ausgerechnet auf der Fläche mit den Bedienelementen.
                            guard case .zap = decision else { return }
                            onSurfaceGesture?(decision)
                        }
                    )
            }

            if isTrackSheetOpen {
                trackSheetLayer
            }
            if isChannelListOpen, let zapController {
                channelListLayer(zapController)
            }
            programmeInfoLayer
        }
    }

    /// Ausgelagert aus `iosOverlay()` (SwiftLint `function_body_length`) — reine Konstruktion,
    /// kein eigener Zustand.
    private func phonePlayerOverlay(time: PlaybackTime?) -> some View {
        PhonePlayerOverlay(
            title: item.playerTitle,
            categoryLabel: context?.categoryLabel,
            isLive: item.kind == .live,
            time: time,
            playbackState: playbackState,
            gravity: gravity,
            isTrackSheetOpen: isTrackSheetOpen,
            isChannelListOpen: isChannelListOpen,
            isProgrammeInfoOpen: isProgrammeInfoShown,
            onOpenProgrammeInfo: item.kind == .live ? { openProgrammeInfo() } : nil,
            // B-533⑤ Task 3 (11c): read-only Durchreichung bis ins Overlay — Doku an den
            // jeweiligen `PhonePlayerOverlay`-Feldern.
            zapController: zapController,
            liveEPGStore: liveEPGStore,
            liveLookup: item.epgChannelLookup,
            liveLogoURLFallback: context?.posterURL ?? item.logoURL, liveEPGIconFallback: item.epgIconKey,
            // B-668: **`portraitPosterURL`, nicht `posterURL`** — Letzteres darf ein Backdrop
            // tragen, und das im 2:3-Rahmen sähe aus wie ein Fehler. Der Rückfall
            // auf `item.logoURL` deckt die Wege ab, die gar keinen Kontext mitgeben
            // (M3U-Serienepisoden); das ist wie überall sonst in der App ein Hochformat-Bild.
            posterURL: context?.portraitPosterURL ?? item.logoURL,
            onDismiss: onDismiss,
            onTogglePlayback: {
                bump()
                togglePlayback()
            },
            onSkipBackward: { skip(seconds: -10, time: time) },
            onSkipForward: { skip(seconds: 10, time: time) },
            onGravityCycle: {
                let next = gravity.nextButtonMode(supportsFixedRatios: true)
                gravity = next
                engine.setVideoGravity(next)
                bump()
            },
            scrubBinding: scrubBinding(time: time),
            onScrubEditingChanged: { editing in
                guard let time else { return }
                if editing {
                    scrubState.begin(at: time.position)
                } else if let duration = time.duration {
                    finishScrubbing(duration: duration)
                }
            },
            onScrubBeganAt: { scrubState.begin(at: limitedScrubPosition($0)) },
            onScrubMovedTo: { scrubState.move(to: limitedScrubPosition($0)) },
            onScrubDragEnded: {
                guard let duration = time?.duration else { return }
                finishScrubbing(duration: duration)
            },
            onOpenTrackSheet: openTrackSheet,
            onOpenChannelList: channelListOpener,
            archive: overlayArchive,
            onStartFromBeginning: archiveActions.map { actions in { bump(); actions.startFromBeginning() } },
            onReturnToLive: archiveActions.map { actions in { bump(); actions.returnToLive() } }
        )
    }

    private func scrubBinding(time: PlaybackTime?) -> Binding<TimeInterval> {
        Binding(
            get: { scrubState.isActive ? scrubState.position : (time?.position ?? 0) },
            set: { scrubState.update(to: limitedScrubPosition($0)) }
        )
    }

    /// Zeitversetzt bleibt der Finger an der Live-Kante stehen (F1: rechts geklemmt).
    func limitedScrubPosition(_ seconds: TimeInterval) -> TimeInterval {
        timeShiftedArchive?.controls.clampedOffset(seconds, now: .now) ?? seconds
    }

    private var channelListOpener: (() -> Void)? {
        (item.kind == .live && canZap) ? { openChannelList() } : nil
    }

    private func openChannelList() {
        bump()
        withAnimation(trackSheetAnimation) {
            isChannelListOpen = true
        }
    }

    private func closeChannelList(cancelSelection: Bool) {
        if cancelSelection {
            onCancelChannelSelection?()
        }
        bump()
        withAnimation(trackSheetAnimation) { isChannelListOpen = false }
    }

    @ViewBuilder
    private var trackSheetLayer: some View {
        ZStack(alignment: .trailing) {
            // Tap außerhalb schließt — greift NUR bei offenem Sheet (dieser Layer existiert nur
            // dann) und liegt über der Einfachtipp-Toggle-Fläche in `PlayerPlaybackSurface`, die
            // dadurch strukturell keinen Tap mehr erreicht, solange das Sheet offen ist (keine
            // Kollision zwischen „Tap außerhalb schließt" und „Einfachtipp toggelt Controls").
            Color.clear
                .contentShape(.rect)
                .ignoresSafeArea()
                .onTapGesture(perform: closeTrackSheet)
                .accessibilityHidden(true)

            PhonePlayerTrackSheet(
                audioTracks: audioTracks,
                subtitleTracks: subtitleTracks,
                currentAudioSelection: selectedAudioSelection,
                currentSubtitleSelection: selectedSubtitleSelection,
                onSelectAudio: { track in
                    bump()
                    engine.setAudioTrack(track.id)
                    selectedAudioSelection = .track(track.id)
                },
                onSelectSubtitle: { track in
                    bump()
                    engine.setSubtitleTrack(track?.id)
                    selectedSubtitleSelection = track.map { .track($0.id) } ?? .off
                },
                currentRate: selectedPlaybackRate,
                // B-669: Bei Live gibt es den Abschnitt gar nicht — ein laufender Sender lässt sich
                // nicht schneller abspielen.
                onSelectRate: item.kind == .live ? nil : { choice in
                    bump()
                    engine.setPlaybackRate(choice)
                    selectedPlaybackRate = choice
                },
                onClose: closeTrackSheet
            )
            .transition(.move(edge: .trailing).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private func channelListLayer(_ zapController: PlayerZapController) -> some View {
        ZStack(alignment: .trailing) {
            Color.clear
                .contentShape(.rect)
                .ignoresSafeArea()
                .onTapGesture { closeChannelList(cancelSelection: true) }
                .accessibilityHidden(true)

            PhoneChannelListSheet(
                sourceID: zapController.context.sourceID,
                groupTitle: zapController.context.groupTitle,
                zapController: zapController,
                onSelect: { rawIndex in
                    let committed = await onSelectChannel?(rawIndex) ?? false
                    if committed {
                        closeChannelList(cancelSelection: false)
                    }
                    return committed
                },
                onClose: { closeChannelList(cancelSelection: true) }
            )
            .transition(.move(edge: .trailing).combined(with: .opacity))
        }
    }
}
#endif
