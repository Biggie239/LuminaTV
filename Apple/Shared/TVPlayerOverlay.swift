#if os(tvOS)
import IPTVDesignSystem
import IPTVPlayerSession
import IPTVModels
import IPTVPlayback
import SwiftUI

/// 8b-Player-Overlay (tvOS, B-533④ Task 3, Handoff „LuminaTV Content Screens" #8b): ersetzt das
/// bisherige Glass-Karten-Layout + `tvOSProgress` in `VLCPlayerControls` durch das CINÉ-Redesign —
/// Scrim oben+unten, Kopfzeile (Status-Chip + Poster + Titel/Kategorie, „Endet um"), Amber-
/// Scrubber mit Zeit/Restzeit, Chip-Reihe + Hint-Zeile. Reine Anzeige + Interaktions-Callbacks:
/// Auto-Hide, `bump()`, `controlsInteractionRevision` und Track-Refresh bleiben unverändert in
/// `VLCPlayerControls` (B-529, unangetastet) — dieser Typ kennt weder Engine noch Auto-Hide-Timer.
///
/// Referenzwerte (Ränder, Schriftgrößen, Abstände) sind 1:1 aus dem Handoff-Mock (Referenz-Canvas
/// 1920×1080) übernommen — Projekt-Konvention für tvOS-Layouts (siehe `TVMovieDetailLayout`).
///
/// B-533④ Task 4: Die zwei Panel-Chips „Audio & Untertitel" / „Info" sind jetzt verdrahtet — sie
/// öffnen `TVPlayerTrackPanel`/`TVPlayerInfoPanel` (`TVPlayerPanels.swift`), gerendert vom
/// Aufrufer (`VLCPlayerControls.tvOSOverlay(time:)`) als eigener Layer ÜBER dieser Ansicht; die
/// Panel-Offen-Zustände selbst kennt `TVPlayerOverlay` NICHT (nur die beiden Öffnen-Closures).
/// „Audio & Untertitel" ist IMMER sichtbar (Live + VOD, Handoff-Vorgabe) — anders als „Neu
/// starten" (weiterhin NUR bei VOD/Serie, ein Sprung an Position 0 wäre
/// bei LiveTV unsinnig, Gating spiegelt die `if let time`-Bedingung des Scrubbers). „Info"
/// erscheint nur, wenn `context.summary` etwas trägt (Handoff-Vorgabe, s. `chipsAndHintRow`).
/// Weil „Audio & Untertitel" seit dieser Task IMMER (ungegatet) da ist, entfällt der frühere
/// `liveFocusFallback` ersatzlos — der Chip garantiert jetzt selbst mindestens ein fokussierbares
/// Element im Live-Zustand (s. Begründung an `trackChip`).
///
/// B-533④ Task 6 (Handoff #9a): die Kopfzeile (`headerRow` + Poster/Titel/„Endet um"/NEU LIVE-
/// Pille) wohnt seit dieser Task NICHT mehr hier, sondern in `PlayerZapBanner.swift`
/// (`extension TVPlayerOverlay`, SE-0169 non-private wie bei `TVPlayerPanels.swift`/
/// `VLCPlayerControls`) — Datei-Längen-Gate (diese Datei lag bereits nahe der SwiftLint-
/// `file_length`-Warnschwelle). `isLive` steuert dort die LIVE-Pille statt „Endet um".
struct TVPlayerOverlay: View {
    let title: String
    /// `nil` bei LiveTV (siehe `VLCPlayerControls.body`) — blendet Scrubber, Zeiten und „Endet um"
    /// komplett aus, analog zum bisherigen `tvOSProgress`. Die Live-Variante (9a: kein Scrubber,
    /// LIVE-Pille statt „Endet um") nutzt stattdessen `isLive` (s. dort).
    let time: PlaybackTime?
    let playbackState: PlaybackState
    let context: PlayerOverlayContext?
    /// Bestehende ±10s-Klemm-Logik (B-529) — wandert vom früheren Play/Pause-Button an den jetzt
    /// vorfokussierten Scrubber (Handoff-Vorgabe „Links/Rechts am Scrubber = ±10 s").
    let onSeek: (MoveCommandDirection) -> Void
    /// B-582: Vorzeichenbehaftete Sprungweite des letzten Spulbefehls in Sekunden; `nil` blendet
    /// das Stufen-Abzeichen aus. Reine Anzeige — die Stufenlogik selbst lebt als `SeekAccelerator`
    /// in `IPTVPlayback`, der Zustand in `VLCPlayerControls`.
    let seekFeedback: TimeInterval?
    /// Klick auf den fokussierten Scrubber schaltet Play/Pause (Handoff-Vorgabe).
    let onTogglePlayback: () -> Void
    /// „Neu starten"-Chip: `engine.seek(to: 0)` + `bump()` liegen beim Aufrufer (`VLCPlayerControls`).
    let onRestart: () -> Void
    /// Öffnet `TVPlayerTrackPanel` beim Aufrufer — `refreshTracks()` (Timing wie iOS) und
    /// `bump()` liegen dort (B-533④ Task 4).
    let onOpenTrackPanel: () -> Void
    /// Öffnet `TVPlayerInfoPanel`.
    let onOpenInfoPanel: () -> Void
    /// B-890: Ob der Chip „Info" erscheint, entscheidet der Aufrufer — bei Film und Serie wie
    /// bisher `context?.summary != nil`, bei Live eine vorhandene Beschreibung der laufenden Sendung.
    let showsInfoChip: Bool
    /// B-540: Der VLC-Pfad schaltet auf Apple TV zwischen Einpassen und Füllen um.
    let videoGravity: VideoGravity
    let onToggleFitFill: () -> Void
    /// Setzt den Auto-Hide-Zähler nach einer tatsächlichen Fokusbewegung zurück.
    let onFocusInteraction: () -> Void
    /// B-533④ Task 6: `true` bei LiveTV — zeigt die LIVE-Pille statt „Endet um" (`PlayerZapBanner
    /// .swift`, gemoved `headerRow`).
    let isLive: Bool
    /// B-904 PR 3: Logo-Schlüssel des laufenden Senders (`item.epgIconKey`) für den Kopf, bewusst ohne Vorgabe.
    let liveEPGIcon: EPGIconKey?
    /// Nur mit geladener Gruppen-Session sind Senderwechsel tatsächlich verfügbar.
    let canZap: Bool
    /// B-891 PR 5: „von vorn" (Angebot oder zeitversetzt). `nil` = Live ohne Angebot bzw. ohne
    /// Gate — das Overlay zeichnet dann exakt wie vorher. Die Aktionen gehen an die Sitzung.
    var archive: ArchiveControlsState?
    var onStartFromBeginning: (() -> Void)?
    var onReturnToLive: (() -> Void)?
    /// B-941: Ein Panel liegt über der Bedienung (der Aufrufer nimmt sie dann per `.disabled` aus der Fokuskette).
    var isPanelOpen = false
    /// B-942: Ob die Bedienung gerade sichtbar ist (der Aufrufer blendet sie nur per Deckkraft aus). Jedes Einblenden setzt den
    /// Fokus auf den Startfokus (`revealFocusTarget`), egal womit eingeblendet wurde (Klick, Wisch, Play/Pause, Spulen).
    var isShown = true
    private enum FocusTarget: Hashable {
        case scrubber
        case restartChip
        /// B-891: „Von vorn" bzw. „Zurück zu Live" — am Platz von „Neu starten".
        case archiveChip
        case trackChip
        case infoChip
        case fitFillChip
    }

    @FocusState private var focusedElement: FocusTarget?
    /// B-941: Der Chip, der das offene Panel geöffnet hat („Wiedergabe“ oder „Info“), gesetzt in seiner Aktion. Nach dem Schließen
    /// kehrt der Fokus dorthin zurück statt auf den Startfokus (Nutzerentscheid 2026-12-06), und das Ziel ist verbraucht.
    @State private var panelReturnTarget: FocusTarget?
    /// B-942: Offenes zweites Fokussetzen nach dem Einblenden; jeder Sichtbarkeitswechsel bricht es ab.
    @State private var revealFocusTask: Task<Void, Never>?
    /// B-582: Das Stufen-Abzeichen blendet ohne Bewegungsreduktion weich ein. NICHT `private`
    /// (SE-0169, gleiches Muster wie bei `TVPlayerPanels.swift`): gelesen aus `seekStepBadge` in
    /// `TVPlayerOverlayTime.swift`.
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    /// B-605: Die Chips blendeten bis dahin über `IPTVTvFocusButtonStyle` ab, sobald der Aufrufer
    /// das Overlay per `.disabled(openPanel != nil)` aus der Fokuskette nahm. Nachdem der Stil das
    /// nicht mehr tut, tragen die Chips es selbst — bewusst NUR die Chips: Ein `.opacity` am
    /// Overlay-Wurzelknoten hätte zusätzlich Titel, Zeitanzeige, Scrubber und die Abdunkelung
    /// erfasst und damit das Video hinter einem offenen Panel HELLER gemacht
    /// (mein erster Versuch behauptete Wertgleichheit und war es nicht).
    @Environment(\.isEnabled) private var isEnabled

    /// Abblendung der Chips im deaktivierten Zustand — s. `isEnabled` oben.
    private static let disabledChipOpacity: Double = 0.45

    /// Maße der Bedienung aus der reinen Rechnung (R9-4): Ränder, Abstände von Kopf, Spulleiste, Live-Zeile und Chips, Spur 8
    /// und Knopf 32, Chip 56 / 24 / 16. Nicht `private` (SE-0169): `PlayerZapBanner.swift` (Kopfzeile, Live-Zeile) liest sie.
    static let metrics = PlayerChromeMetrics(windowWidth: 0, isTV: true)

    /// Gemessene Höhen für den Verlauf der Abdunklung (`PlayerChromePalette.Scrim`): Fläche, Kopfzeile, Spulleiste samt Zeiten.
    @State private var canvasHeight: CGFloat = 0
    @State private var headerHeight: CGFloat = 0
    @State private var scrubberSectionHeight: CGFloat = 0
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    /// R9-7: Marken der Folge für die Spulleiste (nur lesend, aus `PlayerScreen`).
    @Environment(\.playerSegmentMarks) private var segmentMarks

    var body: some View {
        ZStack {
            scrim

            headerRow
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
                .padding(.horizontal, Self.metrics.margin)
                .padding(.top, Self.metrics.headerTopInset)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            if let time {
                scrubberSection(time: time)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { scrubberSectionHeight = $0 }
                    .reportsPlayerBottomCluster()
                    .padding(.horizontal, Self.metrics.margin)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, Self.metrics.scrubberBottomInset)
            }

            chipsAndHintRow
                .reportsPlayerBottomCluster()
                .padding(.horizontal, Self.metrics.margin)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, Self.metrics.chipRowBottomInset)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { canvasHeight = $0 }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        // Scrubber ist das vorfokussierte Element bei VOD (Handoff-Vorgabe). Bei LiveTV gibt es
        // keinen Scrubber (`time == nil`) — `.trackChip` ist dort das einzige GARANTIERT
        // vorhandene Element (ungegatet, s. Typ-Doku) und übernimmt den Vorfokus explizit, statt
        // sich auf das implizite Fallback-Verhalten des Fokus-Systems zu verlassen.
        .defaultFocus($focusedElement, revealFocusTarget)
        // B-942: Nach dem Einblenden liegt der Fokus immer auf dem Startfokus (Nutzerentscheid 2026-12-15). Ohne das landete
        // ein Wisch nach unten, der die Bedienung holt, als Fokusbewegung in der Chip-Reihe auf „Füllen“. Gesetzt wird nach
        // dem Fokus-Durchlauf des Einblendens, sonst überschreibt ihn die noch laufende Wischbewegung. Ob der zweite Satz
        // nach `Task.yield()` am Gerät nötig ist, belegt erst die Geräteabnahme G3 (der Simulator kennt keinen Wisch).
        // Asynchroner Rücklauf: Jeder Wechsel von `isShown` bricht den offenen Rücklauf ab (`revealFocusTask`), damit er der
        // Bildfläche nach einem Ausblenden den Fokus nicht wieder nimmt. `isShown` selbst in der `Task` zu prüfen, läse nur die
        // eingefangene Kopie dieser Ansicht (immer `true`).
        .onChange(of: isShown) { _, shown in
            revealFocusTask?.cancel()
            revealFocusTask = nil
            // Beim Ausblenden holt sich die Bildfläche den Fokus selbst (`VLCVideoSurface.takingRemoteFocus()`, B-942).
            guard shown else { return }
            focusedElement = revealFocusTarget
            revealFocusTask = Task { @MainActor in
                await Task.yield()
                // Ein Ausblenden dazwischen bricht ab, sonst holte der Rücklauf den Fokus an die versteckte Bedienung zurück.
                guard !Task.isCancelled else { return }
                focusedElement = revealFocusTarget
            }
        }
        .onChange(of: focusedElement) { _, newTarget in
            // Beim Auto-Hide verschwindet das Fokusziel (`nil`) bewusst ohne neuen Timer. Jede
            // reale Bewegung innerhalb der sichtbaren Controls beginnt dagegen eine frische
            // Inaktivitätsperiode.
            if newTarget != nil {
                onFocusInteraction()
            }
        }
        // B-941: Nach dem Schließen eines Panels zurück auf das Element, das es geöffnet hat (sonst griff der Startfokus:
        // beim Film die Spulleiste, bei Live „Wiedergabe“). Ist es inzwischen verschwunden, auf „Wiedergabe“.
        .onChange(of: isPanelOpen) { _, open in
            guard !open, let target = panelReturnTarget else { return }
            panelReturnTarget = nil
            focusedElement = target == .infoChip && !showsInfoChip ? .trackChip : target
        }
        // B-890: Verschwindet der Chip „Info" unter dem Fokus (Sendungswechsel ohne Beschreibung),
        // ginge der Fokus verloren — er wandert auf „Wiedergabe".
        .onChange(of: showsInfoChip) { _, shown in
            if !shown, focusedElement == .infoChip { focusedElement = .trackChip }
        }
        // B-891: Dasselbe für „Von vorn" (das Angebot endet mit der Sendung) — Fokus auf „Wiedergabe".
        .onChange(of: archiveChip) { _, chip in
            if chip == nil, focusedElement == .archiveChip { focusedElement = .trackChip }
        }
    }

    /// Startfokus: bei Film und Serie die Spulleiste (Klick = Pause, Links/Rechts = Spulen), bei Live ohne Spulleiste
    /// „Wiedergabe“ — das einzige garantiert vorhandene Element (s. `trackChip`).
    private var revealFocusTarget: FocusTarget {
        time != nil ? .scrubber : .trackChip
    }

    // MARK: - Scrim

    /// Statischer Verlauf über die volle Höhe (`PlayerChromePalette.Scrim`, wie auf iPhone und iPad): Die Innenkanten der
    /// belegten Textbereiche liegen fest auf der Textdeckung, damit Sekundärtext auch über einem weißen Bild trägt. Belegt
    /// sind die Kopfzeile und unten die Spulleiste samt Zeiten (Film) bzw. die Live-Zeile (Live, reservierte Höhe), jeweils
    /// bis zum Bildrand. Die Chip-Reihe liegt darunter.
    private var scrim: some View {
        let metrics = Self.metrics
        let top = headerHeight > 0 ? metrics.headerTopInset + headerHeight + Spacing.s8 : 0
        let bottom: CGFloat
        if time != nil {
            bottom = scrubberSectionHeight > 0 ? metrics.scrubberBottomInset + scrubberSectionHeight + Spacing.s8 : 0
        } else {
            bottom = metrics.liveRowBottomInset + metrics.liveRowHeight + Spacing.s8
        }
        return PlayerChromePalette.Scrim(
            height: canvasHeight, topBlockHeight: top, bottomBlockHeight: bottom,
            increasedContrast: colorSchemeContrast == .increased,
            // Auf dem Apple TV steht in der Bildmitte nichts: Das Video bleibt dort unberührt.
            centerCoverage: 0
        ).gradient
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - B-891: „von vorn"

extension TVPlayerOverlay {
    enum ArchiveChip: Equatable {
        case startFromBeginning
        case returnToLive
    }

    /// Zeitversetzt: Scrubber, Kopfpille „Zeitversetzt", „Zurück zu Live", Links/Rechts spult.
    var isTimeShifted: Bool {
        isLive && archive?.mode == .timeShifted
    }

    /// Welcher Archiv-Chip steht. Das Angebot gilt nur bis zum Sendungsende; danach verschwindet
    /// der Chip bis zum nächsten Auffrischen selbst (`Date()` — `body` läuft im Sekundentakt von
    /// `VLCPlayerControls`).
    var archiveChip: ArchiveChip? {
        guard isLive, let archive else { return nil }
        if archive.mode == .timeShifted {
            return onReturnToLive != nil ? .returnToLive : nil
        }
        return onStartFromBeginning != nil && archive.showsOffer(now: Date()) ? .startFromBeginning : nil
    }
}

// MARK: - Kopfzeile
//
// B-533④ Task 6: nach `PlayerZapBanner.swift` verschoben (Datei-Längen-Gate) — `headerRow` +
// `pauseStatusChip`/`posterView`/`posterPlaceholder`/`titleAndCategory`/`endsAtPill` sowie die
// neue LIVE-Pille/`topRightPill`-Weiche wohnen dort in `extension TVPlayerOverlay`.

// MARK: - Scrubber + Zeiten

private extension TVPlayerOverlay {
    func scrubberSection(time: PlaybackTime) -> some View {
        VStack(alignment: .leading, spacing: Self.metrics.scrubberToTimeRowGap) {
            scrubberBar(time: time)
            timeRow(time: time)
        }
    }

    /// Vorfokussiertes, klickbares Element (Klick = Play/Pause, Links/Rechts = ±10s über
    /// `onSeek`) — KEIN System-`Slider` (Siri Remote hat keinen Scrub-Touch, Projekt-Konvention
    /// s. `VLCPlayerControls.tvOSProgress`-Vorgänger). `.buttonStyle(.borderless)` liefert die
    /// Fokus-Optik systemseitig (kein nachgebauter Fokus-Ring, Global Constraint) — der weiße
    /// Knob mit Amber-Glow ist bereits selbst ein deutliches visuelles Fokus-/Positionssignal.
    func scrubberBar(time: PlaybackTime) -> some View {
        Button(action: onTogglePlayback) {
            GeometryReader { proxy in
                let metrics = Self.metrics
                let hasKnob = (time.duration ?? 0) > 0
                let fraction = hasKnob ? min(max(time.position / (time.duration ?? 1), 0), 1) : 0
                ZStack(alignment: .leading) {
                    // R9-4: Spur 8, flaches Amber (`PlayerProgressBar`, Spur und Füllung aus `PlayerChromePalette`), Knopf 32.
                    // R9-7: Marken nur bei bekannter Dauer (der Knopf steht) und nie bei Live.
                    PlayerProgressBar(
                        progress: fraction, height: metrics.trackHeight,
                        marks: hasKnob ? PlayerSegmentMarksRule.spans(segmentMarks, isLive: isLive, duration: time.duration) : [],
                        markMinWidth: metrics.segmentMarkMinWidth
                    )
                        // B-575: Ohne bekannte Dauer (Laufzeit noch nicht ermittelt oder
                        // unbestimmter Stream) entfällt der Knopf — und mit ihm das einzige
                        // Fokus-Signal, seit der Scrubber-Stil bewusst kein eigenes Chrome zeichnet.
                        // Der Balken selbst übernimmt es dann (F7); bei unbestimmten Streams bliebe der
                        // vorfokussierte Scrubber sonst dauerhaft ohne sichtbaren Fokus. R9-4: derselbe Ring wie am
                        // Knopf (N6), um die Spur herum statt in ihr (sie ist nur 8 hoch).
                        .overlay {
                            if !hasKnob {
                                Color.clear.iptvTvFocusRing(
                                    Capsule().inset(by: -TVFocusMetrics.borderWidth),
                                    isFocused: focusedElement == .scrubber, scheme: .dark
                                )
                            }
                        }
                        .frame(maxHeight: .infinity, alignment: .center)
                    if hasKnob {
                        scrubberKnob
                            .offset(x: proxy.size.width * fraction - metrics.knobDiameter / 2)
                    }
                }
            }
            .frame(height: Self.metrics.knobDiameter)
        }
        .buttonStyle(.iptvTvScrubberFocus)
        .focused($focusedElement, equals: .scrubber)
        .onMoveCommand(perform: onSeek)
        // Für VoiceOver ein Regler — Erhöhen/Verringern gehen denselben Weg wie
        // Links/Rechts (Stufen, Klemmung; zeitversetzt über die Sitzung). Gilt auch für Filme.
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onSeek(.right)
            case .decrement: onSeek(.left)
            @unknown default: break
            }
        }
        .accessibilityLabel(Text("Wiedergabefortschritt"))
        .accessibilityValue(Text(scrubberAccessibilityValue(time: time)))
        // B-582: Die feste Zehn-Sekunden-Zusage stimmt nicht mehr — zügiges Weiterspulen wächst
        // auf 30 und 60 Sekunden. B-891: zeitversetzt gilt dieselbe Bedienung.
        .accessibilityHint(Text("Links oder rechts spult, zügiges Weiterspulen vergrößert die Schritte, Auswahl schaltet Wiedergabe um"))
    }

    var scrubberKnob: some View {
        // Fokus explizit aus dem vorhandenen `@FocusState` durchgereicht statt aus der Umgebung
        // gelesen — der Zustand existiert hier ohnehin (`.focused($focusedElement, equals:
        // .scrubber)`) und ist damit eindeutig.
        ScrubberKnob(size: Self.metrics.knobDiameter, isFocused: focusedElement == .scrubber)
    }
}

// MARK: - Chips + Hint

private extension TVPlayerOverlay {
    /// Reihenfolge exakt wie im Handoff-Mock (Spec Zeile 43): Audio & Untertitel → Neu starten
    /// (VOD-only) → Info (nur mit Beschreibung) → Bildformat. Während die Controls sichtbar sind,
    /// navigiert Links/Rechts ausschließlich zwischen diesen Elementen.
    var chipsAndHintRow: some View {
        HStack(alignment: .center, spacing: Self.metrics.pillGap) {
            trackChip
            // B-891 PR 5: „Von vorn" bzw. „Zurück zu Live" am Platz von „Neu starten".
            if let archiveChip {
                archiveChipButton(archiveChip)
            } else if time != nil, !isLive {
                // Identische Bedingung wie der Scrubber (`if let time`
                // in `body`) — bei LiveTV ist ein Sprung an Position 0 unsinnig, der Chip entfällt
                // komplett (kein deaktivierter/toter Chip). `!isLive` hält das auch zeitversetzt
                // fest, wo Live seit B-891 eine Zeit trägt.
                restartChip
            }
            if showsInfoChip {
                infoChip
            }
            fitFillChip
            Spacer(minLength: Spacing.s24)
            hintText
        }
        // B-941: „Runter“ von der Spulleiste landete auf „Bildformat“ – die Spulleiste reicht über die ganze Breite, und tvOS
        // wählt ohne Vorgabe das Element unter ihrer Mitte. Beim Betreten der Reihe gilt „Wiedergabe“ (R9-Plan §7.5).
        .focusSection()
        .defaultFocus($focusedElement, .trackChip, priority: .userInitiated)
    }

    /// IMMER sichtbar (Live + VOD, Handoff-Vorgabe) — anders als „Neu starten"/„Info" ohne
    /// Kontext-/Zeit-Gating. Öffnet `TVPlayerTrackPanel` beim Aufrufer; garantiert damit seit
    /// Task 4 selbst mindestens ein fokussierbares Element im Live-Zustand (s. Typ-Doku,
    /// `liveFocusFallback` entfiel dadurch ersatzlos). Die Fernbedienung navigiert hier normal
    /// zwischen den Chips; Kanalwechsel ist in V1 nicht Teil des Players.
    var trackChip: some View {
        Button {
            panelReturnTarget = .trackChip
            onOpenTrackPanel()
        } label: {
            // B-669: umbenannt, weil das Panel seit der Tempo-Spalte mehr als Ton und Untertitel
            // trägt (Entscheid des Users, 2026-08-07). B-881 / DES-0015: „Wiedergabe" statt
            // „Einstellungen", damit der Begriff nicht mit den App-Einstellungen verwechselt wird.
            Text("Wiedergabe")
                .tvPlayerChip()
        }
        .buttonStyle(.iptvTvFocusCapsule)
        .opacity(isEnabled ? 1 : Self.disabledChipOpacity)
        .focused($focusedElement, equals: .trackChip)
        .accessibilityLabel(Text("Wiedergabe-Einstellungen"))
        // B-669: Bei Live gibt es die Tempo-Spalte gar nicht — `TVPlayerPanels`
        // reicht dort kein `onSelectRate` durch. Ein Hinweis, der sie trotzdem ankündigt, schickte
        // Vorlese-Nutzer auf die Suche nach einer Auswahl, die es nicht gibt.
        .accessibilityHint(Text(isLive ? "Öffnet Tonspur und Untertitel" : "Öffnet Tonspur, Untertitel und Tempo"))
    }

    /// NUR bei VOD/Serie (s. Gating in `chipsAndHintRow`).
    var restartChip: some View {
        Button(action: onRestart) {
            Text("Neu starten")
                .tvPlayerChip()
        }
        .buttonStyle(.iptvTvFocusCapsule)
        .opacity(isEnabled ? 1 : Self.disabledChipOpacity)
        .focused($focusedElement, equals: .restartChip)
        .accessibilityLabel(Text("Neu starten"))
        .accessibilityHint(Text("Springt an den Anfang der Wiedergabe zurück"))
    }

    /// NUR sichtbar, wenn der Aufrufer es erlaubt (`showsInfoChip`; s. Gating in
    /// `chipsAndHintRow`) — öffnet `TVPlayerInfoPanel` beim Aufrufer.
    var infoChip: some View {
        Button {
            panelReturnTarget = .infoChip
            onOpenInfoPanel()
        } label: {
            Text("Info")
                .tvPlayerChip()
        }
        .buttonStyle(.iptvTvFocusCapsule)
        .opacity(isEnabled ? 1 : Self.disabledChipOpacity)
        .focused($focusedElement, equals: .infoChip)
        .accessibilityLabel(Text("Info"))
        .accessibilityHint(Text("Zeigt Titel, Kategorie und Beschreibung"))
    }

    var fitFillChip: some View {
        Button(action: onToggleFitFill) {
            Label(fitFillLabel, systemImage: "arrow.up.left.and.arrow.down.right")
                .tvPlayerChip()
        }
        .buttonStyle(.iptvTvFocusCapsule)
        .opacity(isEnabled ? 1 : Self.disabledChipOpacity)
        .focused($focusedElement, equals: .fitFillChip)
        .accessibilityLabel(Text(fitFillAccessibilityLabel))
        .accessibilityHint(Text("Wechselt zwischen Einpassen und Füllen"))
    }

    var fitFillLabel: LocalizedStringKey {
        videoGravity == .fill ? "Einpassen" : "Füllen"
    }

    var fitFillAccessibilityLabel: LocalizedStringKey {
        videoGravity == .fill ? "Bildformat, Einpassen" : "Bildformat, Füllen"
    }

    /// B-891 PR 5: „Von vorn" (Angebot) bzw. „Zurück zu Live" (zeitversetzt) — Optik wie „Neu starten".
    func archiveChipButton(_ chip: ArchiveChip) -> some View {
        let isReturn = chip == .returnToLive
        return Button(action: (isReturn ? onReturnToLive : onStartFromBeginning) ?? {}) {
            Text(isReturn ? "Zurück zu Live" : "Von vorn")
                .tvPlayerChip()
        }
        .buttonStyle(.iptvTvFocusCapsule)
        .opacity(isEnabled ? 1 : Self.disabledChipOpacity)
        .focused($focusedElement, equals: .archiveChip)
        .accessibilityLabel(Text(isReturn ? "Zurück zu Live" : "Von vorn"))
        .accessibilityHint(Text(isReturn ? "Wechselt zurück zur Live-Übertragung" : "Spielt die laufende Sendung ab ihrem Anfang"))
    }

    var hintText: some View {
        Text(hintLabel)
            .font(TextRole.meta.font)
            .foregroundStyle(PlayerChromePalette.textSecondary)
            .lineLimit(1)
    }

    var hintLabel: LocalizedStringKey {
        // B-891: Zeitversetzt spult Links/Rechts wie beim Film und zappt nicht (F4).
        if isTimeShifted {
            "Wischen: Spulen · Klick: Pause · Zurück: Beenden"
        } else if canZap {
            "Links/Rechts: Sender wechseln · Klick: Bedienung · Zurück: Beenden"
        } else if isLive {
            "Klick: Pause · Zurück: Beenden"
        } else {
            "Wischen: Spulen · Klick: Pause · Zurück: Beenden"
        }
    }
}

private extension View {
    /// Chrome der Chips (R9-4): Chip-Maße 56 / 24 / 16 aus `PlayerChromeMetrics`, Schrift „Meta“ halbfett, Text primär, Glas.
    /// Der Fokus bleibt `iptvTvFocusCapsule` am Knopf (unverändert).
    func tvPlayerChip() -> some View {
        let metrics = TVPlayerOverlay.metrics
        return font(TextRole.meta.font.weight(.semibold))
            .foregroundStyle(PlayerChromePalette.textPrimary)
            .padding(.horizontal, metrics.pillHorizontalPadding)
            .frame(minHeight: metrics.pillHeight)
            .iptvGlass(.clear, in: .capsule)
    }
}

/// Knopf der Player-Zeitleiste — trägt seit B-575 (Gerätetest 2026-07-26) das Fokus-Signal allein.
///
/// Vorher lag ein Umriss um die GESAMTE Leiste (sie ist über die volle Breite ein einziger Button),
/// was einen weißen Rahmen quer über den Bildschirm zog. Produktentscheid des Users: „Fokus nur auf
/// der Scrubber-Pille". **R9-4 (N6, Nutzerentscheid):** Das Zeichen ist der Fokusring der Leinwand-Sprache (Amber mit
/// weißer Haarlinie, `iptvTvFocusRing`) **um** den Knopf — kein Schein, keine Vergrößerung. Die Layout-Größe ist fest
/// `size`; der Ring liegt als Überlagerung außerhalb und ändert sie nicht (sonst spränge der Punkt beim Fokuswechsel,
/// B-575).
private struct ScrubberKnob: View {
    let size: CGFloat
    let isFocused: Bool

    var body: some View {
        Circle()
            .fill(PlayerChromePalette.glyph)
            .frame(width: size, height: size)
            .iptvTvFocusRing(
                Circle().inset(by: -TVFocusMetrics.borderWidth), isFocused: isFocused, scheme: .dark
            )
    }
}
#endif
