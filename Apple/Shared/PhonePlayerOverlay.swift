#if os(iOS)
import IPTVDesignSystem
import IPTVPlayerSession
import IPTVEPG
import IPTVModels
import IPTVPlayback
import SwiftUI
import UIKit

/// 11a-Player-Overlay (iPhone/iPad, VLC-Pfad, B-533⑤ Task 1): flacher Scrim übers ganze Bild,
/// X + Format-Kreis oben, Center-Cluster ⏪10/Play-Pause/⏩10, unten Kategorie-Badge + Titel,
/// Amber-Scrubber, Monospace-Zeiten, Pill „Wiedergabe".
///
/// Reine Anzeige + Interaktions-Callbacks (Muster `TVPlayerOverlay`): Auto-Hide, `bump()`,
/// `PlaybackScrubState` und die ±10 s-Klemm-Logik bleiben Host-Zustand in `VLCPlayerControls`.
///
/// Solange ein Blatt offen ist (`isAnySheetOpen`: Spuren, Sender, Sendungs-Info), blendet dieser
/// Typ Pillen, obere Reihe, Center-Cluster und bei großer Schrift auch die kleine Transportzeile
/// aus und deaktiviert sie (B-1005). Badge/Titel/Fortschritt bleiben sichtbar, sofern Platz neben
/// dem 340-pt-Blatt ist (Trailing-Einzug um Blattbreite + Lücke), sind aber nicht bedienbar: der
/// Schließen-Catcher des offenen Blatts liegt darüber.
///
/// LiveTV (`isLive`, Task 3): Sender-Logo/-Name/EPG statt Badge/Titel, knopfloser Fortschritt mit
/// Sendungsbeginn/-ende, LIVE-Pille oben rechts. `zapController` wird nur gelesen.
struct PhonePlayerOverlay: View {
    let title: String
    /// `PlayerOverlayContext.categoryLabel` (Teilprojekt ④) — `nil` blendet NUR das Badge aus, der
    /// Titel bleibt immer sichtbar (Spec-Vorgabe, kein Platzhalter-Text).
    let categoryLabel: String?
    /// Blendet das Skip-Cluster aus (bestehende Live-Regel, unverändert gegenüber der alten
    /// `controlsRow`). Steuert seit Task 3 (11c) zusätzlich die LIVE-Pille (`topRow`) und den
    /// unteren Block (Sender-Info + EPG statt Badge/Scrubber, s. `bottomBlock`).
    let isLive: Bool
    /// `nil` bei LiveTV — blendet den gesamten Fortschrittsbereich aus (Muster `VLCPlayerControls`
    /// vor dieser Task).
    let time: PlaybackTime?
    let playbackState: PlaybackState
    let gravity: VideoGravity
    /// Spiegel von `VLCPlayerControls.isTrackSheetOpen` (Task 2) — steuert NUR die Anzeige hier
    /// (Pille aus, obere Reihe/Center-Cluster deaktiviert); der Sheet-Zustand selbst lebt weiterhin
    /// im Host, s. Kopfkommentar.
    let isTrackSheetOpen: Bool
    let isChannelListOpen: Bool
    /// B-890: das Sendungsblatt ist offen (dritter Blattzustand) — verhält sich wie die anderen.
    let isProgrammeInfoOpen: Bool
    /// B-890: öffnet das Sendungsblatt. Der Senderblock wird nur dann zum Knopf, wenn die laufende
    /// Sendung eine Beschreibung hat (`liveCanOpenProgrammeInfo`).
    let onOpenProgrammeInfo: (() -> Void)?
    /// B-533⑤ Task 3: Live-Zap-Controller (④, read-only) — Sender-Logo/-Name/EPG im Live-Zweig.
    /// `nil` ohne Live-Kontext oder auf dem AVKit-Pfad — blendet EPG/Fortschritt aus,
    /// Sender-Logo/-Name fallen auf `liveLogoURLFallback`/`title` zurück.
    let zapController: PlayerZapController?
    /// Direkter EPG-Pfad für Live-Starts außerhalb einer Sendergruppe. Damit erhalten auch
    /// Favoriten und Suchtreffer Senderinfo/Now-Next, ohne Zapping wieder einzuführen.
    let liveEPGStore: NowNextViewStore?
    /// EPG-Schlüssel des gerade spielenden Kanals. `nil` bedeutet: Sendername bleibt sichtbar,
    /// es gibt aber keine EPG-Zeile. Der Typ ist Absicht (B-707) — ein Schlüssel entsteht
    /// ausschliesslich über `LiveProgrammeLayout.channelLookup`, damit Schreib- und Leseweg
    /// nicht auseinanderlaufen können.
    let liveLookup: LiveProgrammeLayout.ChannelLookup?
    /// B-533⑤ Task 3: Logo-Fallback — `PlayerOverlayContext.posterURL` (`channel.logoURL`), greift
    /// vor dem ersten geladenen Zap-Fenster und ganz ohne Zap-Kontext.
    let liveLogoURLFallback: String?
    /// B-904: Logo-Schlüssel des Start-Items (`item.epgIconKey`), gepaart mit `liveLogoURLFallback` —
    /// greift nur ohne Zapp-Sender. **Ohne Vorgabe**, damit kein Aufrufer ihn still vergisst.
    let liveEPGIconFallback: EPGIconKey?
    /// B-668: kleines Plakat links neben Badge und Titel. **Nur Filme und Serien** — bei Live trägt
    /// dieselbe Quelle das Sender-Logo, das ein anderes Seitenverhältnis hat und im Live-Zweig
    /// ohnehin eigenständig erscheint (`liveLogoURLFallback`).
    let posterURL: String?

    let onDismiss: () -> Void
    let onTogglePlayback: () -> Void
    let onSkipBackward: () -> Void
    let onSkipForward: () -> Void
    let onGravityCycle: () -> Void

    /// Scrubber-Mechanik (`PlaybackScrubState`, `finishScrubbing`) bleibt Host-Zustand in
    /// `VLCPlayerControls` — hierher kommen nur Binding + Callbacks (SwiftUI-Parent/Child-
    /// Datenfluss), das Restyling passiert unten in `scrubberControl`.
    let scrubBinding: Binding<TimeInterval>
    /// VoiceOver-Slider. Der Finger läuft nicht hierüber: auf iOS 27 bricht die System-Geste
    /// ab, sobald die Sekundenuhr die Zeile neu zeichnet.
    let onScrubEditingChanged: (Bool) -> Void
    /// Finger auf der Spur, in Sekunden. Der Host startet die Geste an dieser Stelle, nicht
    /// an der zuletzt bekannten Abspielposition.
    let onScrubBeganAt: (TimeInterval) -> Void
    let onScrubMovedTo: (TimeInterval) -> Void
    let onScrubDragEnded: () -> Void

    /// Öffnet `PhonePlayerTrackSheet` (Task 2) — Host übernimmt `bump()` + `refreshTracks()`, s.
    /// `VLCPlayerControls.openTrackSheet()`. `nil` blendet die Einstellungen-Pille aus (Sample-
    /// Buffer ohne Spurwahl, WP 2.4).
    let onOpenTrackSheet: (() -> Void)?
    let onOpenChannelList: (() -> Void)?
    /// PiP-Knopf — nur wenn Host `allowsPiP && isPictureInPicturePossible` meldet (AVKit).
    /// VLC bleibt ohne Knopf (`false` / `nil`).
    var showsPiPButton: Bool = false
    var onStartPictureInPicture: (() -> Void)? = nil
    /// B-891 PR 4: „von vorn" (`PhonePlayerLiveOverlay.swift`). `nil` = Live ohne Angebot — das
    /// Overlay zeichnet dann exakt wie vorher. Die Aktionen gehen an die Sitzung, nie an die Engine.
    var archive: ArchiveControlsState?
    var onStartFromBeginning: (() -> Void)?
    var onReturnToLive: (() -> Void)?

    // R9-2: Die Schrift kommt aus `TextRole` (Rollen wachsen mit Dynamic Type); `@ScaledMetric`-Schriftgrößen entfallen.
    // Nicht-Schrift-Maße bleiben als benannte Ausnahme (Plakatbreite, Mindest-Titelbreite).
    /// B-901: Unterhalb dieser Titelbreite weicht die Pille „Wiedergabe" auf ihr Symbol aus.
    @ScaledMetric(relativeTo: .headline) var minimumTitleWidth: CGFloat = 80 // raster-ausnahme: Mindest-Titelbreite (B-901), wächst mit der Schrift
    /// B-668: Das Plakat skaliert mit dem Titel, damit die Zeile bei großen Schriften nicht kippt.
    @ScaledMetric(relativeTo: .headline) var posterWidth: CGFloat = 40 // raster-ausnahme: Plakatbreite (B-668), wächst mit der Schrift
    /// Gemessene Breite der Titelzeile — entscheidet, ob das Plakat überhaupt hineinpasst.
    @State var titleRowWidth: CGFloat = 0
    /// Gemessene Breite des ganzen Overlays — entscheidet, ob neben einem offenen Blatt noch Platz
    /// für den unteren Info-Block bleibt (B-890, Hochformat).
    @State private var overlayWidth: CGFloat = 0
    /// Gemessene Höhe des unteren Blocks und Einzüge des Vollbilds — der Verlauf der Abdunklung braucht die belegten
    /// Textbereiche (`PlayerChromePalette.Scrim`, Plan R9 F2).
    @State var bottomBlockHeight: CGFloat = 0
    @State private var scrimGeometry = ScrimGeometry()
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    /// R9-7: Marken der Folge für die Spulleiste (nur lesend, aus `PlayerScreen`).
    @Environment(\.playerSegmentMarks) private var segmentMarks
    /// B-891 (Nutzerentscheide): kompakte Höhe → Symbol-Pillen; Bedienungshilfe-Schrift → Play und
    /// ±10 in der Zeile über der Zeitleiste. Gelesen auch aus den Nachbardateien (SE-0169).
    @Environment(\.verticalSizeClass) var verticalSizeClass
    @Environment(\.dynamicTypeSize) var dynamicTypeSize

    /// Maße der Bedienung aus der gemessenen Breite (nie aus der Size Class): Rand 20 unter 520 pt, sonst 32.
    var chrome: PlayerChromeMetrics { PlayerChromeMetrics(windowWidth: overlayWidth) }
    /// Cluster sitzt „leicht über der Mitte" (Handoff `translate(-50%,-58%)`), damit unter dem Play-Knopf Luft zum
    /// unteren Info-Block bleibt. Benannte Ausnahme: optischer Versatz, kein Abstand.
    private static var centerClusterVerticalOffset: CGFloat { PlayerChromeMetrics.centerClusterVerticalOffset }
    /// Sender-Logofeld Rolle Kompakt (`LogoFieldMetrics`) nach der gemessenen Breite des Overlays
    /// (`overlayWidth`, R8a-1), Fortschritt 6 pt (Handoff #11c). Instanz-Eigenschaft, weil die
    /// Breite am Overlay hängt; NICHT `private` (SE-0169), gelesen aus `PhonePlayerLiveOverlay.swift`.
    var liveLogoSlot: ChannelLogoSlot {
        LogoFieldMetrics.slot(role: .compact, class: LogoFieldClass(windowWidth: overlayWidth))
    }
    // B-668 — Plakat: Breite wächst mit der Textgröße, gedeckelt gegen Verdrängung des Titels.
    // Nicht `private`: Die Titelzeile wohnt seit dem Längen-Gate in
    // `PhonePlayerOverlayTitleRow.swift` (SE-0169 gilt nur je Datei).
    // Ab dieser Zeilenbreite passt das Plakat: Im Querformat misst der Block mindestens 600 pt,
    // im Hochformat höchstens rund 390 pt. Der Wert trennt beide Lagen mit Abstand.
    static var posterMinimumRowWidth: CGFloat { PlayerChromeMetrics.posterMinimumRowWidth }
    static var posterMaxWidth: CGFloat { PlayerChromeMetrics.posterMaxWidth }
    static var posterAspect: CGFloat { PlayerChromeMetrics.posterAspect }
    static var posterTitleSpacing: CGFloat { Spacing.s12 }
    /// B-901: Obergrenze der Zeitangaben unter der Spulleiste. „9:59:59" und „−9:59:59" passen damit
    /// auch auf dem schmalsten iPhone (375 pt) nebeneinander; ungedeckelt brach die Restzeit langer Filme bei AX5
    /// um. VoiceOver liest die Zeit ohnehin am Regler. Die Zeit steht in Rolle „Klein“ mit Tabellenziffern.
    static var timeLabelMaxTypeSize: DynamicTypeSize { .accessibility3 }

    /// Das Track-Sheet dockt am selben Rand; während es offen ist, bleiben darunterliegende
    /// Bedienelemente inaktiv und der Info-Block rückt nach links.
    private var isAnySheetOpen: Bool {
        isTrackSheetOpen || isChannelListOpen || isProgrammeInfoOpen
    }

    /// Für die Bedienzeile bei großer Schrift (`PhonePlayerOverlay+CenterCluster.swift`) und die
    /// Pillenzeile (`PhonePlayerOverlayTitleRow.swift`).
    var isAnySheetOpenForTransport: Bool { isAnySheetOpen }

    /// B-890 / F4: Im iPhone-Hochformat (402 pt) ist für den eingerückten Info-Block neben dem 340-pt-Blatt kein Platz.
    /// Fehlt er, tritt der Block zurück, statt das Layout zu sprengen; das Blatt deckt ihn ohnehin ab. Die Regel rechnet
    /// mit demselben Rand wie die Bedienung (`PlayerChromeMetrics`, vorher feste 24 pt).
    private var infoBlockFitsBesideSheet: Bool { chrome.infoBlockFitsBesideSheet }

    private var hidesInfoBlockForSheet: Bool {
        isAnySheetOpen && !infoBlockFitsBesideSheet
    }

    /// Dieselbe Anordnung wie vor dem Duo-Umbau: oben Schließen, Play in der Mitte,
    /// Titel und Zeitleiste am unteren Rand. Rand aus der gemessenen Breite, kein fester Wert.
    var body: some View {
        ZStack {
            scrim

            topRow
                .opacity(isAnySheetOpen ? 0 : 1)
                .allowsHitTesting(!isAnySheetOpen)
                .disabled(isAnySheetOpen)
                .accessibilityHidden(isAnySheetOpen)
                .padding(.horizontal, chrome.margin)
                .padding(.top, chrome.verticalEdge)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                // Messnaht (nur Debug, B-1005): ob die Kopfzeile sichtbar ist (verborgen bei offenem Blatt).
                .designReportedText("player.topRow", isAnySheetOpen ? "verborgen" : "sichtbar")

            centerCluster
                .opacity(hidesCenterCluster ? 0 : 1)
                .allowsHitTesting(!hidesCenterCluster)
                .disabled(hidesCenterCluster)
                .accessibilityHidden(hidesCenterCluster)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                .offset(y: Self.centerClusterVerticalOffset)
                // Messnaht (nur Debug, B-1005): ob die mittige Steuerung sichtbar ist.
                .designReportedText("player.centerCluster", hidesCenterCluster ? "verborgen" : "sichtbar")

            bottomBlock
                .padding(.leading, chrome.margin)
                .padding(.trailing, chrome.infoBlockTrailingInset(isSheetOpen: isAnySheetOpen))
                .padding(.bottom, chrome.verticalEdge)
                // Auf der Randlinie: `.bottomLeading` statt der früheren Mitte (ein schmalerer Block stand sonst
                // eingerückt in der Bildmitte statt am Rand).
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                .opacity(hidesInfoBlockForSheet ? 0 : 1)
                .allowsHitTesting(!hidesInfoBlockForSheet)
                .accessibilityHidden(hidesInfoBlockForSheet)
                // Messnaht (nur Debug, Muster `designReportedText`): ob der untere Block neben dem Blatt steht.
                .designReportedText("player.infoBlock", hidesInfoBlockForSheet ? "verborgen" : "sichtbar")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { overlayWidth = $0 }
    }

    // MARK: - Abdunklung

    /// Statischer Verlauf über die ganze Fläche (N3): oben und unten kräftig, Mitte leicht, einmal je Bedienung, kein
    /// Weichzeichner. Die Innenkanten der belegten Textbereiche liegen fest auf der Textdeckung
    /// (`PlayerChromePalette.Scrim`, Plan R9 F2); belegt sind Kopfzeile und unterer Block samt Rand und Einzug.
    private var scrim: some View {
        let geometry = scrimGeometry
        let topBlock = geometry.topInset + chrome.verticalEdge + chrome.headerButtonDiameter + Spacing.s8
        let bottomBlock = geometry.bottomInset + chrome.verticalEdge + bottomBlockHeight + Spacing.s8
        return PlayerChromePalette.Scrim(
            height: geometry.height, topBlockHeight: topBlock, bottomBlockHeight: bottomBlockHeight > 0 ? bottomBlock : 0,
            increasedContrast: colorSchemeContrast == .increased
        ).gradient
            .ignoresSafeArea()
            .onGeometryChange(for: ScrimGeometry.self) { proxy in
                ScrimGeometry(
                    height: proxy.size.height, topInset: proxy.safeAreaInsets.top, bottomInset: proxy.safeAreaInsets.bottom
                )
            } action: { scrimGeometry = $0 }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Höhe der Vollbildfläche und Einzüge der sicheren Bereiche (nur für den Verlauf der Abdunklung).
private struct ScrimGeometry: Equatable {
    var height: CGFloat = 0
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = 0
}

// MARK: - Obere Reihe

private extension PhonePlayerOverlay {
    /// Kopfzeile: Schließen links; rechts Abzeichen (LIVE / „Zeitversetzt“), Bild-in-Bild, Bildformat. Runde
    /// Glasknöpfe 44, Abstand 12; je Gruppe ein gemeinsamer `GlassEffectContainer`.
    var topRow: some View {
        HStack(spacing: chrome.headerButtonGap) {
            GlassEffectContainer(spacing: chrome.headerButtonGap) {
                dismissButton
            }
            Spacer(minLength: chrome.headerButtonGap)
            // B-533⑤ Task 3 (11c): Abzeichen sitzt neben dem Format-Kreis, NUR bei Live.
            if isTimeShifted {
                timeShiftPill
            } else if isLive {
                livePill
            }
            GlassEffectContainer(spacing: chrome.headerButtonGap) {
                HStack(spacing: chrome.headerButtonGap) {
                    if showsPiPButton {
                        pipButton
                    }
                    VideoGravityButton(
                        gravity: gravity, diameter: chrome.headerButtonDiameter, action: onGravityCycle
                    )
                    .designMeasured("player.gravity")
                }
            }
        }
    }

    /// System-PiP (AVKit) — rechts neben Format, nur wenn System bereit.
    var pipButton: some View {
        Button {
            onStartPictureInPicture?()
        } label: {
            Image(systemName: "pip.enter")
                .font(PlayerGlyph.header)
                .dynamicTypeSize(PlayerGlyph.fixedTypeSize)
                .frame(width: chrome.headerButtonDiameter, height: chrome.headerButtonDiameter)
        }
        .buttonStyle(.iptvGlass)
        .foregroundStyle(PlayerChromePalette.glyph)
        .iptvGlassCircle(interactive: true)
        .accessibilityLabel(Text("Bild-in-Bild"))
    }

    /// Übernimmt die Rolle der bisherigen `PlayerTopBar` im VLC-Playing-Zustand (die dafür entfällt,
    /// s. `PlayerScreen.swift`) — derselbe Dismiss-Callback (`onDismiss`, durchgereicht über
    /// `PlayerPlaybackSurface`), kein neuer Schließen-Weg.
    var dismissButton: some View {
        Button(action: onDismiss) {
            Image(systemName: "xmark")
                .font(PlayerGlyph.header)
                .dynamicTypeSize(PlayerGlyph.fixedTypeSize)
                .frame(width: chrome.headerButtonDiameter, height: chrome.headerButtonDiameter)
        }
        .buttonStyle(.iptvGlass)
        .foregroundStyle(PlayerChromePalette.glyph)
        .iptvGlassCircle(interactive: true)
        .accessibilityLabel(Text("Schließen"))
        .designMeasured("player.close")
    }
}

/// Symbolschriften der Glasknöpfe: Steueranzeigen bleiben bei jeder Schriftgröße im Kreis (kein Lesetext), deshalb
/// ein fester Textstil mit gedeckelter Größe statt fester Punktzahl.
enum PlayerGlyph {
    static var header: Font { .system(.body, weight: .semibold) }
    static var secondary: Font { .system(.title2, weight: .medium) }
    static var primary: Font { .system(.largeTitle, weight: .semibold) }
    static var fixedTypeSize: DynamicTypeSize { .large }
}

// MARK: - Unterer Block (Badge/Titel/Pill/Scrubber/Zeiten)

private extension PhonePlayerOverlay {
    var bottomBlock: some View {
        bottomBlockContent
            // B-668: Die tatsächliche Breite entscheidet, ob das Plakat passt —
            // siehe `titlePoster`. Gemessen wird der Block selbst, nicht der Bildschirm: Bei
            // offenem Track-Blatt rückt er ein und hat real weniger Platz.
            .onGeometryChange(for: CGSize.self) { $0.size } action: {
                titleRowWidth = $0.width
                bottomBlockHeight = $0.height
            }
            // B-907: Der Überspringen-Knopf sitzt über diesem Block, auch wenn er bei großer Schrift wächst.
            .reportsPlayerBottomCluster()
            .designMeasured("player.bottom")
    }

    private var bottomBlockContent: some View {
        VStack(alignment: .leading, spacing: Spacing.s12) {
            if isLive {
                // B-879: Im Hochformat passten Senderinfo und beide Pillen nicht in eine Zeile —
                // die Pillen schrumpften auf „S…"/„E…". Passt die Zeile nicht mit voller Senderinfo
                // und ungekürzten Pillen, rücken die Pillen in eine eigene Zeile darunter. Filme und
                // Serien behalten die bisherige Zeile (dort passte sie, Audit-Aufnahme 015).
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .bottom, spacing: Spacing.s12) {
                        liveSenderInfo.fixedSize(horizontal: true, vertical: false)
                        Spacer(minLength: Spacing.s12)
                        pillRow
                    }
                    .designMeasured("player.liveStage.zeile")
                    // B-891 (Nutzerentscheid): Bei kompakter Höhe (iPhone quer) nur Symbole, damit
                    // alles in einer Zeile bleibt und die Mitte frei. Nur mit „Von vorn" — ohne die
                    // dritte Pille entsteht diese Enge nicht, dort bleibt alles wie bisher.
                    if usesSymbolPills {
                        HStack(alignment: .bottom, spacing: Spacing.s12) {
                            liveSenderInfo.fixedSize(horizontal: true, vertical: false)
                            Spacer(minLength: Spacing.s12)
                            pillRow(axis: .horizontal, iconOnly: true)
                        }
                        .designMeasured("player.liveStage.zeileSymbole")
                        // B-940 (Nutzerentscheid 2026-12-05): Passt die Senderzeile ungekürzt nicht neben die Symbole,
                        // wird sie mit „…“ gekürzt — quer bleibt alles in einer Zeile (B-891), auch bei
                        // Bedienungshilfe-Schrift; sonst wuchs der Block mit gestapelten Pillen über „Schließen“.
                        HStack(alignment: .bottom, spacing: Spacing.s12) {
                            truncatableSenderInfo
                            pillRow(axis: .horizontal, iconOnly: true)
                        }
                        .designMeasured("player.liveStage.zeileSymboleGekuerzt")
                    }
                    VStack(alignment: .leading, spacing: Spacing.s12) {
                        truncatableSenderInfo
                        pillRow
                    }
                    .designMeasured("player.liveStage.pillenDarunter")
                    // B-891: Mit „Von vorn" passt die Reihe auf kleinen iPhones im Hochformat nicht
                    // mehr — dann steht diese Pille allein darüber. Ohne sie gleicht die Stufe der vorigen.
                    VStack(alignment: .leading, spacing: Spacing.s12) {
                        truncatableSenderInfo
                        archivePill(iconOnly: false)
                        pillRow(axis: .horizontal, includesArchive: false)
                    }
                    .designMeasured("player.liveStage.archivAllein")
                    // Große Bedienungshilfen-Schrift: Nebeneinander passen die Pillen nicht
                    // mehr — dann untereinander, jede in voller Breite ihres Texts (sofern das in die Breite passt).
                    VStack(alignment: .leading, spacing: Spacing.s12) {
                        truncatableSenderInfo
                        pillRow(axis: .vertical)
                    }
                    .designMeasured("player.liveStage.pillenSenkrecht")
                    // B-940 (Nutzerentscheid 2026-12-05): Passen die Pillen auch untereinander mit Text nicht in die
                    // Breite (AX5, 375/393 pt), stehen sie als Symbole unter der Senderzeile — Muster B-901; der Name
                    // bleibt VoiceOver-Label und Großanzeige.
                    VStack(alignment: .leading, spacing: Spacing.s12) {
                        truncatableSenderInfo
                        pillRow(axis: .horizontal, iconOnly: true)
                    }
                    .designMeasured("player.liveStage.symboleDarunter")
                }
            } else {
                // B-901: Titel und Pille teilen sich die Zeile (`PhonePlayerOverlayTitleRow.swift`).
                vodTitleRow
            }
            // B-891 (Nutzerentscheid): Bei Bedienungshilfe-Schrift sitzen Play und ±10 klein über
            // der Zeitleiste statt in der Bildmitte (`PhonePlayerOverlay+CenterCluster.swift`).
            // B-1005: Bei offenem Blatt tritt auch die kleine Transportzeile zurück (Muster `pillRow`).
            if usesInlineTransport && !isAnySheetOpen {
                inlineTransportRow
            }
            // B-891: Zeitversetzt trägt der vorhandene Scrubber die Sendungszeit (`time`).
            if isLive && !isTimeShifted {
                liveProgressSection
            } else {
                progressSection
            }
        }
    }

    @ViewBuilder
    var progressSection: some View {
        if let time {
            if let duration = time.duration {
                VStack(alignment: .leading, spacing: Spacing.s8) {
                    scrubberControl(duration: duration)
                        .designMeasured("player.scrubber")
                    timeRow(position: scrubBinding.wrappedValue, duration: duration)
                }
            } else {
                // Seltener Randfall (Dauer noch unbekannt, z. B. kurz nach Start): nur Position,
                // kein Scrubber — identisch zum bisherigen `scrubberRow`-Fallback.
                Text(PlaybackTime.formatted(time.position))
                    .font(TextRole.small.font.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(PlayerChromePalette.textPrimary)
                    .dynamicTypeSize(...Self.timeLabelMaxTypeSize)
            }
        }
    }

    /// Zeiten in Rolle „Klein“, Tabellenziffern statt Festbreitenschrift; Position primär, Restzeit sekundär — beide
    /// ohne Deckkraft (Text über Video nur in den zwei Rollen).
    func timeRow(position: TimeInterval, duration: TimeInterval) -> some View {
        HStack {
            Text(PlaybackTime.formatted(position))
                .font(TextRole.small.font.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(PlayerChromePalette.textPrimary)
                .designMeasured("player.time.position")
            Spacer()
            Text("−\(String(PlaybackTime.formatted(max(duration - position, 0))))")
                .font(TextRole.small.font.weight(.regular))
                .monospacedDigit()
                .foregroundStyle(PlayerChromePalette.textSecondary)
                .designMeasured("player.time.rest")
        }
        .lineLimit(1)
        .dynamicTypeSize(...Self.timeLabelMaxTypeSize)
        // Redundant zum Scrubber-Wert, den VoiceOver bereits ansagt (Muster `VLCPlayerControls`
        // vor dieser Task / `TVPlayerOverlay.timeRow`).
        .accessibilityHidden(true)
    }
}

// MARK: - Scrubber

private extension PhonePlayerOverlay {
    /// Spur und Knopf sind dekorativ. Der Finger liegt auf `ScrubberTouchPad`: eine
    /// UIKit-Geste, die das Neuzeichnen der Sekundenuhr überlebt. Der fast unsichtbare
    /// `Slider` bleibt nur für VoiceOver und nimmt keine Berührung an — seine Drag-Erkennung
    /// bricht auf iOS 27 ab, sobald die Zeile neu zeichnet, und eine zweite SwiftUI-Geste
    /// hat das Loslassen dann vorzeitig als Sprung gewertet.
    func scrubberControl(duration: TimeInterval) -> some View {
        // R9-7: Marken nur bei bekannter Dauer und nie bei Live (damit auch nie zeitversetzt).
        let marks = PlayerSegmentMarksRule.spans(segmentMarks, isLive: isLive, duration: duration)
        return ZStack {
            GeometryReader { proxy in
                let fraction = fraction(position: scrubBinding.wrappedValue, duration: duration)
                ZStack(alignment: .leading) {
                    // Spur 4, flaches Amber, kein Verlauf (`PlayerProgressBar`); Knopf 16, weiß.
                    PlayerProgressBar(progress: Double(fraction), height: chrome.trackHeight, marks: marks, markMinWidth: chrome.segmentMarkMinWidth)
                    Circle()
                        .fill(PlayerChromePalette.glyph)
                        .frame(width: chrome.knobDiameter, height: chrome.knobDiameter)
                        .offset(x: proxy.size.width * fraction - chrome.knobDiameter / 2)
                }
                .frame(height: proxy.size.height)
            }
            .allowsHitTesting(false)

            Slider(value: scrubBinding, in: 0...duration, onEditingChanged: onScrubEditingChanged)
                .tint(.clear)
                .opacity(0.02)
                .allowsHitTesting(false)
                .accessibilityLabel(Text("Wiedergabefortschritt"))
                .optionalAccessibilityValue(archiveScrubberValue(position: scrubBinding.wrappedValue, duration: duration))

            ScrubberTouchPad(
                duration: duration,
                onBegan: onScrubBeganAt,
                onMoved: onScrubMovedTo,
                onEnded: onScrubDragEnded
            )
            .accessibilityHidden(true)
        }
        // Trefferhöhe 44 trotz 4-pt-Spur — die Fläche deckt die volle Zeilenhöhe ab.
        .frame(height: chrome.scrubberHitHeight)
        // Messnaht (nur Debug): welche Anteile die Spur zeichnet, als Teil der Messmarke. Gemeldete Texte (`designReportedText`)
        // kommen aus diesem Teilbaum nicht an (gemessen R9-7, wie in der Pillenzeile R9-2); Rahmenmarken schon. Ganz unter `#if DEBUG`.
        #if DEBUG
        .designMeasured("player.segmentMarks=\(PlayerSegmentMarksRule.report(marks))")
        #endif
    }

    func fraction(position: TimeInterval, duration: TimeInterval) -> CGFloat {
        guard duration > 0 else { return 0 }
        return CGFloat(min(max(position / duration, 0), 1))
    }
}

/// Finger auf der Zeitleiste. UIKit statt SwiftUI-`Slider`: die Spur sitzt in einer Ansicht,
/// die jede Sekunde neu zeichnet. Dabei bricht die SwiftUI-Drag-Geste ab und wertet das als
/// Loslassen — der Film springt an eine Zwischenstelle, der weitere Zug zählt nicht mehr.
/// Die UIKit-Geste bleibt an der Ansicht hängen und meldet das echte Loslassen.
private struct ScrubberTouchPad: UIViewRepresentable {
    let duration: TimeInterval
    let onBegan: (TimeInterval) -> Void
    let onMoved: (TimeInterval) -> Void
    let onEnded: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isAccessibilityElement = false
        let press = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handle(_:))
        )
        press.minimumPressDuration = 0
        press.allowableMovement = .greatestFiniteMagnitude
        view.addGestureRecognizer(press)
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        uiView.isUserInteractionEnabled = duration > 0
        context.coordinator.duration = duration
        context.coordinator.onBegan = onBegan
        context.coordinator.onMoved = onMoved
        context.coordinator.onEnded = onEnded
    }

    @MainActor
    final class Coordinator: NSObject {
        var duration: TimeInterval = 0
        var onBegan: (TimeInterval) -> Void = { _ in }
        var onMoved: (TimeInterval) -> Void = { _ in }
        var onEnded: () -> Void = {}

        @objc func handle(_ gesture: UILongPressGestureRecognizer) {
            guard let view = gesture.view, view.bounds.width > 0 else { return }
            let seconds = PlaybackScrubState.position(
                at: Double(gesture.location(in: view).x),
                width: Double(view.bounds.width),
                duration: duration
            )
            switch gesture.state {
            case .began:
                onBegan(seconds)
            case .changed:
                onMoved(seconds)
            case .ended, .cancelled:
                onMoved(seconds)
                onEnded()
            case .failed:
                onEnded()
            default:
                break
            }
        }
    }
}

#endif
