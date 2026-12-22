import SwiftUI
import IPTVModels
import IPTVDesignSystem
import IPTVSync
import IPTVMetadata

/// Weiterschauen-/Favoriten-Übersicht (B-442/B-443): art-gemischtes Poster-Grid für ALLE Karten
/// einer Home-Rail (Kopfzeilen-Tap auf „Weiterschauen"/„Favoriten") — nicht nur den in der Rail
/// sichtbaren Ausschnitt. Kein eigenes Routing: der Tap ruft nur `onSelect(card)` zurück, das
/// Routing (Serie/Film/Direct-Play) bleibt bei `HomeContent`, dessen Ziel-Modifier
/// (`channelPlayerPresenter`/`seriesDetailDestination`/`movieDetailDestination`/
/// Episode-`fullScreenCover`) am Body hängen und aus jeder Stack-Tiefe feuern (Muster
/// `ChannelDetailTarget`/B-432 — ein eigenes Routing hier würde es duplizieren und wäre
/// risikoreicher). Optionales Per-Karten-Kontextmenü (Weiterschauen reicht das „Entfernen"-Menü
/// durch, Favoriten bleibt menü-los, Muster `ContentRailStrip`/B-436).
///
/// B-480: lädt eigene TMDB-Poster ON-DEMAND pro sichtbarer Karte (Muster `CatalogGroupGridScreen`).
/// Die Home-Reihe lädt nur `favoritesRailLimit` Poster; hier bekommt auch der Rest der (ungedeckelt
/// gezeigten) Favoriten sein Artwork. Der Loader/Drossel ist app-weit geteilt (`ArtworkLoaderProvider`),
/// nur der Anzeige-Store ist pro Übersicht lokal — Netz-Nachladungen der ersten 40 sind Cache-Treffer.
/// B-588: Auf tvOS zeigt die Übersicht seit dem Gerätebefund dasselbe 7-spaltige Poster-Grid wie
/// die Kategorie-Seiten (`HomeRailOverviewScreen+TVLayout.swift`). Die Member unten sind deshalb
/// nur noch modul-intern statt `private` — `private` bindet in Swift an die DATEI, nicht an den
/// Typ (SE-0169, gleiches Muster wie `HomeContent`). iOS bleibt unverändert (Produktentscheid).
struct HomeRailOverviewScreen<Menu: View>: View {
    /// Klartext statt `LocalizedStringKey` (B-588): Die tvOS-Kopfzeile (`TVPosterGridChrome`)
    /// braucht einen `String`; `.navigationTitle` nimmt beides. Aufrufer reichen
    /// `String(localized:)` durch, damit der Lokalisierungs-Check die Schlüssel weiterhin findet.
    let title: String
    let cards: [HomeCard]
    /// B-602: Entscheidet je Karte über die „NEU"-Kapsel. Als Closure vom Aufrufer, weil die
    /// Antwort nicht allein an der Karte hängt: In der **Weiterschauen**-Übersicht bleibt sie
    /// bewusst aus (dort geht es ums Fortsetzen, nicht um Neuheit) — und ein frisch eingestellter
    /// Film mit Fortschritt trägt sehr wohl ein Datum, ließe sich also nicht an den Kartendaten
    /// unterscheiden. Default „nie" hält beide Bestands-Aufrufer unverändert.
    var showsNewBadge: (HomeCard) -> Bool = { _ in false }
    let onSelect: (HomeCard) -> Void
    @ViewBuilder let menu: (HomeCard) -> Menu

    /// CINÉ-Redesign (B-460 Hellmodus-Fix): warmer Neutral-Hintergrund statt System-Weiß/-Schwarz
    /// — reines Poster-Grid (ScrollView), Muster `CatalogGroupGridScreen`.
    @Environment(\.colorScheme) var colorScheme
    /// B-480: geteilter Loader/Drossel (app-weit); der Anzeige-Store wird pro Übersicht angelegt.
    @Environment(ArtworkLoaderProvider.self) private var artworkLoaderProvider
    @State var artworkStore: RailArtworkStore?
    /// B-972: Was eine Karte einmal gezeigt hat, bleibt stehen, solange die Übersicht offen ist.
    @State var cardFaces = CardFaceHolds()
    #if !os(tvOS)
    /// B-898 R7d: gemessene Fensterbreite; Rand und Titel rechnen nach ihr, nie nach der Size Class.
    @State private var windowWidth: CGFloat = 0
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    #if os(tvOS)
    /// B-588/B-569: Der Leerzustand braucht auf tvOS ein fokussierbares Element — sonst hat ein
    /// gepushtes Ziel keinen Anker und die Menü-Taste greift am Stack vorbei.
    @Environment(\.dismiss) var dismiss
    #endif

    var body: some View {
        Group {
            if cards.isEmpty {
                emptyState
            } else {
                #if os(tvOS)
                tvGrid
                #else
                grid
                #endif
            }
        }
        // B-898 R7e: Rand 80 ab Fensterkante (Begründung am Modifier).
        .tvCanvasEdges()
        // CINÉ-Redesign (B-460 Hellmodus-Fix): siehe `colorScheme`-Doku oben.
        .background(DesignTokens.background(for: colorScheme))
        // Auf tvOS trägt `TVPosterGridChrome` den EINEN sichtbaren Titel
        // — der native daneben wäre ein zweiter. Muster `CatalogGroupGridScreen`, das ihn aus
        // demselben Grund leert. Im Leerzustand gibt es keine Kopfzeile, dort bleibt er.
        #if os(tvOS)
        .navigationTitle(cards.isEmpty ? title : "")
        .inlineNavigationTitle()
        #else
        // B-898 R7d: Titel als erste Zeile des Inhalts (Bauart B), die Leiste trägt nur den Zurück-Pfeil. Der Name
        // bleibt als Seitenname für VoiceOver und das Rücksprung-Menü gesetzt (`hidesNavigationBarTitle`).
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .leinwandPageBar(verbatim: title)
        #endif
        // B-480: Anzeige-Store einmalig anlegen (Muster `CatalogGroupGridScreen`) — teilt den
        // app-weiten Loader/Drossel über `ArtworkLoaderProvider`.
        .task {
            if artworkStore == nil {
                artworkStore = artworkLoaderProvider.sharedArtworkStore
            }
        }
        .holdsCardFaces(cards, in: cardFaces, store: artworkLoaderProvider.sharedArtworkStore)
    }

    #if !os(tvOS)
    private var grid: some View {
        // B-898 R2: Poster-Raster am Raster der Fensterbreite (Plan 4.2), dieselbe Rechnung wie
        // die Kategorie-Raster und die Favoriten.
        GeometryReader { proxy in
            let layout = CatalogGroupGridScreen.gridLayout(for: proxy.size.width)
            let size = CatalogGroupGridScreen.cardSize(for: proxy.size.width)
            ScrollView {
                VStack(spacing: 0) {
                    LeinwandPageTitle(
                        Text(verbatim: title),
                        metrics: PageTitleMetrics(windowWidth: proxy.size.width, kind: .pushed)
                    )
                    LazyVGrid(columns: layout.gridItems, spacing: layout.spacing) {
                        ForEach(cards) { card in
                            ContentPosterCard(
                                item: displayItem(for: card), width: size.width, height: size.height,
                                showMeta: true,
                                showsNewBadge: showsNewBadge(card),
                                onSelect: {
                                    onSelect(card)
                                },
                                onPosterUnavailable: { markPosterUnavailable($0, kind: $1, for: card) }
                            )
                            .contextMenu { menu(card) }
                            // B-480: On-Demand-Poster pro sichtbarer Karte. Store-Identität als Task-ID —
                            // initial sichtbare Zellen können VOR der Store-Erzeugung rendern; der Task
                            // feuert erneut, sobald der Store da ist (Muster `CatalogGroupGridScreen`).
                            .task(id: cardFaces.loadIdentity(for: card, store: artworkStore)) {
                                await loadPoster(for: card)
                            }
                        }
                    }
                    .padding(.horizontal, layout.edgePadding)
                    // Den Abstand zum Raster trägt der Unterabstand der Titelzeile.
                    .padding(.bottom, Spacing.s24)
                }
            }
        }
    }
    #endif

    /// Die Karte mit ihrem festgehaltenen Plakat (B-972); Fortschritt, Titel und Verlauf bleiben die der fertigen Karte.
    func displayItem(for card: HomeCard) -> CatalogItem { cardFaces.item(card.item, id: card.id) }

    /// Schlägt das Plakat der sichtbaren Karte nach (B-480). Live-Karten und Kanäle ohne Suchtitel haben keine Identität.
    func loadPoster(for card: HomeCard) async {
        guard let artworkStore else { return }
        await cardFaces.load(card, store: artworkStore)
    }

    func markPosterUnavailable(_ urlString: String, kind: PosterFailureKind, for card: HomeCard) {
        guard let artworkStore else { return }
        cardFaces.posterFailed(urlString, kind: kind, for: card, store: artworkStore)
    }

    @ViewBuilder
    private var emptyState: some View {
        #if os(tvOS)
        // B-569-Lehre: `ContentUnavailableView` ist nicht fokussierbar. Wer die letzte Karte per
        // Kontextmenü entfernt, während die Übersicht offen ist, säße sonst in einer Sackgasse.
        // raster-ausnahme: Apple-TV-Leerzustand der Übersicht bleibt bis R7 unverändert
        VStack(spacing: 28) {
            ContentUnavailableView {
                Label("Nichts hier", systemImage: "square.stack")
            } description: {
                Text("Hier erscheinen deine Titel, sobald es welche gibt.")
            }
            Button { dismiss() } label: {
                // raster-ausnahme: Apple-TV-Knopf, Maße bleiben bis R7
                Text("Zurück zum Start")
                    // raster-ausnahme: Apple-TV-Knopf, Maße bleiben bis R7
                    .font(.system(size: 26, weight: .semibold))
                    // raster-ausnahme: Apple-TV-Knopf, Maße bleiben bis R7
                    .padding(.horizontal, 32)
                    // raster-ausnahme: Apple-TV-Knopf, Maße bleiben bis R7
                    .padding(.vertical, 14)
                    .iptvGlass(.clear, in: .capsule)
            }
            .buttonStyle(.iptvTvFocusCapsule)
        }
        #else
        // Lade-, Leer- und Rasterzustand zeigen denselben Titel an derselben Stelle (Plan 4, Zustände).
        CategoryTitledState(
            verbatimTitle: title,
            windowWidth: GridMetrics.resolvedWindowWidth(
                measured: windowWidth, isRegularSizeClass: horizontalSizeClass == .regular
            )
        ) {
            ContentUnavailableView {
                Label("Nichts hier", systemImage: "square.stack")
            } description: {
                Text("Hier erscheinen deine Titel, sobald es welche gibt.")
            }
        }
        #endif
    }
}

/// Primärer Knopf der Leerzustände: auf iPhone und iPad der flache Amber-Knopf der Leinwand-Sprache
/// (B-898 R3), auf dem Apple TV bis R4/R7 unverändert der System-Stil.
private extension View {
    @ViewBuilder
    func leinwandPrimaryActionStyle() -> some View {
        #if os(tvOS)
        buttonStyle(.borderedProminent)
        #else
        buttonStyle(.leinwandPrimary)
        #endif
    }
}

extension HomeRailOverviewScreen where Menu == EmptyView {
    /// Bequemer Konstruktor für Übersichten ohne Kontextmenü (Favoriten) — Muster
    /// `ContentRailStrip`s `Menu == EmptyView`-Init.
    init(
        title: String,
        cards: [HomeCard],
        showsNewBadge: @escaping (HomeCard) -> Bool = { _ in false },
        onSelect: @escaping (HomeCard) -> Void
    ) {
        self.init(
            title: title, cards: cards, showsNewBadge: showsNewBadge,
            onSelect: onSelect, menu: { _ in EmptyView() }
        )
    }
}

// MARK: - Leerzustand und Anpassen-Knopf der Startseite
//
// Aus `HomeScreen.swift` hierher ausgelagert (B-786 Teil 2): Der Struct-Body dort riss den
// SwiftLint-`type_body_length`-Cap. Reine strukturelle Aufteilung, keine Verhaltensänderung.
// Die Mitglieder sind ohnehin nicht `private` — `HomeScreen+TVLayout.swift` liest den
// Leerzustand ebenfalls (SE-0169-Hinweis wie andernorts).

extension HomeContent {
    /// Zwei Leer-Fälle: eine reine LIVE-Playlist hat legitim keine Rails —
    /// „aktualisiere die Quelle" wäre dort falsch (der Katalog IST geladen); stattdessen der
    /// ehrliche Weg: Favoriten markieren bzw. schauen, der Start füllt sich darüber.
    ///
    /// Nicht `private` (B-533 ①, SE-0169-Hinweis wie andernorts in dieser Datei): `tvContentStack`
    /// (`HomeScreen+TVLayout.swift`, eigene Datei) zeigt denselben Leerzustand.
    @ViewBuilder
    var catalogEmptyState: some View {
        // B-797: `discoverSections` beantwortet die Frage, die die
        // Sichtbarkeits-Ebene nicht beantworten kann — ein eingeschalteter Entdecken-Schalter
        // heißt nicht, dass die Reihe etwas zeigt. Ohne diesen Wert verlöre genau der Nutzer den
        // richtigen Hinweis, der alle älteren Bereiche abgeschaltet und nie eine Kategorie
        // gewählt hat. An dieser Stelle ist die Liste ohnehin leer (sonst gäbe es Reihen und
        // keinen Leerzustand); sie wird trotzdem gelesen statt als `true` angenommen, damit die
        // Zusage am Datenfluss hängt und nicht an einer Annahme über den Aufrufort.
        if HomeSectionVisibility.allHidden(discoverProducedNothing: discoverSections.isEmpty) {
            // B-786 Teil 2: Dritter Leerfall. „Aktualisiere eine Quelle" wäre hier eine Lüge —
            // der Katalog ist da, er wurde nur ausgeblendet. Der falsche Text schickte jemanden
            // auf die falsche Suche. Der Weg zurück steht direkt darunter als Knopf.
            ContentUnavailableView {
                Label("Alle Bereiche ausgeblendet", systemImage: "square.dashed")
            } description: {
                Text("Du hast alle Bereiche der Startseite ausgeblendet. Über „Startseite anpassen“ holst du sie zurück.")
            }
            .padding(.top, Spacing.s80)
        } else if hasLiveContent && ContentSectionVisibility.isVisible(.liveTV) {
            ContentUnavailableView {
                Label("Noch nichts für den Start", systemImage: "sparkles.tv")
            } description: {
                Text("Deine Live-Sender findest du im Live-TV-Tab. Markiere Favoriten, dann erscheinen sie hier.")
            } actions: {
                Button {
                    router.selectedTab = .liveTV
                } label: {
                    Text("Zu Live-TV")
                }
                .leinwandPrimaryActionStyle()
            }
            .padding(.top, Spacing.s80)
        } else {
            ContentUnavailableView {
                Label("Noch keine Inhalte", systemImage: "film.stack")
            } description: {
                Text("Aktualisiere eine Quelle, um Filme, Serien und Kanäle zu laden.")
            }
            .padding(.top, Spacing.s80)
        }
    }

    var emptyState: some View {
        ContentUnavailableView {
            Label("Keine Quellen", systemImage: "tray")
        } description: {
            Text("Füge eine M3U-Playlist oder einen Xtream-Zugang hinzu, um loszulegen.")
        } actions: {
            HomeAddSourceButton()
        }
    }
}

/// **„Quelle hinzufügen" auf der leeren Startseite** (B-884, DES-0002; Nutzerentscheid 2026-11-12).
///
/// iPhone/iPad: Das vorhandene Quellen-Formular (`SourceEditView(mode: .add)`, keine Kopie) öffnet
/// als Blatt über der Startseite. Kein Tab-Wechsel, „Mehr" bleibt unberührt. Nach dem Sichern
/// schließt das Formular sich selbst (`dismiss()` in `SourceEditView+Actions`) und startet den
/// Import — derselbe Code wie im Einstellungsweg.
///
/// tvOS: unverändert der Router-Weg (B-737, `AppRouter.openAddSource()` → Einstellungen-Tab →
/// `TVSettingsSplitView`). Sheets sind für dieses Formular auf tvOS strukturell ungeeignet
/// (siehe `SourceEditView`-Doku).
///
/// Eigene View statt Methode auf `HomeContent`, damit der Blatt-Zustand hier lebt (Muster
/// `HomeCustomizeButton`).
struct HomeAddSourceButton: View {
    @Environment(AppRouter.self) private var router
    #if !os(tvOS)
    @State private var isShowingSheet = false
    #endif

    var body: some View {
        Button {
            #if os(tvOS)
            router.openAddSource()
            #else
            isShowingSheet = true
            #endif
        } label: {
            Text("Quelle hinzufügen")
        }
        .leinwandPrimaryActionStyle()
        #if !os(tvOS)
        .sheet(isPresented: $isShowingSheet) {
            AddSourceSheet()
        }
        #endif
    }
}

#if !os(tvOS)
/// Blatt-Hülle um das Anlege-Formular: eigener `NavigationStack` für Titel und Toolbar
/// (Schließen hier, „Sichern" im Formular). Abbrechen schließt ohne Seiteneffekt — das Formular
/// schreibt erst beim Sichern (`AddSourceService.addSource`: Keychain-Eintrag und Quelle gemeinsam).
private struct AddSourceSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            // B-906 PR A (Q2): Das Blatt der leeren Startseite liegt außerhalb der Einstellungen und
            // trägt sein eigenes Tor; das Formular entsteht erst hinter dem offenen Tor.
            ParentalSensitiveGateView(area: .sourceManagement, host: .presentation) {
                SourceEditView(mode: .add)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // System-Schließknopf („×", VoiceOver „Schließen") wie die übrigen Blätter
                    // der App; ein Textknopf „Abbrechen" kürzte den Titel auf dem iPhone.
                    Button(role: .close) { dismiss() }
                }
            }
        }
    }
}
#endif

/// **„Startseite anpassen"** — der Weg zu den Bereichs-Schaltern (B-786 Teil 2).
///
/// **Warum auf der Startseite und nicht in den Einstellungen** (Nutzerentscheid 2026-09-05): Die
/// Einstellung liegt dort, wo sie wirkt. Und sie löst nebenbei ein Problem, das eine Schalterliste
/// in den Einstellungen gehabt hätte: Wer alle Bereiche ausblendet, sieht eine leere Startseite —
/// der Weg zurück muss genau dann sichtbar bleiben. Ein Knopf am Ende der Seite ist es.
///
/// Eigene View statt Methode auf `HomeContent`: Sie hält ihren Blatt-Zustand selbst, damit der
/// ohnehin randvolle `HomeContent`-Body nicht noch eine `@State`-Zeile bekommt.
struct HomeCustomizeButton: View {
    let horizontalInset: CGFloat
    /// Der Blatt-Zustand gehört der Startseite (B-979 PR 3): Sie sieht das offene Blatt als fremdes Ziel und beendet beim
    /// Öffnen einen laufenden Serien-Auftrag der Bühne.
    @Binding var isShowingSheet: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button {
            isShowingSheet = true
        } label: {
            Label("Startseite anpassen", systemImage: "slider.horizontal.3")
                .font(TextRole.description.font.weight(.semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, Spacing.s12)
                .frame(minHeight: ControlMetrics.phone.minTarget.height)
                .background(
                    DesignTokens.elevatedBackground(for: colorScheme),
                    in: RoundedRectangle(cornerRadius: Radius.current.card, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        .padding(.horizontal, horizontalInset)
        .padding(.top, Spacing.s24)
        .accessibilityHint(Text("Legt fest, welche Bereiche die Startseite zeigt."))
        .sheet(isPresented: $isShowingSheet) {
            HomeSectionVisibilitySheet()
        }
    }
}

/// **Das Blatt „Startseite anpassen"** (B-786 Teil 2, um Entdecken erweitert in B-797).
///
/// Ein Schalter je `HomeSection`, in der Reihenfolge von `allCases` — die entspricht der Folge auf
/// der Startseite. Seit B-797 sind die beiden Entdecken-Reihen dabei; der Fußtext sagt weiterhin,
/// wo ihre Kategorien liegen, denn ein eingeschalteter Schalter erzeugt keinen Inhalt.
///
/// **Alles ausschalten ist erlaubt** (Nutzerentscheid 2026-09-05). Die Startseite zeigt dann einen
/// eigenen, ehrlichen Hinweis — und den Knopf, über den man hier wieder herkommt.
struct HomeSectionVisibilitySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    /// Macht die Schalter reaktiv: Der Speicher ist die einzige Wahrheit, die Anzeige wird bei
    /// jeder Änderung daraus abgeleitet (dieselbe Bauform wie die Kategorienauswahl, B-786).
    @AppStorage(HomeSectionVisibility.revisionKey) private var revision = 0
    /// B-877: Zeilen, deren Art ausgeblendet ist, erscheinen abgeblendet.
    @AppStorage(ContentSectionVisibility.revisionKey) private var contentRevision = 0
    /// B-902 PR 6: Die Trend-Zeilen gehören ab Werk dazu (TMDB ist an, kein Opt-in mehr).
    private var offeredSections: [HomeSection] { HomeSectionLabel.offeredSections }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(offeredSections, id: \.self) { section in
                        row(for: section)
                    }
                    .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
                } footer: {
                    // B-797: Der Schalter erlaubt eine Reihe, er füllt sie nicht. Wer „Filme
                    // entdecken" einschaltet und trotzdem keine Reihe sieht, hat bei seiner
                    // Quelle keine Kategorie gewählt — genau das sagt dieser Satz.
                    //
                    // **Ein einzelner Literal, keine `+`-Verkettung wie bisher.** Eine Verkettung
                    // hat den Typ `String` und wählt damit `Text(_: some StringProtocol)` — die
                    // Überladung ohne Lokalisierung. Der alte Fußtext stand deshalb in beiden
                    // Sprachtabellen, ohne je aus ihnen gelesen zu werden.
                    // swiftlint:disable:next line_length
                    Text("Die Reihen „Filme entdecken\" und „Serien entdecken\" zeigen die Kategorien, die du in den Einstellungen bei der Quelle wählst. Ohne gewählte Kategorie bleiben sie leer, auch wenn sie hier eingeschaltet sind.")
                }
            }
            .leinwandFormBackground(colorScheme)
            .background(DesignTokens.background(for: colorScheme))
            .navigationTitle("Startseite anpassen")
            .inlineNavigationTitle()
            .navigationBarNeverMinimizes()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
                #if os(iOS)
                .duoVisibilityPriority(.high)
                #endif
            }
        }
    }

    private func row(for section: HomeSection) -> some View {
        // `revision` im Body lesen macht die Ableitung reaktiv (siehe oben).
        _ = revision
        _ = contentRevision
        return Group {
            if HomeSectionLabel.isHiddenByContentSection(section) {
                // B-877: Die Art ist ausgeblendet — der Schalter wäre wirkungslos. Zustand und Grund
                // stehen als Text da, nicht nur als Abdunklung.
                Toggle(isOn: .constant(false)) {
                    VStack(alignment: .leading, spacing: Spacing.s4) {
                        Text(HomeSectionLabel.title(for: section))
                        Text(HomeSectionLabel.hiddenByContentSectionHint)
                            .font(.footnote)
                            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    }
                }
                .disabled(true)
                .opacity(0.55)
            } else {
                editableRow(for: section)
            }
        }
    }

    private func editableRow(for section: HomeSection) -> some View {
        let binding = Binding(
            get: { HomeSectionVisibility.isVisible(section) },
            set: { HomeSectionVisibility.setVisible($0, for: section) }
        )
        return Toggle(isOn: binding) {
            Text(HomeSectionLabel.title(for: section))
        }
        .tint(DesignTokens.accent(for: colorScheme))
    }
}

/// Die user-facing Namen der Bereiche — an einer Stelle, damit Blatt und Startseite dieselben
/// Wörter benutzen (die Reihen-Überschriften stehen in `makeHomeRails` und `makeTrendingRails`).
enum HomeSectionLabel {
    /// Die Bereiche, die das Blatt „Startseite anpassen" anbietet. Seit B-902 PR 6 alle: Die Trend-Zeilen
    /// hängen nicht mehr an einem Opt-in (TMDB ist ab Werk an); ihre gespeicherten Werte aus der Zeit
    /// der früheren Trend-Zeilen bleiben erhalten.
    static var offeredSections: [HomeSection] { HomeSection.allCases }

    static func title(for section: HomeSection) -> String {
        switch section {
        case .heroStage: String(localized: "Start-Bühne")
        case .continueWatching: String(localized: "Weiterschauen")
        case .favorites: String(localized: "Favoriten")
        // B-902 PR 6, vorläufig (F13: endgültig aus dem Redesign B-898). Zwei Reihen tragen nicht
        // dieselbe Überschrift — die Art steht dabei, damit Blatt, Reihen und VoiceOver-Rotor sie
        // unterscheiden.
        case .trendingMovies: String(localized: "Diese Woche im Trend: Filme")
        case .trendingSeries: String(localized: "Diese Woche im Trend: Serien")
        // B-797: Wortgleich mit den Reihen-Überschriften auf der Startseite und mit den
        // Zeilen der Kategorienauswahl in den Einstellungen — dieselbe Sache, dieselben Wörter.
        case .discoverMovies: String(localized: "Filme entdecken")
        case .discoverSeries: String(localized: "Serien entdecken")
        }
    }
}
