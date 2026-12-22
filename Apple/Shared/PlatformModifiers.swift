import SwiftUI
import IPTVDesignSystem

extension View {
    /// B-898 R7e: Die Apple-TV-Kataloge und -Raster rechnen ihren Rand 80 (`GridMetrics`) von der **Fensterkante** aus.
    /// Ohne diesen Modifier legt tvOS den Inhalt zusätzlich in den Sicherheitsrand (80 je Seite), und der Rand
    /// stünde doppelt — erste Karte bei 160 statt 80, Karten 195 statt 208 breit (am Simulator gemessen). Der
    /// Inhalt wächst nur seitlich bis an die Fensterkante; oben und unten bleibt der Sicherheitsrand. Eine Stelle für
    /// alle Katalog- und Raster-Screens. Auf iOS und iPadOS wirkungslos.
    @ViewBuilder
    func tvCanvasEdges(isActive: Bool = true) -> some View {
        #if os(tvOS)
        // Ein Aufbau, nur der Wert wechselt (kein `if` um den Modifier): `isActive` ist für die Live-Favoriten-Liste
        // aus, die bis R8a ihren Rand aus dem Sicherheitsrand nimmt.
        self.ignoresSafeArea(.container, edges: isActive ? .horizontal : [])
        #else
        self
        #endif
    }

    /// B-898 R7e: Kopfzeile der Apple-TV-Kategorielisten als **erstes Element im selben Aufbau** statt als
    /// `safeAreaInset` in einer eigenen Ebene. Aus der Inset-Ebene war der Kopf mit der Fernbedienung nicht erreichbar
    /// (B-578: Wechsel zwischen Inset-Ebene und Scrollbereich ist auf tvOS nicht verlässlich steuerbar) — der Knopf
    /// „Ausgeblendete Kategorien verwalten" war eine Sackgasse. Der Kopf bildet eine eigene Fokus-Sektion über die ganze
    /// Breite: Von der Bühne oder der obersten Kategoriezeile führt „Hoch" in den Kopf, „Runter" zurück. Auf iOS und
    /// iPadOS wirkungslos.
    @ViewBuilder
    func tvTopHeader<Header: View>(isShown: Bool, @ViewBuilder _ header: () -> Header) -> some View {
        #if os(tvOS)
        VStack(spacing: 0) {
            if isShown {
                header().focusSection()
            }
            self
        }
        .background { TabBarScrollAnchor() }
        #else
        self
        #endif
    }

    @ViewBuilder
    func inlineNavigationTitle() -> some View {
        #if os(iOS)
        self.navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    /// B-916 (Nutzerentscheid 2026-11-25, löst A14 ab): Die Tab-Leiste klappt beim
    /// Runterscrollen auf die kleine Systemform zusammen und kommt beim Hochscrollen zurück —
    /// reines Systemverhalten am `TabView`. Wirkt nur auf dem iPhone; auf dem iPad schwebt die
    /// Leiste oben und das System klappt sie nicht ein. Auf tvOS bleibt der Helfer bewusst
    /// wirkungslos (Apple TV unverändert), obwohl das SDK den Modifier dort ebenfalls kennt.
    @ViewBuilder
    func tabBarMinimizesOnScroll() -> some View {
        #if os(iOS)
        self.tabBarMinimizeBehavior(.onScrollDown)
        #else
        self
        #endif
    }

    /// B-468: Der Start-Root zeichnet seine CINÉ-Kopfleiste selbst im Hero. Die native
    /// NavigationBar würde dort Titel/Toolbar doppeln und beim Sichtbarkeitswechsel die
    /// Scroll-Geometrie verändern (B-476). Nur iOS besitzt diese Chrome; tvOS bleibt no-op.
    @ViewBuilder
    func homeRootNavigationChrome() -> some View {
        #if os(iOS)
        self.toolbar(.hidden, for: .navigationBar)
        #else
        self
        #endif
    }

    /// **Seitenleiste der Listenseiten** (B-898 R7a, Plan 5.1, Bauart B „Seitentitel im Inhalt“): Die Leiste trägt
    /// weder Fläche noch Schleier noch Titel, nur Glasknöpfe. `navigationTitle` bleibt gesetzt (VoiceOver,
    /// Rücksprung-Menü), die Darstellung entfällt über `hidesNavigationBarTitle`; den sichtbaren Titel zeichnet
    /// `LeinwandPageTitle` als erste Zeile des Inhalts. Die Leistenfläche wird **ausdrücklich ausgeblendet**
    /// (`.hidden`, nicht `.automatic`: Fassung 2, Punkt 1). Der appweite Kantenschalter (`AppRootView`) bleibt.
    ///
    /// `showsTitle == false` setzt einen leeren Namen — für Zustände, in denen heute auch kein Titel steht.
    /// Ein Aufbau, keine `if`/`else`-Zweige um Leisten-Modifier (Lehre aus #755).
    @ViewBuilder
    func leinwandPageBar(_ title: LocalizedStringKey, showsTitle: Bool) -> some View {
        #if os(iOS)
        self
            .navigationTitle(showsTitle ? title : "")
            .inlineNavigationTitle()
            .hidesNavigationBarTitle()
            .toolbarBackground(.hidden, for: .navigationBar)
            .navigationBarNeverMinimizes()
        #else
        self
        #endif
    }

    /// Wie `leinwandPageBar(_:showsTitle:)`, für einen **Namen vom Anbieter** (Gruppenname eines Rasters): Der Name
    /// ist ein Wert, kein Übersetzungsschlüssel, und steht wörtlich als Seitenname für VoiceOver und das
    /// Rücksprung-Menü. Der Aufrufer setzt ihn ausschließlich innerhalb des Jugendschutz-Tors.
    @ViewBuilder
    func leinwandPageBar(verbatim title: String) -> some View {
        #if os(iOS)
        self
            .navigationTitle(title)
            .inlineNavigationTitle()
            .hidesNavigationBarTitle()
            .toolbarBackground(.hidden, for: .navigationBar)
            .navigationBarNeverMinimizes()
        #else
        self
        #endif
    }

    /// Eine Zeile einer `List` oder eines `Form` als **Titelzeile** (B-898 R7d): ohne eigene Einrückung, ohne Trenner,
    /// ohne Zeilenfläche. Die Einrückung trägt `LeinwandPageTitle` selbst (Randlinie nach Fensterbreite).
    @ViewBuilder
    func leinwandTitleRow() -> some View {
        #if os(iOS)
        self
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        #else
        self
        #endif
    }

    /// `listRowSeparator(_:)` ist auf tvOS nicht verfügbar (tvOS-Listen kennen keine
    /// Zeilentrenner) — auf iOS blendet dies den Trenner der Kopf-Zeile aus.
    @ViewBuilder
    func headerRowSeparatorHidden() -> some View {
        #if os(iOS)
        self.listRowSeparator(.hidden)
        #else
        self
        #endif
    }

    /// B-921: Die Navigationsleiste der Detailseiten zeichnet nie einen Titel — Zurück- und
    /// Favoriten-Knopf bleiben allein, der Titel kann so nicht über dem Abspielen-Knopf oder dem
    /// Text liegen. `toolbar(removing: .title)` (iOS 18+, Mindestversion hier 26) entfernt nur die
    /// Darstellung; der gesetzte `navigationTitle` bleibt dem System erhalten (VoiceOver,
    /// Rücksprung-Menü per langem Druck auf Zurück) und wird nicht durch `""` ersetzt. tvOS kennt
    /// die Leistenfläche nicht und bleibt unverändert.
    @ViewBuilder
    func hidesNavigationBarTitle() -> some View {
        #if os(iOS)
        self.toolbar(removing: .title)
        #else
        self
        #endif
    }

    /// **Navigationsleiste der Detailseiten** (B-898 R5a, Fassung 2 Punkt 3): Sie zeichnet weder Fläche noch
    /// Titel (B-921, `hidesNavigationBarTitle`). Die Vordergrundfarbe (Uhr, Zurück, Glasknöpfe) richtet sich
    /// nach dem Grund, der tatsächlich darunter liegt: `true` (dunkle Bühne unter der Leiste) → hell, `false` folgt sie
    /// dem Modus (gescrollter Boden). `nil` (Lade-/Fehlerzustand ohne Kopf) lässt
    /// die Standardleiste. **Der Modifier sitzt an der Seite**, nicht im `GeometryReader`: Die Statusleistenfarbe
    /// folgt `toolbarColorScheme` zuverlässig nur dort, wo auch `toolbarBackground` und der Titel gesetzt
    /// werden; der Kopf meldet seinen Zustand über `detailStageBars` (Fassung ohne Wert unten). Kein `backgroundExtensionEffect`
    /// (B-467/B-815).
    ///
    /// **Ein Aufbau, nur die Werte wechseln** (PR #755): Zwei `if`/`else`-Zweige hätten den ganzen
    /// Detailinhalt bei jeder Meldung neu erzeugt — der neue Teilbaum meldet über `onChange(initial:)` zurück, der
    /// alte beim Verschwinden; die Zweige lösten sich gegenseitig ab und setzten Scroll- und
    /// Bildzustand zurück. `.automatic` und `nil` entsprechen der Standardleiste.
    @ViewBuilder
    func detailNavigationBar(isOverImage: Bool?) -> some View {
        #if os(iOS)
        self
            .toolbarBackground(isOverImage == nil ? .automatic : .hidden, for: .navigationBar)
            .toolbarColorScheme(isOverImage == true ? .dark : nil, for: .navigationBar)
            .navigationBarNeverMinimizes()
        #else
        self
        #endif
    }

    /// Dieselbe Leiste, gesteuert von der Meldung des Detailkopfs (`detailStageBars`). Auf dem Apple TV wirkungslos.
    @ViewBuilder
    func detailNavigationBar() -> some View {
        #if os(iOS)
        modifier(DetailNavigationBarFollowingStage())
        #else
        self
        #endif
    }

    /// CINÉ-Redesign (B-460 Phase 7): warme Neutrale statt kaltem System-Listenhintergrund für
    /// `Form`/`List`-Screens — `scrollContentBackground(_:)` ist auf tvOS NICHT verfügbar
    /// (Compiler-Fehler „unavailable in tvOS", anders als der Deployment-Target vermuten lässt),
    /// deshalb iOS-only; tvOS behält seinen System-Listenhintergrund unverändert (kein Regress,
    /// nur kein zusätzlicher Warmton dort).
    ///
    /// ⚠️ Deckt **nur den Hintergrund der ScrollView** ab, **nicht die Zellen**. Eine `List` ohne
    /// `.listStyle`/`.listRowBackground` fällt auf `.insetGrouped` zurück, und jede Zelle zeichnet
    /// dann `secondarySystemGroupedBackground` = reines `#FFFFFF` mitten auf die warme Cremefläche
    /// (B-488/B-493). Zeilen brauchen deshalb zusätzlich `leinwandListRowBackground(_:)` — **innerhalb**
    /// der `List` an Zeile, `ForEach` oder `Section`, nicht hier außen.
    @ViewBuilder
    func leinwandFormBackground(_ colorScheme: ColorScheme) -> some View {
        #if os(iOS)
        self
            .scrollContentBackground(.hidden)
            .background(DesignTokens.background(for: colorScheme))
        #else
        self
        #endif
    }

    /// Warme CINÉ-Fläche für `List`-Zeilen (B-493 Fix b).
    ///
    /// **Muss INNERHALB der `List` angewendet werden** — an der Zeile, am `ForEach` oder an der
    /// `Section`. `listRowBackground` wirkt nur auf zeilenerzeugende Views; am `List` selbst
    /// angehängt läuft es ins Leere, weil der `List` keine Zeile ist.
    /// Genau deshalb ist das ein eigener Modifier statt eines Teils von `leinwandFormBackground`:
    /// Der äußere Modifier kann die Zeilen strukturell nicht erreichen.
    ///
    /// Zweck trotz Einzeiler: eine greppbare Stelle für die Zeilenfläche statt verstreuter
    /// `DesignTokens`-Aufrufe — und ein Name, der sagt, wo er hingehört.
    ///
    /// Nur für Karten und Formularzeilen. Randlose, lückenlose Listen unter einem angepinnten
    /// Titel gehören auf den Boden — `leinwandFloorListRowBackground(_:)` (B-798). Die 7 Punkte
    /// Abhebung aus B-493 lesen sich dort als Kante, nicht als Karte.
    ///
    /// tvOS behält seine System-Zeilen (kein Regress, nur kein zusätzlicher Warmton dort) —
    /// dieselbe Grenze wie bei `leinwandFormBackground`.
    @ViewBuilder
    func leinwandListRowBackground(_ colorScheme: ColorScheme) -> some View {
        #if os(iOS)
        self.listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
        #else
        self
        #endif
    }

    /// Bodenfläche für randlose `List`-Zeilen (B-798).
    ///
    /// Dieselbe Einbau-Regel wie `leinwandListRowBackground(_:)`: innerhalb der `List` an Zeile,
    /// `ForEach` oder `Section`. Der Unterschied ist die Fläche — hier der Screen-Boden, nicht
    /// die erhöhte Karte. Formulare und Karten bleiben bei `leinwandListRowBackground`.
    ///
    /// tvOS: no-op, wie der Geschwister-Modifier.
    @ViewBuilder
    func leinwandFloorListRowBackground(_ colorScheme: ColorScheme) -> some View {
        #if os(iOS)
        self.listRowBackground(DesignTokens.background(for: colorScheme))
        #else
        self
        #endif
    }

    /// B-515 (Gerätetest tvOS, Filme/Serien/Live/Suchen/Einstellungen): Vollflächiger CINÉ-
    /// Hintergrund für eine komplette Tab-Wurzel, plattformübergreifend (anders als
    /// `leinwandFormBackground` oben, das auf tvOS bewusst no-op bleibt, weil
    /// `scrollContentBackground` dort nicht verfügbar ist). Nur `HomeScreen` malt seinen
    /// Hintergrund bisher selbst vollflächig (`.background { DesignTokens.background(for:
    /// colorScheme).ignoresSafeArea() }`) — alle anderen Tab-Screens verlassen sich auf
    /// `leinwandFormBackground`/eigene `.background(...)`-Aufrufe OHNE `.ignoresSafeArea()`, was auf
    /// tvOS entweder gar nicht (iOS-only-Modifier) oder nicht randlos zeichnet. Dadurch scheint
    /// überall außer Start der rosa/blaue tvOS-26-System-Verlauf durch. Dieser Modifier wird
    /// deshalb an der `NavigationStack`-Wurzel jedes Tabs in `AppRootView` angehängt — EIN
    /// garantierter, vollflächiger Hintergrund hinter jedem Screen, unabhängig davon, was der
    /// jeweilige innere Screen zusätzlich malt (bestehende innere Hintergründe bleiben deshalb
    /// unangetastet, gleiche Farbe, keine Regression).
    @ViewBuilder
    func leinwandScreenBackground(_ colorScheme: ColorScheme) -> some View {
        self.background { DesignTokens.background(for: colorScheme).ignoresSafeArea() }
    }

    /// B-417: Settings-Formulare auf tvOS mit zentrierter, gedeckelter Inhaltsbreite — der
    /// Default streckt `Form`/`List` über die volle Fernsehbreite (randlos unsymmetrisch,
    /// Gerätetest 2026-07-09). 1100 pt ≈ tvOS-typische Panel-Breite auf der 1920er-Bühne;
    /// das äußere `maxWidth: .infinity` zentriert den gedeckelten Inhalt symmetrisch.
    /// iOS unverändert (dort begrenzen Gerätebreite + Insets bereits).
    @ViewBuilder
    func settingsContentWidth() -> some View {
        #if os(tvOS)
        self
            .frame(maxWidth: GridMetrics.tvSettingsFormMaxWidth)
            .frame(maxWidth: .infinity)
        #else
        self
        #endif
    }

    /// Fokus-Stil für ganze Karten und Zeilen: tvOS zeichnet ihn über `IPTVTvFocusButtonStyle`
    /// selbst (weisse Flaeche, weisser Rand, Schatten, leichter Lift), iOS bleibt bei `.plain`
    /// (dort gibt es kein Fokus-System).
    ///
    /// **B-754 (2026-08-31):** Der frühere Kommentar hier begründete die Wahl damit, dass
    /// `.buttonStyle(.plain)` auf tvOS den System-Fokusschein KOMPLETT unterdrücke. Auf tvOS 27
    /// stimmt das nicht mehr (`.plain` legt dort umgekehrt eine weisse Platte hinter den Knopf).
    /// Der tvOS-Zweig hier geht ohnehin nicht über `.borderless`, wie der alte Text behauptete,
    /// sondern über den eigenen Stil — die Wahl bleibt damit unabhängig davon, was das System
    /// je Version an Chrome mitbringt.
    @ViewBuilder
    func leinwandFocusableButtonStyle() -> some View {
        #if os(tvOS)
        self.buttonStyle(.iptvTvFocus)
        #else
        self.buttonStyle(.plain)
        #endif
    }

    /// B-575 (Gerätetest tvOS): Variante für Kapsel-Knöpfe. `leinwandFocusableButtonStyle()` zeichnet den
    /// Fokus-Umriss als Rechteck — um eine Pille lag dadurch ein eckiger Rahmen (Onboarding-CTA auf
    /// der Apple TV). iOS verhält sich identisch zur Rechteck-Variante, dort gibt es keinen Fokus.
    @ViewBuilder
    func leinwandFocusableCapsuleButtonStyle() -> some View {
        #if os(tvOS)
        self.buttonStyle(.iptvTvFocusCapsule)
        #else
        self.buttonStyle(.plain)
        #endif
    }

    /// B-516 (Gerätetest tvOS): Zeilen im Einstellungen-`Form` sitzen zu eng — der Fokus-Schein
    /// hat kaum Raum und Karten kleben aneinander. Moderater zusätzlicher vertikaler Innen-Abstand
    /// AM ZEILENINHALT statt über `listRowInsets`: die Zeilen liegen bereits unter dem
    /// horizontalen `contentMargins`-Inset aus `SettingsView`, ein eigener `listRowInsets`-Wert
    /// müsste diesen Wert duplizieren und könnte ihn versehentlich überschreiben. iOS bleibt
    /// unverändert (dort passt der Standardabstand, kein Regress im Gerätetest).
    @ViewBuilder
    func leinwandTVRowBreathingRoom() -> some View {
        #if os(tvOS)
        self.padding(.vertical, Spacing.s8)
        #else
        self
        #endif
    }
}

/// B-960: Seitlicher Rasterrand für `Form`/`List`, gemessen ab dem **sicheren** Rand. Ein nacktes
/// `contentMargins(.horizontal, …)` ersetzt die Standardränder der Liste, die den Sicherheitsrand
/// mitbringen — auf dem iPhone Duo (senkrechte Tab-Leiste) und am quer gehaltenen iPhone liefen die
/// Karten dadurch unter die Leiste und wurden dort hart abgeschnitten. Hier gilt dieselbe Randlinie wie
/// auf Start (B-898 R3): Sicherheitsrand + Rasterrand, je Kante für sich (die Ränder sind asymmetrisch).
private struct SafeScrollContentMargins: ViewModifier {
    let margin: CGFloat
    @State private var safeInsets = EdgeInsets()

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .contentMargins(.leading, margin + safeInsets.leading, for: .scrollContent)
            .contentMargins(.trailing, margin + safeInsets.trailing, for: .scrollContent)
            .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { safeInsets = $0 }
        #else
        // tvOS: unverändert; die Overscan-Ränder des Fernsehers gehören nicht in diesen Rand.
        content.contentMargins(.horizontal, margin, for: .scrollContent)
        #endif
    }
}

extension View {
    /// Seitlicher Rasterrand einer `Form`/`List` ab dem sicheren Rand (B-960), Ersatz für
    /// `contentMargins(.horizontal, margin, for: .scrollContent)`.
    func leinwandScrollContentMargins(_ margin: CGFloat) -> some View {
        modifier(SafeScrollContentMargins(margin: margin))
    }
}

#if os(tvOS)
/// **Hält die Tab-Leiste auf den Kategorienseiten an ihrem Platz** (B-981).
///
/// Die Tab-Leiste des Apple TV folgt der Scrollfläche, die das System auf der sichtbaren Seite erkennt. In einer
/// geöffneten Kategorie scrollt sie damit aus dem Bild. Die Kategorienseiten selbst haben keine erkannte Scrollfläche,
/// weil ihre Liste unter einem festen Kopf liegt (`tvTopHeader`). Nach dem Zurückgehen hatte die Leiste deshalb keinen
/// neuen Bezug und blieb außerhalb des Bildschirms stehen, unsichtbar und mit „Hoch" nicht erreichbar.
///
/// Diese bildschirmfüllende, immer ganz oben stehende Scrollfläche hinter dem Inhalt ist der Bezug. Sie zeichnet nichts,
/// scrollt nicht, ist kein Fokusziel und für VoiceOver unsichtbar.
private struct TabBarScrollAnchor: View {
    var body: some View {
        ScrollView {
            Color.clear.frame(height: Spacing.hairlineTV)
        }
        .scrollDisabled(true)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .ignoresSafeArea()
    }
}
#endif

// MARK: - Zuverlässiger Neustart einer Aufgabe (B-984)

extension View {
    /// Wie `.task(id:)`, aber **jeder** Wechsel der Kennung startet die Aufgabe neu.
    ///
    /// SwiftUI führt `.task(id:)` und `.onChange(of:)` höchstens zweimal je Bild aus. Ab dem dritten Wechsel meldet es
    /// „action tried to update multiple times per frame“ und verwirft den Neustart **endgültig**: Der neue Wert gilt als
    /// gesehen, ein weiteres Neuzeichnen holt nichts nach (gemessen 2026-12-17, iOS 27.2: bei 3 bis 10 Wechseln im selben
    /// Bild 149 bis 158 von 160 verloren). Für eine Aufgabe, die den angezeigten Stand baut, heißt das: Er bleibt veraltet,
    /// bis sich die Kennung zufällig noch einmal ändert.
    ///
    /// Hier bekommt jede Kennung eine eigene Ansichts-Identität im Hintergrund. Ihr Erscheinen gibt das Startsignal und
    /// unterliegt der Grenze nicht; der neue Lauf bricht den alten ab. Die Aufgabe endet wie bei `.task(id:)` auch dann,
    /// wenn die ganze Ansicht verschwindet, und startet beim Wiedererscheinen neu.
    ///
    /// **Der Lauf gehört dem Modifier, nicht dem Hintergrund (B-991).** Wechselt der Inhalt seinen Zweig
    /// (`if isLoading … else …`), bekommt auch der Hintergrund eine neue Identität und signalisiert erneut. Für dieselbe
    /// Kennung ist das kein Neustart. Bis dahin startete die Aufgabe dabei neu; schaltete sie den Zweig selbst um, lief sie
    /// endlos (die Senderliste auf dem Apple TV lud rund 25-mal je Sekunde).
    ///
    /// **Wann der alte Lauf seinen Abbruch sieht, legt SwiftUI fest, nicht dieser Modifier.** Verbindlich ist deshalb die
    /// Marke `RestartingTaskRun.current`: Sie wird ungültig, sobald die Ansicht eine neue Kennung gezeichnet hat, also
    /// spätestens bevor der Nachfolger startet. Wer schreibt, prüft sie (`RestartingTaskRun.isCurrentRun`).
    ///
    /// `priority` wie bei `.task(id:priority:)`, mit derselben Vorgabe.
    func restartingTask<ID: Equatable>(
        id: ID, priority: TaskPriority = .userInitiated, _ action: @escaping @MainActor () async -> Void
    ) -> some View {
        modifier(RestartingTaskModifier(id: id, priority: priority, action: action))
    }
}

/// Die Marke eines Laufs von `restartingTask(id:)`, für alles, was der Lauf aufruft, als Task-Local erreichbar.
@MainActor
final class RestartingTaskRun {
    @TaskLocal static var current: RestartingTaskRun?

    private let clock: RestartingTaskClock
    private let generation: Int

    fileprivate init(clock: RestartingTaskClock, generation: Int) {
        self.clock = clock
        self.generation = generation
    }

    /// Gilt die Kennung, unter der dieser Lauf gestartet wurde, noch?
    var isCurrent: Bool { clock.generation == generation }

    /// Darf der laufende Code noch schreiben? `true` außerhalb eines solchen Laufs, damit andere Aufrufer unverändert bleiben.
    static var isCurrentRun: Bool { current?.isCurrent ?? true }
}

/// Zählt die Läufe einer Ansicht; jeder neue macht die Marken älterer Läufe ungültig.
@MainActor
private final class RestartingTaskClock {
    var generation = 0
}

private struct RestartingTaskModifier<ID: Equatable>: ViewModifier {
    let id: ID
    let priority: TaskPriority
    let action: @MainActor () async -> Void
    @State private var tracker = KeyTracker<ID>()
    @State private var runner = RestartingTaskRunner()

    func body(content: Content) -> some View {
        let generation = tracker.generation(for: id, drawingOn: runner)
        content
            .background {
                Color.clear
                    .frame(width: 0, height: 0)
                    .accessibilityHidden(true)
                    .onAppear { runner.start(generation, priority: priority, action: action) }
                    .id(generation)
                    // Ein animierter Wechsel hielte die alte Ansicht bis zum Ende der Animation am Leben.
                    .transition(.identity)
                    .transaction { $0.animation = nil }
            }
            .onDisappear { runner.stop() }
    }
}

/// Hält den einen Lauf einer Ansicht. Zwei Zähler: `drawn` ist die zuletzt **gezeichnete** Kennung und entscheidet, welches
/// Startsignal gilt; `clock` zählt die **Marken** und entscheidet, welcher Lauf noch schreiben darf.
@MainActor
final class RestartingTaskRunner {
    private let clock = RestartingTaskClock()
    private var task: Task<Void, Never>?
    private var drawn = 0
    /// Die Kennung, für die seit dem letzten Erscheinen der Ansicht schon gestartet wurde.
    private var started: Int?

    deinit { task?.cancel() }

    /// Eine neu gezeichnete Kennung überholt den laufenden Lauf sofort, noch vor dem Start des Nachfolgers.
    func draw() -> Int {
        clock.generation &+= 1
        drawn &+= 1
        return drawn
    }

    /// Das Startsignal der Kennung `key`. Ein verspätetes Signal einer überholten Kennung und ein wiederholtes derselben ändern
    /// nichts: Geprüft wird vor jeder Wirkung, sonst bräche das Signal den gültigen Lauf ab.
    func start(_ key: Int, priority: TaskPriority, action: @escaping @MainActor () async -> Void) {
        guard key == drawn, started != key else { return }
        started = key
        task?.cancel()
        clock.generation &+= 1
        let run = RestartingTaskRun(clock: clock, generation: clock.generation)
        // Sofort bis zur ersten Unterbrechung, wie `.task`: Ein später eingereihter Lauf läse schon den Stand der nächsten Kennung.
        task = Task.immediate(priority: priority) {
            guard run.isCurrent, !Task.isCancelled else { return }
            await RestartingTaskRun.$current.withValue(run) { await action() }
        }
    }

    /// Die Ansicht ist weg. Erst die Marke, dann der Abbruch: Ein Lauf, der nicht auf den Abbruch reagiert, darf nicht mehr
    /// schreiben, auch nicht nach dem Wiedererscheinen mit derselben Kennung.
    func stop() {
        clock.generation &+= 1
        started = nil
        task?.cancel()
        task = nil
    }
}

/// Vergleicht die Kennung, damit sie nur `Equatable` sein muss (`.id(_:)` verlangt `Hashable`).
private final class KeyTracker<ID: Equatable> {
    private var current: ID?
    private var generation = 0

    @MainActor func generation(for id: ID, drawingOn runner: RestartingTaskRunner) -> Int {
        if current != id {
            current = id
            generation = runner.draw()
        }
        return generation
    }
}
