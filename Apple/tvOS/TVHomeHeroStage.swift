import SwiftUI
import SwiftData
import IPTVModels
import IPTVDesignSystem
import IPTVSync

/// tvOS-Hero-Bühne (B-533 ①, B-898 R4): ersetzt `HeroBannerView` NUR auf tvOS innerhalb der
/// bestehenden `HomeHeroSlideshow` (Auto-Advance ~7 s, Fokus-Pause, Reduce-Motion-Hardcut bleiben
/// dort unverändert — nur das gerenderte Banner je Slide wechselt). iOS/iPadOS haben den
/// Ein-Button-Hero (`HeroBannerView`).
///
/// **B-898 R4 (Plan Fassung 2): Die Bühne ist bildschirmfüllend, der Text steht im Auslauf.** Das
/// Bild (oder im Modus „Plakat“ die weiche Fassung des Plakats) läuft vollflächig, oben liegt der
/// Kopfschatten, unten der Auslauf in den Boden. Links unten im Auslauf stehen Überzeile, Titel,
/// Meta, Beschreibung und die **Knopfreihe „Abspielen“ und „Details“** — die Apple TV behält die
/// Knöpfe (Nutzerentscheid 2026-11-22), anders als iPhone und iPad. Alle Maße kommen aus
/// `TVHomeStageMetrics`; die Ansicht rechnet nicht selbst. Haarlinie und Beschriftung unter dem
/// Bild entfallen.
///
/// **Fokus:** Genau wie zuvor — `entryGuide` (Eintrittsbrücke aus der Tab-Leiste), `defaultFocus`
/// auf „Abspielen“, nie `.disabled`, Fortschritts-Lookup und Start-Wahl-Dialog. Neu ist das
/// Randblättern: Links auf „Abspielen“ blättert zur vorigen, Rechts auf „Details“ zur nächsten Folie;
/// der Fokus bleibt auf dem Knopf.
///
/// Reine Anzeige + ein lokaler Fortschritts-Lookup (B-472/B-481-Performance-Grenze bleibt
/// gewahrt: KEIN Poster-/Join-Read hier — nur der bereits vorhandene, gecachte
/// `WatchProgressRepository`-Read fürs CTA-Label/den Start-Wahl-Dialog).
struct TVHomeHeroStage: View {
    let slide: HomeContent.HeroSlide
    /// Maße der Bühne (Höhe, Textblock, Auslauf, Plakat) — eine Rechnung für Zeichnen und Vorwärmen.
    let metrics: TVHomeStageMetrics
    /// Fortsetzen/Abspielen: die Start-Wahl (B-510-Mechanik) ist beim Aufruf bereits aufgelöst —
    /// der Aufrufer (`HomeScreen+TVLayout.swift`) muss nur noch die Wiedergabe starten.
    let onPlay: (PlaybackResumePolicy) -> Void
    let onDetails: () -> Void
    /// Platz dieser Folie in der Slideshow (für die VoiceOver-Ansage „Titel n von m“).
    let slideIndex: Int
    let slideCount: Int
    /// Blättert zur vorigen/nächsten Folie (Randblättern und VoiceOver-Verstellaktion). Der Aufrufer
    /// springt über den Mechanismus der Slideshow; die Standzeit beginnt dabei von vorn.
    let onPage: (HeroPageNavigation.Direction) -> Void
    /// B-889-Rückfall: Gilt eine Bildadresse als endgültig unerreichbar, rückt das nächste Bild der
    /// Kette (Szenenbild → Plakat) nach. Default: nichts ist tot.
    var isImageUnavailable: (String) -> Bool = { _ in false }
    /// Meldet einen endgültigen Ladefehler des Bühnenbildes (Adresse, Art).
    var onImageUnavailable: ((String, PosterFailureKind) -> Void)?

    // Nicht `private` (SE-0169, B-577): Die Bildebene und der Textblock wohnen in
    // `TVHomeHeroStage+Header.swift` (Datei-Längen-Gate) und brauchen dasselbe Farbschema. Mit
    // `private` griffe dort stattdessen SwiftUIs gleichnamiger `colorScheme`-Modifier.
    @Environment(\.colorScheme) var pageScheme
    /// Kinobühne: Die Bühne zeichnet in beiden Modi dunkel; nur ihr Fuß läuft in den Boden der Seite.
    var colorScheme: ColorScheme { HomeStageMetrics.stageScheme }
    @Environment(\.colorSchemeContrast) var contrast
    @Environment(\.modelContext) private var modelContext
    @State private var resumeSnapshot: WatchProgressSnapshot?
    @State private var isShowingStartChoice = false
    /// B-533-1-Fix: wird erst nach dem ersten Fortschrittsabruf zur
    /// AKTUELLEN `slide.id` `true`. Der Play-CTA bleibt dabei IMMER fokussierbar/tappbar — anders
    /// als der Runde-1-Fix (der den CTA per `.disabled(!hasResolvedProgress)` deaktivierte) gated
    /// dieses Flag nur noch, OB `handlePlayTap()` den bereits aufgelösten `resumeSnapshot` direkt
    /// verwenden darf (Fast-Path) oder den Fortschritt beim Tap selbst nachladen muss (Slow-Path,
    /// s. `handlePlayTap`-Doku). Auf tvOS sind deaktivierte Buttons vom Fokus ausgeschlossen — ein
    /// `.disabled` während dieses Lookup-Fensters ließ den initialen Fokus beim ersten
    /// Erscheinen/Slide-Wechsel fälschlich auf „Details" statt auf dem primären CTA landen.
    @State private var hasResolvedProgress = false
    /// B-533-1-Fix: Live-Marker des aktuell sichtbaren Slides — von
    /// `loadProgress()` gesetzt, BEVOR irgendein `await` läuft. `@State` liest/schreibt über eine
    /// von der View-Identität (nicht der Struct-Kopie) gehaltene Box, bleibt also auch für einen
    /// bereits „veralteten" `self` innerhalb eines laufenden Tap-Lookups (`handlePlayTap`) LIVE
    /// lesbar. Damit erkennt ein Tap-Lookup zuverlässig, ob die Slideshow währenddessen
    /// (Auto-Advance/manueller Sprung) bereits auf einen anderen Slide weitergezogen ist, und
    /// verwirft seine Entscheidung in dem Fall, statt sie auf den inzwischen falschen Slide
    /// anzuwenden.
    @State private var currentSlideID: String?
    /// Das Szenenbild, das gerade wirklich zu sehen ist (B-998); `TVHomeHeroStage+Header` liest und setzt es.
    @State var shownScene: ShownScene?
    /// B-533-1-Fix: Re-Entrancy-Guard für den Slow-Path in `handlePlayTap()`
    /// — verhindert, dass ein zweiter Tap während eines bereits laufenden Tap-Zeit-Lookups einen
    /// zweiten Dialog oder einen zweiten Wiedergabestart auslöst.
    @State private var isResolvingTapDecision = false
    @FocusState private var focusedAction: FocusTarget?

    /// `.entryGuide` ist nur die Eintrittsbrücke (siehe `entryGuide`) und bleibt nie länger als einen
    /// Fokusschritt gesetzt; `.details` hat bewusst keinen Eintrag (der Knopf wird nicht per
    /// `FocusState` gesteuert).
    private enum FocusTarget: Hashable { case play, entryGuide }
    /// Fokus liegt irgendwo in der Bühne — gleiches Signal wie in `HomeHeroSlideshow` (B-839).
    @FocusedValue(\.heroContainsFocus) private var heroContainsFocus

    var body: some View {
        // Die Höhe kommt aus `metrics` und hängt nie am Slide-Inhalt: Die Bühne wechselt alle paar
        // Sekunden das Bild; hinge die Höhe am Inhalt, verschöbe sich beim Wechsel alles darunter —
        // und eine gerade fokussierte Rail-Karte spränge der Nutzerin unter dem Finger weg.
        // Bild und Auslauf sind eine Ebene für sich; Text und Knöpfe liegen darüber und bleiben bei
        // jedem Folienwechsel dieselben Ansichten (kein `if` um den Bühneninhalt, PR #600).
        backdropLayer
            .frame(height: metrics.stageHeight)
            .overlay(alignment: .bottomLeading) { textColumn.environment(\.colorScheme, colorScheme) }
            .overlay(alignment: .bottom) {
                entryGuide.padding(.bottom, metrics.entryGuideBottomInset)
            }
            .frame(height: metrics.stageHeight, alignment: .top)
            .clipped()
            // Der Übergang der dunklen Bühne in den Seitenboden liegt UNTER der Bühne, im Abstand zur ersten Reihe: Die
            // Bühne füllt den Bildschirm, ein Übergang darin stünde als heller Streifen am unteren Rand.
            .overlay(alignment: .bottom) {
                StagePageTransition(height: metrics.grid.stageToFirstSection, stage: colorScheme, page: pageScheme)
            }
            .task(id: slide.id) {
                await loadProgress()
            }
            // B-862: `.userInitiated` — ohne Priorität (`.automatic`) greift der Standardfokus nur, wenn
            // das System selbst ein Ziel sucht; beim Eintritt per Fernbedienung (Runter aus der Tab-Leiste,
            // Hoch aus den Reihen) entschied die Geometrie, und „Details" lag dem Tab näher.
            .defaultFocus($focusedAction, .play, priority: .userInitiated)
            // Die Brücke leitet ihren Fokus sofort an „Abspielen" weiter; sie wird nie sichtbar markiert.
            .onChange(of: focusedAction) { _, newValue in
                if newValue == .entryGuide { focusedAction = .play }
            }
            // B-533-1-Fix: reicht „Dialog offen" an `HomeHeroSlideshow` hoch —
            // siehe `HeroInteractionPausedKey`-Doku (`HomeHeroSlideshow.swift`). Ohne dies rotiert die
            // Slideshow nach ihrem Timer weiter, verwirft dabei diesen Dialog (`.task(id: slide.id)`
            // oben startet `loadProgress()` neu, das setzt `isShowingStartChoice = false`) und die
            // Nutzerin verliert ihre Fortsetzen/Neu-starten-Wahl.
            .preference(key: HeroInteractionPausedKey.self, value: isShowingStartChoice)
    }

    /// **Eintrittsbrücke aus der Tab-Leiste** (B-862, Muster `tvHeroReturnGuide` aus B-800). Springt der
    /// Fokus aus der tvOS-Tab-Leiste nach unten, läuft das als UIKit-Fokus-Update in den
    /// SwiftUI-Baum; `defaultFocus` wird dabei nicht befragt, die Geometrie wählte „Details". Die
    /// Brücke ist ein 2 pt hoher, unsichtbarer Fokusanker **direkt über der Knopfreihe**
    /// (`TVHomeStageMetrics.entryGuideBottomInset`): das geometrisch nächste Ziel von der Tab-Leiste
    /// aus. Bekommt sie den Fokus, reicht `onChange` ihn sofort an „Abspielen" weiter, ohne dass je ein
    /// sichtbarer Knopf markiert wird (kein Aufblitzen auf „Details").
    /// Fokussierbar nur, solange der Fokus AUSSERHALB der Bühne liegt (oder gerade auf ihr selbst) —
    /// so erreicht Hoch von „Abspielen" weiter die Tab-Leiste und der Weg nach unten bleibt frei.
    /// Kein `if` um den Bühneninhalt (PR #600): nur `focusable` wechselt.
    private var entryGuide: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: TVHomeStageMetrics.entryGuideHeight)
            .contentShape(Rectangle())
            .focusable(heroContainsFocus != true || focusedAction == .entryGuide)
            .focusEffectDisabled()
            .focused($focusedAction, equals: .entryGuide)
            .accessibilityHidden(true)
    }

    // MARK: - Textblock und Knopfreihe (links unten im Auslauf)

    /// Textblock und Knopfreihe: linke Kante auf der Randlinie, Breite sechs Hilfsspalten, Unterkante
    /// im Fußabstand über dem Bühnenfuß. Die Höhe der Zeilen ist fest (`TVHomeStageMetrics`), der
    /// Block wächst nie.
    private var textColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            stageHeader
            ctaRow
                .padding(.top, TVHomeStageMetrics.descriptionToButtons)
        }
        .frame(width: metrics.textBlockWidth, alignment: .leading)
        .environment(\.textOnImage, drawsSceneImage)
        .padding(.leading, metrics.contentLeading)
        .padding(.bottom, metrics.bottomInset)
    }

    // MARK: - CTA-Reihe (kompakt, KEINE Full-Width-Buttons)

    var ctaRow: some View {
        HStack(spacing: metrics.grid.buttonGap) {
            Button(action: handlePlayTap) {
                Label(playLabel, systemImage: "play.fill")
            }
            // Die Fläche zeigt, dass der Fortschritt noch nicht aufgelöst ist; der Knopf bleibt dabei
            // fokussier- und tappbar (siehe unten). Gedimmt werden nur Füllung und Beschriftung — der
            // Fokusring bleibt voll sichtbar.
            .buttonStyle(.leinwandPrimary(controls: .tv, dimsFill: !hasResolvedProgress))
            .focused($focusedAction, equals: .play)
            // Randblättern: Links auf dem ersten Knopf blättert zur vorigen Folie. Links hat dort
            // keinen Fokusnachbarn, es geht also nichts verloren.
            .onMoveCommand { direction in
                if direction == .left { onPage(.previous) }
            }
            // B-533-1-Fix: KEIN `.disabled` mehr — auf tvOS sind deaktivierte
            // Buttons vom Fokus ausgeschlossen, ein Lookup-Gate hier hätte den initialen Fokus beim
            // ersten Erscheinen/Slide-Wechsel auf „Details" statt den primären CTA gelenkt. Die
            // Fortsetzen-vs-Abspielen-Entscheidung fällt stattdessen sicher beim Tap
            // (`handlePlayTap`), egal ob der Fortschritts-Lookup schon zurück ist oder nicht.
            .accessibilityLabel(playAccessibilityLabel)
            .accessibilityHint(hasResolvedProgress ? Text("Startet die Wiedergabe") : Text("Wiedergabe wird vorbereitet"))

            Button(action: onDetails) {
                Label("Details", systemImage: "info.circle")
            }
            .buttonStyle(.leinwandSecondary(controls: .tv))
            // Rechts auf dem letzten Knopf blättert zur nächsten Folie (Apples TV-App).
            .onMoveCommand { direction in
                if direction == .right { onPage(.next) }
            }
            .accessibilityLabel(Text("Details, \(String(stageTitle))"))
            .accessibilityHint(Text("Öffnet Details"))
        }
        .playbackStartConfirmation(
            isPresented: $isShowingStartChoice,
            onContinue: { onPlay(.automatic) },
            onRestart: { onPlay(.fromStart) }
        )
    }

    private var requiresStartChoice: Bool {
        PlaybackStartDecision.requiresChoice(for: resumeSnapshot)
    }

    private var playLabel: LocalizedStringKey {
        requiresStartChoice ? "Fortsetzen" : "Abspielen"
    }

    private var playAccessibilityLabel: Text {
        requiresStartChoice
            ? Text("Fortsetzen, \(String(stageTitle))")
            : Text("Abspielen, \(String(stageTitle))")
    }

    /// B-533-1-Fix: fällt die Fokusauflösung/ein Tap in das Lookup-Fenster
    /// (`hasResolvedProgress == false`), entscheidet dieser Slow-Path — statt den CTA vorher zu
    /// deaktivieren (Runde-1-Ansatz, brach auf tvOS die Fokussierbarkeit). Re-Entrancy-Guard
    /// (`isResolvingTapDecision`) verhindert einen doppelten Dialog/Doppelstart bei einem zweiten
    /// Tap, während der erste Lookup noch läuft. Nach dem `await` verwirft `currentSlideID` (Live-
    /// Marker, s. Property-Doku) eine inzwischen veraltete Entscheidung, falls die Slideshow
    /// währenddessen (Auto-Advance/manueller Sprung) bereits weitergezogen ist — dieselbe Race, die
    /// schon für den synchronen Fall geschlossen ist, bleibt damit auch für den Tap-Zeit-
    /// Lookup geschlossen: nie stummes „Abspielen" trotz vorhandenem Fortschritt.
    private func handlePlayTap() {
        // Serien-Folien (B-979 PR 3): Welche Folge gespielt wird, steht erst nach der Auflösung fest — die Startseite löst auf,
        // hält dabei die Rotation und fragt bei einem offenen Fortschritt selbst („Fortsetzen“/„Neu beginnen“).
        if slide.content.isSeries {
            onPlay(.automatic)
            return
        }
        guard !isResolvingTapDecision else { return }
        if hasResolvedProgress {
            applyPlayDecision(resumeSnapshot)
            return
        }
        isResolvingTapDecision = true
        let tappedSlide = slide
        Task {
            defer { isResolvingTapDecision = false }
            let snapshot = await fetchProgressSnapshot(for: tappedSlide)
            guard tappedSlide.id == currentSlideID else { return }
            applyPlayDecision(snapshot)
        }
    }

    /// Fortsetzen-vs-Direktstart-Entscheidung — gemeinsam vom Fast-Path (bereits aufgelöster
    /// `resumeSnapshot`) und dem Slow-Path (Tap-Zeit-Lookup) in `handlePlayTap()` genutzt, damit
    /// beide Pfade exakt dieselbe Regel (`PlaybackStartDecision.requiresChoice`) anwenden.
    private func applyPlayDecision(_ snapshot: WatchProgressSnapshot?) {
        if PlaybackStartDecision.requiresChoice(for: snapshot) {
            isShowingStartChoice = true
        } else {
            onPlay(.automatic)
        }
    }

    /// Fortschritts-Lookup (Muster `MovieDetailScreen.loadProgress`/`presentEpisodeStart`): rein
    /// lokaler Cache-Read, kein Netz — läuft je Slide-Wechsel neu (`.task(id: slide.id)`), damit
    /// die Auto-Advance-Rotation der Slideshow nie das Label/den Dialog eines anderen Titels zeigt.
    /// `hasResolvedProgress` wird hier zuerst zurückgesetzt und erst gesetzt, nachdem der Read für
    /// den AKTUELLEN Slide zurück ist — der `Task.isCancelled`-Guard verhindert wie im
    /// Movie-Detail-Pfad, dass ein überholter Lookup vom vorigen Slide den Zustand des neuen
    /// überschreibt. `currentSlideID` wird VOR jedem `await` gesetzt (Live-Marker für
    /// `handlePlayTap`s Slow-Path, s. Property-Doku).
    private func loadProgress() async {
        currentSlideID = slide.id
        resumeSnapshot = nil
        isShowingStartChoice = false
        hasResolvedProgress = false
        let snapshot = await fetchProgressSnapshot(for: slide)
        guard !Task.isCancelled else { return }
        resumeSnapshot = snapshot
        hasResolvedProgress = true
    }

    /// Gemeinsamer `WatchProgressRepository`-Read (Muster unverändert, nur extrahiert): ohne
    /// auflösbare `sourceID` gibt es keinen Fortschritt — derselbe Fallback wie zuvor, jetzt aber
    /// für Hintergrund-Vorablauf (`loadProgress`) UND Tap-Zeit-Lookup (`handlePlayTap`) geteilt.
    private func fetchProgressSnapshot(for slide: HomeContent.HeroSlide) async -> WatchProgressSnapshot? {
        // Serien-Folien (B-979 PR 3): der Stand der Folge, die „Abspielen“ fortsetzen würde — nur lokal, nie mit Netz.
        if slide.content.isSeries {
            guard let sourceID = slide.content.sourceID else { return nil }
            return await StageSeriesPlayCoordinator.labelSnapshot(
                for: StageSeriesPlayCoordinator.Request(content: slide.content, sourceID: sourceID, source: nil),
                dependencies: .live(container: modelContext.container)
            )
        }
        guard let channel = slide.content.movieChannel, let sourceID = channel.sourceID else { return nil }
        let repository = WatchProgressRepository.make(modelContainer: modelContext.container)
        return try? await repository.progress(
            streamID: channel.streamID, sourceID: sourceID, kind: channel.kind
        )
    }
}
