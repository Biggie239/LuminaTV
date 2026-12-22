import SwiftUI

/// Ein Titel auf der Coverflow-Bühne. Wertgetrieben wie jede Karte des Design-Systems: Die
/// Ansicht kennt weder Katalog noch TMDB noch den Artwork-Speicher, sondern bekommt alles
/// fertig übergeben.
@MainActor
public struct CoverflowStageSlide: Identifiable {
    /// Stabile Identität. Sie hält die Karte während des Blätterns zusammen — ohne sie würde beim
    /// Weiterschalten jedes Mal ein neues Bild geladen statt das vorhandene verschoben.
    public let id: String
    /// `nil` zeigt den Farbverlauf — der ausdrückliche Ausnahmefall „kein Plakat vorhanden".
    public let posterURL: URL?
    /// Kommt von der Aufrufstelle, damit ein Titel ohne Bild dieselbe Fläche zeigt wie in jeder
    /// Karten- und Downloadliste. Eine zweite Palette daneben wäre genau die stille Abweichung,
    /// die später niemand zurückführt.
    public let placeholderGradient: LinearGradient
    public let title: String
    /// Kategorie des Titels — der Untertitel, wenn es keine Meta-Felder gibt (etwa ohne
    /// TMDB-Schlüssel).
    public let categoryTitle: String?
    public let ratingText: String?
    public let yearText: String?
    public let genreText: String?

    public init(
        id: String,
        posterURL: URL?,
        placeholderGradient: LinearGradient,
        title: String,
        categoryTitle: String? = nil,
        ratingText: String? = nil,
        yearText: String? = nil,
        genreText: String? = nil
    ) {
        self.id = id
        self.posterURL = posterURL
        self.placeholderGradient = placeholderGradient
        self.title = title
        self.categoryTitle = categoryTitle
        self.ratingText = ratingText
        self.yearText = yearText
        self.genreText = genreText
    }
}

/// **Die Coverflow-Bühne über den Kategorien** (B-800).
///
/// Fünf sichtbare Karten, die aktive mittig und aufrecht, je zwei gekippte Nachbarn dahinter,
/// darunter Titel, Meta-Zeile und Seiten-Punkte. Anordnung, Weiterschalt-Entscheid und Tipp-Zonen
/// kommen aus `CoverflowStageGeometry`, `CoverflowAutoAdvance` und `CoverflowTapZone` — diese Datei
/// rendert nur.
///
/// **Was die Bühne NICHT selbst macht.** Timer, Fernbedienungs-Kommandos und der Fokus-Zustand
/// bleiben beim Aufrufer. Eine zweite Timer-Schleife neben der bestehenden liefe unweigerlich
/// auseinander, und `onMoveCommand` gehört an dieselbe Stelle, an der auch der aktive Index lebt.
/// Wenn der Katalog die Bühne programmatisch wieder ansteuern muss, reicht er eine Focus-Bindung
/// herein — die Bühne erzeugt keinen eigenen Fokus-Zustand.
///
/// **Auf tvOS ist genau EIN Element fokussierbar** — eine unsichtbare Fläche über der aktiven
/// Karte. Wären die Nachbarn Knöpfe, wanderte der Fokus bei Links/Rechts auf die Nachbarkarte,
/// statt zu blättern; `onMoveCommand` des Containers verschluckte diese Bewegung dann (dieselbe
/// Falle, die `TVHomeHeroStage` mit seinen zwei Knöpfen dokumentiert). Und weil die Fläche
/// **außerhalb** der Kartenschleife liegt, behält sie ihre Identität über jeden Platzwechsel
/// hinweg — der Fokus bleibt beim Blättern stehen, statt bei jedem Schritt neu vergeben zu werden.
@MainActor
public struct CoverflowStageView: View {
    public let slides: [CoverflowStageSlide]
    public let activeIndex: Int
    public let metrics: CoverflowStageMetrics
    /// Tipp auf die aktive Karte (iOS) bzw. Select auf der Fernbedienung (tvOS).
    public let onOpenDetails: () -> Void
    /// Sprung auf einen anderen Titel — Tipp auf eine Nachbarkarte, Tipp auf einen Punkt oder die
    /// VoiceOver-Verstellaktion. Der Container setzt daraufhin auch die Standzeit zurück.
    public let onJump: (Int) -> Void
    /// tvOS-Katalog: der Aufrufer besitzt den Fokus und legt ihn auf die aktive Karte.
    public let stageFocused: FocusState<Bool>.Binding?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        slides: [CoverflowStageSlide],
        activeIndex: Int,
        metrics: CoverflowStageMetrics,
        onOpenDetails: @escaping () -> Void,
        onJump: @escaping (Int) -> Void,
        stageFocused: FocusState<Bool>.Binding? = nil
    ) {
        self.slides = slides
        self.activeIndex = activeIndex
        self.metrics = metrics
        self.onOpenDetails = onOpenDetails
        self.onJump = onJump
        self.stageFocused = stageFocused
    }

    /// Rundung der Karten — dieselbe Zahl wie bei den Poster-Karten, damit die Bühne nicht anders
    /// gerundet ist als die Zeilen darunter.
    static let cornerRadius = ContentPosterCard.artworkCornerRadius

    public var body: some View {
        VStack(spacing: 0) {
            cards
            textBlock
        }
        .frame(maxWidth: .infinity)
        .frame(height: metrics.height)
        // Strukturell clippen: Die äußeren Karten reichen bewusst über den Bildschirmrand hinaus,
        // dürfen aber weder in die Titelleiste darüber noch in die Kategorienliste darunter laufen
        // (Lehre aus B-427/B-491a).
        .clipped()
        .animation(transitionAnimation, value: activeIndex)
        .animation(transitionAnimation, value: slides.count)
        #if !os(tvOS)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(Text("Öffnet Details"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onOpenDetails() }
        .accessibilityAdjustableAction(adjust)
        #endif
    }

    // MARK: - Karten

    private var slots: [CoverflowSlot] {
        CoverflowStageGeometry.slots(
            slideCount: slides.count,
            activeIndex: activeIndex,
            metrics: metrics,
            reduceMotion: reduceMotion
        )
    }

    private var cards: some View {
        GeometryReader { proxy in
            ZStack {
                ForEach(slots, id: \.slideIndex) { slot in
                    card(for: slot)
                }
                #if os(tvOS)
                focusTarget
                #endif
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            #if !os(tvOS)
            // Die Trefferprüfung läuft über die x-Position, nicht über die einzelne gedrehte
            // Karte — siehe `CoverflowTapZone`.
            .contentShape(Rectangle())
            .onTapGesture { location in
                handleTap(atX: location.x, stageWidth: proxy.size.width)
            }
            #endif
        }
        .frame(height: metrics.cardHeight)
    }

    @ViewBuilder
    private func card(for slot: CoverflowSlot) -> some View {
        if slides.indices.contains(slot.slideIndex) {
            let slide = slides[slot.slideIndex]
            poster(for: slide)
                .frame(width: metrics.cardWidth, height: metrics.cardHeight)
                .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
                .overlay {
                    // Der Prototyp dunkelt mit CSS `brightness` ab, das MULTIPLIZIERT; SwiftUIs
                    // `.brightness` ADDIERT und träfe eine andere Farbe. Eine geclippte schwarze
                    // Fläche kommt dem Original am nächsten.
                    RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                        .fill(.black.opacity(slot.dimming))
                }
                .shadow(
                    color: Self.shadowColor,
                    radius: CoverflowCaptionMetrics.current.shadowRadius,
                    y: CoverflowCaptionMetrics.current.shadowOffsetY
                )
                // Reihenfolge von innen nach außen: erst drehen, dann skalieren, dann versetzen.
                // CSS wendet `translateX · scale · rotateY` von rechts nach links an; eine andere
                // Reihenfolge ergibt sichtbar andere Bahnen.
                .rotation3DEffect(
                    .degrees(slot.rotationDegrees),
                    axis: (x: 0, y: 1, z: 0),
                    perspective: metrics.perspective
                )
                .scaleEffect(slot.scale)
                .offset(x: slot.xOffset)
                .opacity(slot.opacity)
                .zIndex(slot.zIndex)
                // Die Karten sind Dekoration: Getippt wird über die Zone, fokussiert über die
                // unsichtbare Fläche, und vorgelesen wird die Bühne als Ganzes.
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                // Trägt den Wechsel bei „Bewegung reduzieren": Dort bleibt genau eine Karte übrig,
                // ihre Identität wechselt beim Blättern, und der Übergang ist damit reine Deckkraft
                // statt einer Bahn. Im Normalfall behalten die Karten ihre Identität, der Übergang
                // greift also gar nicht erst.
                .transition(.opacity)
        }
    }

    private func poster(for slide: CoverflowStageSlide) -> some View {
        Group {
            if let url = slide.posterURL {
                CachedPosterImage(
                    url: url,
                    targetSize: metrics.cardSize,
                    content: { image in
                        image
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: metrics.cardWidth, height: metrics.cardHeight)
                            .clipped()
                    },
                    placeholder: { slide.placeholderGradient }
                )
                .id(url)
            } else {
                slide.placeholderGradient
            }
        }
        .frame(width: metrics.cardWidth, height: metrics.cardHeight)
    }

    #if os(tvOS)
    /// Die einzige fokussierbare Fläche der Bühne — unsichtbar, exakt so groß wie die aktive Karte.
    /// Der Hausstil zeichnet seinen Ring auf dem Button-Label; ein klares Label in Kartengröße legt
    /// ihn damit genau um die aktive Karte statt um die ganze Bühne.
    private var focusTarget: some View {
        Button(action: onOpenDetails) {
            Color.clear
                .frame(width: metrics.cardWidth, height: metrics.cardHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.iptvTvFocus(cornerRadius: Self.cornerRadius))
        .optionalFocused(stageFocused)
        .disabled(slides.isEmpty)
        .zIndex(10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(Text("Öffnet Details"))
        .accessibilityAdjustableAction(adjust)
    }
    #endif

    // MARK: - Titel, Meta-Zeile und Punkte

    private var activeSlide: CoverflowStageSlide? {
        slides.indices.contains(activeIndex) ? slides[activeIndex] : nil
    }

    private var textBlock: some View {
        CoverflowStageCaption(
            slide: activeSlide,
            slideCount: slides.count,
            activeIndex: activeIndex,
            height: metrics.textBlockHeight,
            onJump: onJump
        )
    }

    // MARK: - Interaktion

    private func handleTap(atX x: CGFloat, stageWidth: CGFloat) {
        switch CoverflowTapZone.target(
            atX: x, stageWidth: stageWidth, slots: slots, metrics: metrics
        ) {
        case .openDetails:
            onOpenDetails()
        case .jump(let slideIndex):
            onJump(slideIndex)
        case .none:
            break
        }
    }

    /// VoiceOver-Verstellaktion. Sie nimmt denselben zyklischen Weg wie Wisch und Fernbedienung —
    /// zwei Rechnungen nebeneinander liefen unweigerlich auseinander.
    private func adjust(_ direction: AccessibilityAdjustmentDirection) {
        let heroDirection: HeroPageNavigation.Direction = direction == .increment ? .next : .previous
        guard let destination = HeroPageNavigation.destinationIndex(
            currentIndex: activeIndex, itemCount: slides.count, direction: heroDirection
        ) else { return }
        onJump(destination)
    }

    // MARK: - Ansage

    /// EIN Label für die ganze Bühne — Titel, dann die Meta-Zeile als ein Satzteil. Die
    /// Nachbarkarten bleiben stumm: Ihre Reihenfolge verschiebt sich bei jedem Blättern, als
    /// eigene Elemente gelesen ergäben sie keine verlässliche Reihenfolge.
    private var accessibilityLabel: Text {
        guard let slide = activeSlide else { return Text("Empfehlungen werden geladen") }
        var parts: [String] = [slide.title]
        let meta = HeroMetaSegments.accessibilityPhrase(
            ratingText: slide.ratingText, yearText: slide.yearText, genreText: slide.genreText
        )
        if !meta.isEmpty {
            parts.append(meta)
        } else if let categoryTitle = slide.categoryTitle, !categoryTitle.isEmpty {
            parts.append(categoryTitle)
        }
        return Text(parts.joined(separator: ", "))
    }

    private var accessibilityValue: Text {
        Text("Titel \((activeIndex + 1).formatted()) von \(slides.count.formatted())")
    }

    // MARK: - Bewegung

    /// `cubic-bezier(0.22, 1, 0.36, 1)` aus dem Prototyp gibt es in SwiftUI exakt — eine
    /// Spring-Näherung ist nicht nötig.
    ///
    /// **Bei „Bewegung reduzieren" blendet die Bühne über, statt zu bewegen** (Nutzerentscheid
    /// 2026-09-06): Die Geometrie liefert dann nur die aktive Karte, mittig und aufrecht, und der
    /// Wechsel ist reine Deckkraft — nichts wandert, nichts skaliert, nichts kippt. Die Automatik
    /// ruht dann ohnehin, es bleibt also der Wechsel von Hand.
    private var transitionAnimation: Animation {
        reduceMotion
            ? .easeInOut(duration: 0.35)
            : .timingCurve(0.22, 1, 0.36, 1, duration: CoverflowAutoAdvance.transitionDuration)
    }

    // MARK: - Schatten

    /// Der Prototyp nennt `rgba(48, 26, 4, 0.38)` — ein warmes Braun, kein neutrales Schwarz. Auf
    /// dem hellen Boden liest sich neutrales Grau kühl und fremd. Die Farbe ist reine Darstellung der Bühne
    /// (benannte Ausnahme, B-898 R7b); Weichzeichner und Versatz stehen in `CoverflowCaptionMetrics`.
    private static let shadowColor = Color(
        .sRGB, red: 48.0 / 255.0, green: 26.0 / 255.0, blue: 4.0 / 255.0, opacity: 0.38
    )
}

#if os(tvOS)
extension View {
    /// Die Bühne bleibt ein Renderer: ohne Bindung kein eigener Fokus-Zustand.
    @ViewBuilder
    fileprivate func optionalFocused(_ binding: FocusState<Bool>.Binding?) -> some View {
        if let binding {
            focused(binding)
        } else {
            self
        }
    }
}
#endif

// MARK: - Vorschau

#if DEBUG
@MainActor
private func previewSlides(_ count: Int) -> [CoverflowStageSlide] {
    let titles = [
        "Guru", "Delta-Protokoll", "Letzte Schicht", "Die Schuld", "Nordlicht", "Grenzgang"
    ]
    let years = ["2026", "2024", "2025", "2023", "2026", "2022"]
    return (0..<count).map { index in
        CoverflowStageSlide(
            id: "slide-\(index)",
            posterURL: nil,
            placeholderGradient: LinearGradient(
                colors: [
                    Color(hue: Double(index) / 6.0, saturation: 0.35, brightness: 0.45),
                    Color(hue: Double(index) / 6.0, saturation: 0.5, brightness: 0.2)
                ],
                startPoint: .top,
                endPoint: .bottom
            ),
            title: titles[index % titles.count],
            categoryTitle: "VOD DE 4K",
            ratingText: index.isMultiple(of: 2) ? "7,8" : nil,
            yearText: years[index % years.count],
            genreText: "Thriller"
        )
    }
}

@MainActor
private func previewStage(_ count: Int, active: Int = 0) -> some View {
    CoverflowStageView(
        slides: previewSlides(count),
        activeIndex: active,
        metrics: .phone,
        onOpenDetails: {},
        onJump: { _ in }
    )
    .background(DesignTokens.background(for: .light))
}

#Preview("Fünf Karten") {
    previewStage(5, active: 2)
}

#Preview("Sechs Karten") {
    previewStage(6, active: 0)
}

#Preview("Drei Karten") {
    previewStage(3)
}

#Preview("Eine Karte") {
    previewStage(1)
}

#Preview("Fünf Karten, dunkel") {
    CoverflowStageView(
        slides: previewSlides(5),
        activeIndex: 2,
        metrics: .phone,
        onOpenDetails: {},
        onJump: { _ in }
    )
    .background(DesignTokens.background(for: .dark))
    .preferredColorScheme(.dark)
}
#endif
