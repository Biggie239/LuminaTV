import SwiftUI
import IPTVModels
import IPTVDesignSystem

/// Hero-Slideshow des Start-Tabs (Start-Tab v2, B-427): rotiert automatisch (~7 s, Crossfade)
/// durch bis zu sechs Bühnen-Titel — Weiterschauen zuerst, danach Entdecken (Mischung baut
/// `HomeContent.heroSlides`). iOS: Punkte-Indikator, Tap springt und resettet den Timer.
/// tvOS: Auto-Advance pausiert, solange ein Hero-Button den Fokus hält — der Fokus darf dem
/// Nutzer nicht unter der Auswahl wegrotieren. Reduce Motion ersetzt den Crossfade durch einen
/// harten Wechsel. Feste Höhe + Clipping übernimmt der jeweilige Banner-Typ (`HeroBannerView` auf
/// iOS/iPadOS, seit B-533 ① `TVHomeHeroStage` auf tvOS — Teil der B-427-Reparatur).
///
/// `Banner` generisch (B-533 ①): tvOS ersetzt `HeroBannerView` durch `TVHomeHeroStage` INNERHALB
/// dieser Slideshow (Auto-Advance/Fokus-Pause/Reduce-Motion bleiben hier); iOS/iPadOS bindet
/// `Banner` implizit auf `HeroBannerView`.
/// `Slide` generisch (B-782 PR 2): Der Katalog-Kopf braucht dieselbe Rotation, Fokus-Pause und
/// dasselbe Reduce-Motion-Verhalten mit eigenem Slide-Typ; gelesen wird davon nur die `id`.
/// **Was der Inhalt einer Bühne über sie wissen darf** (B-800).
///
/// Ein eigener Typ statt dreier Closure-Parameter: Die Coverflow-Bühne braucht alle drei Angaben,
/// die Startseite nur die erste — und ein weiterer Bedarf käme sonst als vierter Parameter an jeder
/// Aufrufstelle an, auch an denen, die ihn nicht brauchen.
struct HeroSlideshowContext<Slide> {
    let slides: [Slide]
    /// Immer ein gültiger Index in `slides`; der Container ruft den Inhalt nur mit Inhalt auf.
    let activeIndex: Int
    /// Springt auf einen Platz und startet die Standzeit von vorn — derselbe Weg, den auch Wisch
    /// und Punkte-Tipp nehmen.
    let jump: (Int) -> Void
    var hold: (UUID, Bool) -> Void = { _, _ in } // synchrone Sperre je Besitzer (B-974)
    var activeSlide: Slide { slides[activeIndex] }
}

struct HomeHeroSlideshow<Slide: Identifiable, Banner: View>: View {
    let slides: [Slide]
    /// **Nur tvOS, nur für den Katalog-Kopf** (B-782, Nutzerentscheid 2026-09-05): Links/Rechts
    /// blättert, wenn der Fokus im Kopf liegt.
    ///
    /// **Warum die Startseite das ausdrücklich NICHT bekommt** (Default `false`): Dort bewegt
    /// Links/Rechts den Fokus zwischen den zwei Bühnen-Knöpfen „Abspielen" und „Details"; ein
    /// `onMoveCommand` am Container verschluckte genau diese Bewegung. Der Katalog-Kopf ist EIN Knopf
    /// und hat keine horizontalen Nachbarn. Seit B-898 R4 blättert auch die Startseite — aber nur am
    /// Rand und über die Knöpfe selbst (Links auf „Abspielen", Rechts auf „Details", dazwischen
    /// wechselt der Fokus wie gewohnt); sie springt über `HeroSlideshowContext.jump`.
    var pagesWithHorizontalMoves = false
    /// Standzeit je Platz. Die Startseite bleibt bei ihren sieben Sekunden; die Coverflow-Bühne
    /// über den Kategorien nennt vier (B-800, Prototyp-Wert).
    var slideDuration: Duration = .seconds(7)
    /// **Nur für Inhalte, die ihre eigenen Punkte mitbringen** (B-800): Die Coverflow-Bühne setzt
    /// Titel, Meta-Zeile und Punkte als einen zusammenhängenden Block unter die Karten. Zwei
    /// Punktreihen übereinander wären das Ergebnis, wenn dieser Container seine eigene behielte.
    var showsPageDots = true
    /// **Nur iOS/iPadOS-Startseite** (B-898 R3): Abstand der Seitenpunkte vom unteren Rand der Bühne
    /// (`HomeStageMetrics.dotsBottomInset`), am Fuß des Bildes (B-649). Default 0.
    var pageDotsBottomInset: CGFloat = 0
    /// Seitliche Sicherheitsränder: Die Punkte stehen mittig im sicheren Bereich.
    var pageDotsLeadingInset: CGFloat = 0, pageDotsTrailingInset: CGFloat = 0
    /// **Nur iOS/iPadOS-Startseite** (DES-0017): Höhe des oberen Sicherheitsrands im Scroll-Raum; die
    /// Seitenpunkte blenden vor dieser Kante aus. 0 = Bestand.
    var pageDotsTopFadeInset: CGFloat = 0
    /// **Nur für Inhalte, die ihre Übergänge selbst animieren** (B-800): Die Bühne bewegt fünf
    /// Karten gleichzeitig mit einer eigenen Kurve. Eine zweite Animation von außen legte sich
    /// darüber und ergäbe eine Bewegung, die keine der beiden gemeint hat.
    var contentAnimatesItself = false
    /// **Nur für Bühnen, die mehrere Karten gleichzeitig zeigen** (B-800, Nutzerentscheid
    /// 2026-09-06): „Bewegung reduzieren" schaltet die Rotation ab statt nur die Blende zu
    /// ändern, und solange VoiceOver läuft, ruht sie ebenfalls — sonst öffnete ein Doppeltipp
    /// einen anderen Titel als den gerade angesagten.
    ///
    /// **Warum die Startseite das ausdrücklich NICHT bekommt** (Default `false`): Ihr Verhalten
    /// ist abgenommen und nicht Teil dieses Auftrags. Eine Angleichung wäre ein eigener Punkt.
    var pausesForAccessibility = false
    /// Katalog-Kopf auf tvOS (eingeklappt, aber montiert) und Startseite iOS (B-974: Bühne nicht aktiv).
    /// Solange sie niemand sieht, ruht die Rotation (`CoverflowAutoAdvance.Conditions.stageHidden`).
    var isStageHidden = false
    /// Nur der Katalog-Kopf auf tvOS: verlässt die Bühne Richtung Kategorien. `nil` heißt, diese
    /// Richtung nicht anfassen — die Startseite braucht den nativen Weg in die erste Reihe.
    var onMoveDown: (() -> Void)?
    /// Rendert den Inhalt der Bühne. `HomeContent` baut Item/Aktionen (Route-ehrlich) und hält
    /// damit Routing-Wissen aus diesem reinen Anzeige-Container heraus.
    ///
    /// **Kontext statt einzelnem Slide** (B-800): Die Startseite zeigt weiterhin nur den aktiven
    /// Platz und greift sich genau ihn heraus — für sie ändert sich nichts. Die Coverflow-Bühne
    /// braucht dagegen alle Karten gleichzeitig, weil die Nachbarn Teil des Bildes sind, und sie
    /// muss selbst springen können (Tipp auf eine Nachbarkarte, Tipp auf einen Punkt, die
    /// VoiceOver-Verstellaktion).
    /// `@ViewBuilder`, damit eine Aufrufstelle den aktiven Slide erst an einen Namen binden und
    /// ihn dann mehrfach verwenden kann (die tvOS-Startseite reicht ihn an vier Stellen weiter).
    /// Ohne den Builder wäre die Closure auf einen einzigen Ausdruck festgelegt.
    @ViewBuilder let banner: (HeroSlideshowContext<Slide>) -> Banner

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.colorScheme) private var colorScheme
    @State private var currentIndex = 0
    @State private var holder: UUID? // Besitzer der Sperre (`HeroSlideshowContext.hold`), live gelesen
    /// Manuelle Sprünge (Punkte-Tap) erhöhen das Token — die Timer-Task startet neu und die
    /// volle Standzeit beginnt von vorn.
    @State private var interactionToken = 0
    #if os(iOS)
    /// Pausiert den Auto-Wechsel nur bei einer erkannten horizontalen Hero-Geste. Die Geste beginnt
    /// nur waagerecht, damit vertikales Scrollen unangetastet bleibt (B-915).
    @State private var isHorizontalDragActive = false
    #endif
    #if os(tvOS)
    /// „Fokus liegt IRGENDWO im Hero": `.focused($binding)` am
    /// Banner-Container blieb dauerhaft false — der Container selbst ist nicht fokussierbar, der
    /// Fokus sitzt auf den Buttons DARIN. `focusedValue` hat genau die gebrauchte Semantik: der
    /// publizierte Wert ist sichtbar, solange der Fokus im markierten Teilbaum liegt. Für den
    /// Timer-Loop in `@State` gespiegelt (`onChange`) — die State-Box liest eine langlebige Task
    /// garantiert live, beim Wrapper-Read aus der Task-Kopie wäre das ein Implementierungsdetail.
    @FocusedValue(\.heroContainsFocus) private var heroContainsFocus
    @State private var heroFocusSnapshot = false
    #endif
    /// B-533-1-Fix: Start-Wahl-Dialog von `TVHomeHeroStage` offen —
    /// per `HeroInteractionPausedKey` (`.preference`) aus dem Banner-Teilbaum hochgereicht, weil
    /// `isShowingStartChoice` im KIND lebt, der Timer aber im PARENT läuft. Die reine Fokus-Pause
    /// greift hier NICHT: der Dialog übernimmt den Systemfokus, `heroContainsFocus` fällt dabei
    /// auf `false`. Ohne diese zweite Pause würde der ~7-s-Timer den Slide wechseln und
    /// `TVHomeHeroStage.loadProgress()` (`.task(id: slide.id)`) den noch offenen Dialog verwerfen,
    /// bevor die Nutzerin „Fortsetzen"/„Neu starten" wählt.
    @State private var isDialogPaused = false // nur der Apple-TV-Dialog setzt sie

    private var safeIndex: Int {
        slides.isEmpty ? 0 : min(currentIndex, slides.count - 1)
    }

    /// Timer-Identität: Slide-Menge ODER manuelle Interaktion starten den Loop neu.
    private struct TimerID: Equatable {
        let slideIDs: [Slide.ID]
        let interactionToken: Int
        /// Die laufende Task hält ihre View-Kopie und sähe einen späteren Wechsel dieses
        /// Eingangs nie. Als Teil der Identität bricht das Einklappen sie ab, das Aufklappen
        /// startet sie mit dem aktuellen Wert und voller Standzeit neu.
        let isStageHidden: Bool
    }

    var body: some View {
        // B-649: Der Wisch-Indikator steht mittig statt rechts unten (Nutzerentscheid
        // 2026-08-05). Er gehört zum Blättern durch die Bühne, und ein mittiger Punktestreifen
        // ist das Muster, das Nutzer von jedem Karussell kennen — rechts unten sah er aus wie
        // eine Randnotiz zum Bild.
        ZStack(alignment: .bottom) {
            // Kein Aufruf ohne Inhalt: `activeSlide` griffe sonst in eine leere Menge. Alle
            // Aufrufstellen prüfen das ohnehin schon vorher; hier trägt es der Container.
            if !slides.isEmpty {
                banner(
                    HeroSlideshowContext(
                        slides: slides, activeIndex: safeIndex, jump: selectSlide(at:), hold: { id, on in holder = on ? id : (holder == id ? nil : holder) }
                    )
                )
                // B-476: der Banner-Unterbaum behält beim Auto-Advance seine Identität.
                // Ein `.id(slide.id)` ersetzte bisher den obersten Scroll-Inhalt alle sieben
                // Sekunden und konnte SwiftUIs Scroll-Anker am Listenende verwerfen.
                .contentTransition(reduceMotion ? .identity : .opacity)
                #if os(tvOS)
                .focusedValue(\.heroContainsFocus, true)
                #endif
            }

            #if os(iOS)
            if showsPageDots, slides.count > 1 {
                pageDots
            }
            #endif
        }
        .animation(containerAnimation, value: safeIndex)
        #if os(iOS)
        // B-915: UIKit-Geste, die nur waagerecht beginnt — siehe `HeroHorizontalPanGesture`.
        .gesture(HeroHorizontalPanGesture(
            onBegan: { isHorizontalDragActive = true },
            onEnded: finishHeroSwipe(translation:predictedEndTranslation:),
            // Abgebrochen: ohne Weg kein Platzwechsel, die Pause endet mit voller Standzeit.
            onCancelled: { finishHeroSwipe(translation: .zero, predictedEndTranslation: .zero) }
        ))
        #endif
        .task(id: TimerID(
            slideIDs: slides.map(\.id), interactionToken: interactionToken,
            isStageHidden: isStageHidden
        )) {
            await autoAdvance()
        }
        .onChange(of: slides.map(\.id)) { old, new in
            // Slide-Menge geändert: Die gezeigte Folie bleibt, falls es sie noch gibt (B-972), sonst zurück an den Anfang.
            let shown = old.isEmpty ? nil : old[min(currentIndex, old.count - 1)]
            currentIndex = shown.flatMap { new.firstIndex(of: $0) } ?? 0
            #if os(iOS)
            isHorizontalDragActive = false
            #endif
        }
        #if DEBUG
        // Nur Tests (B-898 R3b): meldet Folienfolge und aktiven Platz samt Sprung — dasselbe
        // „ausgewählt“, das die Seitenpunkte VoiceOver nennen —, ohne den privaten Index anzufassen.
        .onChange(of: HomeSlideshowReport(ids: slides.map { String(describing: $0.id) }, index: safeIndex), initial: true) { _, report in
            HomeRebuildProbe.slideshowSink?(report.ids, report.index, selectSlide(at:))
        }
        #endif
        #if os(tvOS)
        .onChange(of: heroContainsFocus == true) { _, containsFocus in
            heroFocusSnapshot = containsFocus
        }
        .onPreferenceChange(HeroInteractionPausedKey.self) { paused in
            isDialogPaused = paused
        }
        // Der Modifier steht bedingungslos da, greift aber nur, wenn der Aufrufer es verlangt:
        // Ein `if pagesWithHorizontalMoves` um den Modifier herum änderte den View-Typ und damit
        // die Identität des Teilbaums — die Bühne würde beim Umschalten neu aufgebaut.
        .onMoveCommand { direction in
            switch direction {
            case .left:
                guard pagesWithHorizontalMoves else { break }
                page(.previous)
            case .right:
                guard pagesWithHorizontalMoves else { break }
                page(.next)
            case .down:
                guard let onMoveDown else { break }
                onMoveDown()
            default: break
            }
        }
        #endif
    }

    /// Der Übergang, den dieser Container selbst legt. Inhalte, die ihre Bewegung mitbringen,
    /// bekommen `nil` — zwei Animationen übereinander ergeben eine dritte, die niemand gemeint hat.
    private var containerAnimation: Animation? {
        if contentAnimatesItself { return nil }
        return reduceMotion ? nil : .easeInOut(duration: 0.8)
    }

    /// **Alle Gründe gegen ein Weiterschalten an einer Stelle** (B-800): Die Entscheidung liegt als
    /// reine Funktion im Paket (`CoverflowAutoAdvance.shouldAdvance`) und ist dort ohne Zeitablauf
    /// prüfbar. Vorher standen dieselben Bedingungen als `#if`-Zweige mitten in der Schleife.
    ///
    /// Für die Startseite ist das Ergebnis unverändert: `pausesForAccessibility` ist dort `false`,
    /// die beiden neuen Gründe können also gar nicht greifen.
    private var advanceConditions: CoverflowAutoAdvance.Conditions {
        var conditions = CoverflowAutoAdvance.Conditions(slideCount: slides.count, dialogPaused: holder != nil)
        if pausesForAccessibility {
            conditions.reduceMotion = reduceMotion
            conditions.voiceOverRunning = voiceOverEnabled
        }
        conditions.stageHidden = isStageHidden
        #if os(tvOS)
        // Fokus liegt im Hero: nicht unterm Nutzer wegrotieren.
        conditions.focusInsideStage = heroFocusSnapshot
        // B-533-1-Fix: Start-Wahl-Dialog offen — derselbe Slide muss stehen
        // bleiben, bis die Nutzerin wählt oder abbricht (siehe `isDialogPaused`-Doku).
        conditions.dialogPaused = isDialogPaused || holder != nil
        #endif
        #if os(iOS)
        // Ein gerade laufender horizontaler Drag darf nicht vom Timer überholt werden.
        // Das Gesture-Ende startet die volle Standzeit über `interactionToken` neu.
        conditions.horizontalDragActive = isHorizontalDragActive
        #endif
        return conditions
    }

    private func autoAdvance() async {
        // Eingeklappt gibt es nichts zu drehen — und auch keinen Grund, alle vier Sekunden
        // aufzuwachen. Das Aufklappen startet die Task über `TimerID` neu.
        guard slides.count > 1, !isStageHidden else { return }
        while !Task.isCancelled {
            try? await Task.sleep(for: slideDuration)
            guard !Task.isCancelled else { return }
            // Abgelehnt heißt: Standzeit erneut abwarten und dann erneut prüfen.
            guard CoverflowAutoAdvance.shouldAdvance(advanceConditions) else { continue }
            currentIndex = (safeIndex + 1) % slides.count
        }
    }

    /// **Ein Platzwechsel, egal wodurch ausgelöst** — Wisch auf iOS, Links/Rechts auf der Apple TV.
    /// Beide Wege müssen dieselbe zyklische Rechnung und denselben Timer-Neustart nehmen; zwei
    /// Kopien liefen unweigerlich auseinander.
    /// Sprung auf einen Platz: Punkte-Tipp auf der Startseite, dazu seit B-800 jeder Sprung, den
    /// die Coverflow-Bühne auslöst (Nachbarkarte, Punkt, VoiceOver-Verstellaktion). Die Standzeit
    /// beginnt dabei von vorn — der Nutzer hat die Bühne gerade angefasst.
    private func selectSlide(at index: Int) {
        guard slides.indices.contains(index), holder == nil, !isDialogPaused else { return }
        currentIndex = index
        interactionToken += 1
    }

    private func page(_ direction: HeroPageNavigation.Direction) {
        guard holder == nil, !isDialogPaused, let destination = HeroPageNavigation.destinationIndex(
            currentIndex: safeIndex, itemCount: slides.count, direction: direction
        ) else { return }
        currentIndex = destination
        interactionToken += 1
    }

    #if os(iOS)
    private func finishHeroSwipe(translation: CGSize, predictedEndTranslation: CGSize) {
        let wasHorizontalDrag = isHorizontalDragActive
        isHorizontalDragActive = false
        guard wasHorizontalDrag else { return }

        guard let direction = HeroPageNavigation.direction(
            translation: translation,
            predictedEndTranslation: predictedEndTranslation
        ) else {
            // Kein erkannter Wisch: kein Platzwechsel, aber die Standzeit beginnt trotzdem von
            // vorn — der Nutzer hat die Bühne angefasst.
            interactionToken += 1
            return
        }
        page(direction)
    }

    /// Seitenpunkte (B-898 R3): frei stehende Punkte ohne Pille, kein Amber (Plan 3). Die Punkte
    /// stehen im Auslauf und tragen deshalb die Textfarbe des Modus (weiße Punkte auf Glas
    /// verschwanden im hellen Modus, Sichtprüfung R3), seit B-998 mit Lichthof, weil das Fußband teils auf dem Bild liegt. **Trefferfläche je Punkt mindestens 44 pt
    /// hoch** (Plan 4.5), sichtbarer Abstand bleibt.
    /// **Für VoiceOver ein verstellbares Element** (R12, F5): „Seitenpunkte“, Wert „Titel n von m“, Hoch/Runter
    /// blättert (Muster `CoverflowStageView`). Die 16 pt breiten Einzelpunkte sind für VoiceOver nicht mehr
    /// erreichbar, bleiben aber Tippziele für Touch. Das Bild bleibt unverändert.
    private var pageDots: some View {
        let ink = DesignTokens.primaryText(for: colorScheme)
        let target = ControlMetrics.phone.minTarget.height
        // Der Fußabstand gleicht die größere Trefferhöhe aus (frühere Box: Punkt 8 + 2 × 8).
        let visibleBox = Spacing.s8 + 2 * Spacing.s8
        let bottom = max(pageDotsBottomInset - (target - visibleBox) / 2, 0)
        return HStack(spacing: 0) {
            ForEach(slides.indices, id: \.self) { index in
                Button {
                    selectSlide(at: index)
                } label: {
                    Capsule()
                        .fill(index == safeIndex ? ink : ink.opacity(0.45))
                        .frame(width: index == safeIndex ? Spacing.s24 : Spacing.s8, height: Spacing.s8).stageHaloAlways()
                        .padding(.horizontal, Spacing.s4)
                        .frame(minHeight: target)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Seitenpunkte"))
        .accessibilityValue(Text("Titel \((safeIndex + 1).formatted()) von \(slides.count.formatted())"))
        .accessibilityAdjustableAction { page($0 == .increment ? .next : .previous) }
        .padding(.bottom, bottom)
        .padding(.leading, pageDotsLeadingInset)
        .padding(.trailing, pageDotsTrailingInset)
        .modifier(PageDotsTopFade(topInset: pageDotsTopFadeInset))
    }
    #endif
}

/// Stabile Kopfleiste des Start-Screens (B-468, B-898 R3: Wortmarke oben links an der Randlinie): liegt als nicht rotierender Layer über
/// der Hero-Slideshow und ersetzt dort den nativen „Start"-Titel. In Zuständen ohne Hero wird
/// dieselbe View auf dem warmen App-Hintergrund gerendert, damit Branding und Settings-Zugang
/// nicht von vorhandenen Katalogdaten abhängen.
/// B-500: Reine Wortmarke. Das Zahnrad ist in die Tab-Bar gewandert — es reagierte auf dem
/// iPad nicht, und die Ursache musste nie gefunden werden, weil der Knopf entfällt.
struct HomeBrandHeader: View {
    let isOverHero: Bool
    let horizontalInset: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        brand
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, horizontalInset)
    }

    private var brand: some View {
        HStack(spacing: brandSpacing) {
            LuminaTVGlyphView(style: .dark, size: glyphSize)
                .accessibilityHidden(true)
            wordmark
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "LuminaTV"))
        .accessibilityAddTraits(.isImage)
    }

    private var wordmark: Text {
        let lumina = Text(verbatim: "Lumina")
            .font(wordmarkFont)
            .foregroundStyle(foregroundColor)
        let tvSuffix = Text(verbatim: "TV")
            .font(wordmarkFont.weight(.heavy))
            // Über dem Bild liegt der Kopfschatten, also gilt dort das Amber des dunklen Modus;
            // das dunklere Amber des hellen Modus verschwand auf dunklen Motiven (Sichtprüfung R3).
            .foregroundStyle(DesignTokens.accent(for: isOverHero ? .dark : colorScheme))
        // `lumina`/`tvSuffix` sind bereits Text-Bausteine, keine Zeichenketten (B-598-Ausnahme).
        return Text("\(lumina)\(tvSuffix)")
    }

    private var foregroundColor: Color {
        isOverHero ? .white : DesignTokens.primaryText(for: colorScheme)
    }

    private var glyphSize: CGFloat {
        #if os(tvOS)
        ControlMetrics.tv.iconField
        #else
        Spacing.s24
        #endif
    }

    /// Wortmarke in der Rolle „Zeilentitel“ (Headline; wächst mit Dynamic Type, auf der Apple TV fest 29 pt).
    private var wordmarkFont: Font { TextRole.lineTitle.font }

    private var brandSpacing: CGFloat {
        #if os(tvOS)
        Spacing.s12
        #else
        Spacing.s8
        #endif
    }
}

/// Gebündelte Übergabe der einmal pro Body-Durchlauf ermittelten Safe-Area-/Layoutwerte.
/// Hält `HomeContent.contentStack` klein und verhindert, dass einzelne Werte zwischen Hero,
/// Header und Rails auseinanderlaufen.
struct HomeContentLayoutContext {
    /// DES-0017: Oberer Sicherheitsrand (Statusleiste) im Scroll-Raum.
    let topSafeInset: CGFloat
    let headerTopInset: CGFloat
    let headerHorizontalInset: CGFloat
    let railLeadingInset: CGFloat
    let railTrailingInset: CGFloat
    let bottomInset: CGFloat
    /// B-594: Sichtbare Höhe der Scroll-Spalte inklusive der Sicherheitsränder oben und unten
    /// (unten seit B-839) — also die volle Bildschirmhöhe.
    /// Nur die tvOS-Vollbild-Bühne liest das Feld — sie füllt seit B-839 genau diese Höhe, damit
    /// die Rails unabhängig von abweichenden Rändern erst beim Navigieren nach unten erscheinen.
    /// iOS/iPadOS befüllen es mit, lesen es aber nicht.
    let heroViewportHeight: CGFloat
}

struct HomeLayoutMetrics {
    /// Höhe der ganzen Bühne (iPhone/iPad: `HomeStageMetrics.stageHeight`) — auf die
    /// sich Rail-Abstand und Quellenwechsel-Vorwärmung beziehen.
    let heroHeight: CGFloat
    /// B-898 R2: Raster der Fensterbreite — Kartenmaße der Reihen, einmal je Breite gerechnet.
    let grid: GridMetrics
    var railCardWidth: CGFloat { grid.posterRailCardSize.width }
    var railCardHeight: CGFloat { grid.posterRailCardSize.height }
    let horizontalInset: CGFloat
    let headerTopSpacing: CGFloat
    let bottomClearance: CGFloat
}

extension HomeContent {
    func brandedEmptyState(safeAreaInsets: EdgeInsets) -> some View {
        ZStack(alignment: .top) {
            emptyState
                .padding(.horizontal, layoutMetrics.horizontalInset)
                .padding(.top, safeAreaInsets.top + emptyStateTopOffset)
            HomeBrandHeader(
                isOverHero: false,
                horizontalInset: emptyStateSafeLeading(safeAreaInsets) + layoutMetrics.horizontalInset
            )
            .padding(.top, safeAreaInsets.top + layoutMetrics.headerTopSpacing)
        }
        .ignoresSafeArea(edges: .top)
    }

    /// Der Leerzustand respektiert die seitlichen Sicherheitsränder auf iOS schon selbst (nur oben
    /// überzeichnet); nur der Apple TV addiert sie zur Kopfzeile.
    private func emptyStateSafeLeading(_ insets: EdgeInsets) -> CGFloat {
        #if os(tvOS)
        platformSafeHorizontalInsets(insets).leading
        #else
        0
        #endif
    }

    /// Abstand des Leerzustands unter der Kopfleiste: 64 (Raster, alle Plattformen).
    private var emptyStateTopOffset: CGFloat { Spacing.s64 }

    /// Seitliche Sicherheitsränder für Kopfzeile, Reihen und Hinweise. Auf iOS gilt seit B-898 R3 der
    /// echte Rand (iPhone quer, Duo-Tab-Leiste): Der Inhalt zeichnet über ihn hinweg, Randlinie =
    /// Sicherheitsrand + Rasterrand; die Raster-Breite ist die sichere Breite. Nur Seiten, oben/unten 0.
    func platformSafeHorizontalInsets(_ insets: EdgeInsets) -> EdgeInsets {
        #if os(tvOS)
        insets
        #else
        EdgeInsets(top: 0, leading: insets.leading, bottom: 0, trailing: insets.trailing)
        #endif
    }

    /// B-533 ①: Auf iOS/iPadOS trägt `ContentRailStrip` seinen Rand (20/32 pt aus
    /// `GridMetrics`, B-898 R2) selbst als Inhaltsrand — außen kommt nichts dazu. Die tvOS-Custom-Rails
    /// (`tvContinueWatchingRail`/`tvPosterRail`, `HomeScreen+TVLayout.swift`) legen das Inset ohne
    /// `ContentRailStrip` direkt an (Versatz zur Hero-Bühne, `TVHomeHeroStage.contentInset`).
    /// Deshalb platform-getrennt.
    func railHorizontalExtra(for metrics: HomeLayoutMetrics) -> CGFloat {
        #if os(tvOS)
        metrics.horizontalInset
        #else
        0
        #endif
    }

    /// DES-0007: Rechts läuft die Leiste auf iOS/iPadOS bis zum Rand aus (Rand regelt die Reihe).
    /// tvOS bleibt wie `railHorizontalExtra(for:)`.
    func railTrailingExtra(for metrics: HomeLayoutMetrics) -> CGFloat {
        #if os(tvOS)
        railHorizontalExtra(for: metrics)
        #else
        0
        #endif
    }

    /// Raster der gemessenen Breite; vor der ersten Messung die Breite eines Standardgeräts.
    func railGrid(fallbackWidth: CGFloat) -> GridMetrics {
        GridMetrics(windowWidth: viewportSize.width > 0 ? viewportSize.width : fallbackWidth)
    }

    var layoutMetrics: HomeLayoutMetrics {
        #if os(tvOS)
        // B-533 ① Task 3: Handoff-Werte (Design 8a, 1:1 tvOS-pt). `horizontalInset` 0: Wortmarke,
        // Bühnentext, Rail-Überschriften, Poster und Anpassen-Knopf stehen bündig an der Safe-Area
        // (80 pt, B-839, Nutzerentscheid 2026-10-29); die Bühne liest `railLeadingInset`.
        HomeLayoutMetrics(
            // Nennhöhe für die Zählung sichtbarer Reihen beim Vorwärmen, wertgleich zum früheren Wert
            // (B-898 R4): die tatsächliche Bühnenhöhe liefert `TVHomeStageMetrics`.
            heroHeight: TVHomeStageMetrics.preheatStageHeight,
            grid: GridMetrics(windowWidth: 1_920, isTV: true),
            horizontalInset: 0,
            headerTopSpacing: TVHomeStageMetrics.wordmarkTopSpacing,
            bottomClearance: 64
        )
        #else
        // B-898 R3: Breitenklasse aus der Fensterbreite (keine Geräteabfrage), Bühne über `HomeStageMetrics`.
        let grid = railGrid(fallbackWidth: horizontalSizeClass == .regular ? 820 : 393)
        return HomeLayoutMetrics(
            heroHeight: heroStageMetrics(topSafeInset: topSafeInsetMeasured).stageHeight,
            grid: grid,
            horizontalInset: grid.margin,
            headerTopSpacing: Spacing.s12,
            bottomClearance: grid.widthClass == .s ? Spacing.s96 + Spacing.s8 : Spacing.s48
        )
        #endif
    }
}

#if os(tvOS)
/// Publikations-Schlüssel für „Fokus liegt im Hero" — siehe `HomeHeroSlideshow.heroContainsFocus`.
private struct HeroContainsFocusKey: FocusedValueKey {
    typealias Value = Bool
}

extension FocusedValues {
    var heroContainsFocus: Bool? {
        get { self[HeroContainsFocusKey.self] }
        set { self[HeroContainsFocusKey.self] = newValue }
    }
}

/// Publikations-Schlüssel „Start-Wahl-Dialog ist offen" (B-533-1-Fix) — anders
/// als `HeroContainsFocusKey` (Fokus-basiert, `FocusedValue`) braucht dieses Signal einen
/// `PreferenceKey`: `TVHomeHeroStage` (Kind) setzt `isShowingStartChoice` und muss den Wert aktiv
/// zur Slideshow (Parent) HOCHREICHEN, statt ihn nur im Fokus-Teilbaum zu publizieren — der Dialog
/// entzieht dem Hero-Teilbaum ja gerade den Fokus. NICHT `private`: `TVHomeHeroStage.swift` setzt
/// `.preference(key:value:)` direkt mit diesem Typ (kein Key-Path-Umweg wie bei `FocusedValues`),
/// beide Dateien kompilieren im selben tvOS-App-Target. `reduce` per `||`: sobald irgendein
/// Teilbaum-Eintrag pausiert, bleibt der Timer stehen (hier immer genau ein aktiver Slide/Banner).
struct HeroInteractionPausedKey: PreferenceKey {
    static var defaultValue: Bool { false }
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = value || nextValue()
    }
}
#endif

#if os(iOS)
/// DES-0017: Blendet die Seitenpunkte mit dem Scrollversatz aus, bevor sie die obere sichere
/// Kante erreichen. Mit „Bewegung reduzieren" gibt es keinen weichen Übergang, nur Ein/Aus.
private struct PageDotsTopFade: ViewModifier {
    let topInset: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Strecke oberhalb der Kante, auf der die Pille ausblendet.
    private static let fadeDistance: CGFloat = Spacing.s32

    func body(content: Content) -> some View {
        if topInset > 0 {
            let reduce = reduceMotion
            let inset = topInset
            let fade = Self.fadeDistance
            content.visualEffect { view, proxy in
                let distance = proxy.frame(in: .scrollView).minY - inset
                let opacity = reduce
                    ? (distance > fade / 2 ? 1.0 : 0.0)
                    : min(max(distance / fade, 0), 1)
                return view.opacity(opacity)
            }
        } else {
            content
        }
    }
}
#endif
