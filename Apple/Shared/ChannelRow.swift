import SwiftUI
import IPTVModels
import IPTVSync
import IPTVEPG
import IPTVDesignSystem
import IPTVPresentation

/// Eigene Datei (aus `SourceChannelListView.swift` herausgezogen, B-410 Teil 2 — Muster
/// `NowNextViewStore.swift`/B-Profile Task 4): rein organisatorisch, um die Kanal-Listen-Datei
/// unter 400 Zeilen zu halten (SwiftLint `file_length`), kein Verhaltensunterschied.

/// Protokoll für die von `ChannelRow` gelesenen Anzeige-Felder (B-410 Teil 2): `ChannelRow` wird
/// generisch, damit sowohl `CachedChannel`-`@Query`-Treffer (Favoriten-Sektion, Bestand) als auch
/// `CachedChannelSnapshot`-Fenster (`ChannelGroupScreen`, paginiert) dieselbe Zeilen-Darstellung
/// nutzen können, ohne den View-Code zu duplizieren.
/// Maße der Logo-Kachel (B-900, Nutzerentscheid 2026-11-18): **88 × 60 pt** statt der bisherigen
/// 60 × 60 (B-787). Testanbieter A liefert die meisten Logos flach (Median 2,4 : 1); im quadratischen Feld
/// erschienen sie als 44 × 18-pt-Streifen. Ab Bedienungshilfe-Textgrößen fällt die Kachel auf
/// 60 × 60 zurück, damit der größere Text Platz behält. Kachelton, Initialen und Hochrechnungs-Deckel
/// liegen in `ChannelLogoView` (Paket `IPTVDesignSystem`).
///
/// (Der frühere Satz hier, die erhöhte Kachel gebe weißen Logos im Hellmodus Kontrast, traf nicht
/// zu — `#fff7e6` ist fast weiß. Das löst seit B-900 der Kachelton.)
///
/// **Eigener Typ statt `static let` in `ChannelRow`:** Die Zeile ist generisch
/// (`ChannelRow<Channel: ChannelRowDisplayable>`), und Swift erlaubt in generischen Typen keine
/// gespeicherten statischen Eigenschaften.
enum ChannelRowLogoMetrics {
    /// Messmarken (nur Debug, `designMeasured`): Logofeld und Textspalte der Zeile für den Hosted-Test.
    static let logoMeasureID = "channel-row-logo"
    static let textMeasureID = "channel-row-text"
    /// Messmarke des roten Punkts (N2): Er erscheint nur an Live-Sendern.
    static let liveDotMeasureID = "channel-row-live-dot"

    /// Logofeld für Textgröße und Fensterbreite — die eine Quelle für Logo, Textspalte und Trennlinie.
    static func slot(for dynamicTypeSize: DynamicTypeSize, fieldClass: LogoFieldClass) -> ChannelLogoSlot {
        LogoFieldMetrics.slot(
            role: dynamicTypeSize.isAccessibilitySize ? .rowAccessibility : .row, class: fieldClass
        )
    }

    /// Abstand zwischen Logofeld und Textspalte (R8a-2, Plan 6.2: 16, Apple TV 32). **Dieselbe Zahl trägt die
    /// Trennlinie** (`channelRowSeparator`): Sie beginnt genau dort, wo der Text beginnt.
    static func logoToText(fieldClass: LogoFieldClass) -> CGFloat {
        ChannelRowMetrics(fieldClass: fieldClass).logoToText
    }

    /// Einrückung der Trennlinie: Logo plus Abstand.
    static func separatorLeadingInset(for dynamicTypeSize: DynamicTypeSize, fieldClass: LogoFieldClass) -> CGFloat {
        ChannelRowMetrics(fieldClass: fieldClass)
            .separatorLeadingInset(logoWidth: slot(for: dynamicTypeSize, fieldClass: fieldClass).width)
    }
}

protocol ChannelRowDisplayable {
    var name: String { get }
    var logoURL: String? { get }
    var tvgID: String? { get }
    /// B-707: Der Programmführer-Name der Playlist (`tvg-name`) — siehe `CachedChannel.epgName`.
    var epgName: String? { get }
    /// B-893 PR 2: EPG-Zeitversatz in Sekunden (`tvg-shift`) — siehe `CachedChannel.epgShiftSeconds`.
    var epgShiftSeconds: Int? { get }
    /// B-893 Teil 3: Radiosender — siehe `CachedChannel.isRadio`.
    var isRadio: Bool { get }
    /// Inhaltsart: Nur Live-Sender tragen Programmblock und roten Punkt; Film und Serie sind
    /// kompakte Zeilen ohne Programm — an einer Stelle entschieden, nicht von jedem Aufrufer.
    var kind: ChannelKind { get }
    /// B-904 PR 3: Quelle der Zeile — Teil der Anzeige-Identität (Favoriten und Suche können mehrere Quellen mischen).
    var sourceID: UUID? { get }
    /// B-904 PR 3: Logo-Schlüssel für das Senderlogo; nur Live-Sender mit Quelle tragen einen (siehe `ChannelEPGIconKey`).
    var epgIconKey: EPGIconKey? { get }
}

extension CachedChannel: ChannelRowDisplayable {}
extension CachedChannelSnapshot: ChannelRowDisplayable {}

/// Nicht mehr `private` (Task 6, Design-Finish): `LiveListScreen`/`ChannelGroupScreen` nutzen
/// diesen Baustein unverändert wieder (Design-Doc: „bestehende Zeilen-Bausteine") statt ihn zu
/// duplizieren. Generisch seit B-410 Teil 2 (siehe `ChannelRowDisplayable`).
struct ChannelRow<Channel: ChannelRowDisplayable>: View, @MainActor Equatable {
    let channel: Channel
    let nowNextStore: NowNextViewStore?
    /// Steuert den Stern-Indikator neben dem Namen — Quelle der Wahrheit ist der jeweilige
    /// Favoriten-`@Query`/-Set des Aufrufers (Regel 5-Hausregel).
    var isFavorite: Bool = false
    /// B-876 PR 8: Der Sender ist einzeln gesperrt, die Sitzung ist aber offen — Schloss am Logo und
    /// „gesperrt" für VoiceOver. Nie nur Farbe. In gesperrter Sitzung gibt es die Zeile gar nicht.
    var isLocked: Bool = false
    /// R8a-2 (N7): Der Layoutmodus der **Liste** (`ChannelRowLayoutMode`, eine Quelle der Zeilenhöhe). Im Programmblock
    /// reserviert die Zeile die volle Höhe (Name, Hauptzeile, Balken, „Danach“), auch wenn Jetzt/Gleich noch fehlt — sie
    /// springt nicht, wenn das Programm eintrifft. Kompakt nur für „Programm aus“ und Quellen nachweislich ohne
    /// Programmdaten; dort zeichnet die Zeile kein Programm. **Film und Serie sind unabhängig davon immer kompakt**
    /// (`effectiveMode`): Wer sie aufbaut, muss nichts übergeben.
    var layoutMode: ChannelRowLayoutMode = .programmeBlock
    /// `nil` für Serien-Zeilen: dort übernimmt der umschließende `NavigationLink` den Tap, die
    /// Zeile selbst ist dann nur das Label (kein zweiter, konkurrierender Tap-Handler).
    var onTap: (() -> Void)?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Vom Bildschirm bereitgestellt (`logoFieldClass(windowWidth:)`), nie aus der Size Class.
    @Environment(\.logoFieldClass) private var logoFieldClass

    /// B-707: Derselbe Schlüssel wie beim Laden — sonst schreibt der eine Weg unter einer Kennung
    /// und der andere liest unter einer anderen. Ohne Kennung gab es hier bisher gar nichts.
    private var lookup: LiveProgrammeLayout.ChannelLookup? {
        LiveProgrammeLayout.channelLookup(
            tvgID: channel.tvgID, name: channel.name, epgName: channel.epgName,
            shiftSeconds: channel.epgShiftSeconds
        )
    }

    private var nowNext: NowNext? {
        guard let lookup else { return nil }
        return nowNextStore?.entry(for: lookup)
    }

    /// Der Modus, nach dem **diese** Zeile baut: Film und Serie haben nie Programm, also immer kompakt.
    private var effectiveMode: ChannelRowLayoutMode {
        channel.kind == .live ? layoutMode : .compact
    }

    /// Das Programm, das die Zeile zeigt **und ansagt**: im kompakten Modus keines. So kann eintreffendes Programm die
    /// Höhe nicht ändern (sichtbar wie für VoiceOver aus derselben Quelle).
    private var shownNowNext: NowNext? {
        effectiveMode == .programmeBlock ? nowNext : nil
    }

    var body: some View {
        rowContent
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilityLabel)
            // An- und Abmelden liegen seit B-707 in EINEM geteilten Baustein: Er merkt
            // sich, unter welchem Schlüssel er angemeldet hat, und gleicht einen Wechsel aus —
            // eine Umbenennung beim Anbieter lässt die Zeile bestehen, ändert aber ihren
            // Schlüssel. Der Minuten-Tick lädt nur sichtbare Zeilen nach, deshalb muss die
            // Abmeldung sitzen: sonst liefe die Abfrage-Schleife für längst weggescrollte Sender
            // weiter.
            .nowNextRegistration(lookup, in: nowNextStore)
            .channelRowSeparator(colorScheme, dynamicTypeSize: dynamicTypeSize, fieldClass: logoFieldClass)
    }

    /// **Warum die Zeile vergleichbar ist** (B-732).
    ///
    /// Am Gerät gemessen: Wertete die Senderliste sich einmal aus, entstanden **alle 95 geladenen
    /// Zeilen** neu — SwiftUI meldete als Grund `@self changed`. Ursache ist die bei jedem
    /// Durchlauf frisch erzeugte `onTap`-Closure: Closures sind nicht vergleichbar, also galt die
    /// Zeile immer als verändert und konnte nie übersprungen werden.
    ///
    /// **Verglichen wird der Anzeige-Zustand**, nicht die Closure. Das ist genau dann korrekt,
    /// wenn eine als „gleich" behaltene alte Closure noch denselben Sender meint. Für alle fünf
    /// Aufrufstellen einzeln belegt (nicht pauschal angenommen):
    /// - `PhoneChannelListSheet`: Die Closure fängt `indexed.channel` UND `indexed.index`; die
    ///   `ForEach`-Kennung ist `"\(index)|\(channel.id)"`. Ein Platzwechsel erzeugt damit eine
    ///   neue Identität und eine frische Zeile — die alte Closure überlebt ihn nicht.
    /// - `SourceChannelListView`, `ChannelGroupScreen` (VOD/Serien-Zweig, `channelRow(for:)`),
    ///   `FavoritesScreen`: Die Closure kommt aus `routedChannelRow` und fängt ausschließlich den
    ///   Kanal bzw. den Snapshot selbst. Innerhalb einer `ForEach`-Identität ist das derselbe
    ///   Sender.
    /// - `ChannelGroupScreen.liveChannelRow(for:)` (B-787 PR 2, iOS/iPadOS-Live-Liste, definiert
    ///   in `ChannelGroupScreen+Loading.swift`): dieselbe Lage wie `PhoneChannelListSheet` — die
    ///   Closure fängt `channel` UND `indexed.index` (`selectChannel(channel, windowIndex:
    ///   indexed.index)`), und `ChannelGroupIndexedRow.id` ist ebenfalls
    ///   `"\(index)|\(channel.id)"`. Ein Platzwechsel erzeugt eine neue `ForEach`-Identität; die
    ///   alte Closure überlebt ihn nicht.
    ///
    /// **Wer diese Zeile künftig an einer neuen Stelle verwendet, muss diese Invariante prüfen:**
    /// Alles, wovon der Tap abhängt, gehört entweder in diesen Vergleich oder in die
    /// `ForEach`-Identität. Sonst tippt der Nutzer auf einen Sender und bekommt einen anderen.
    ///
    /// **Der Store gehört bewusst dazu**, obwohl er je Liste konstant ist: Im Sender-Sheet
    /// entsteht er erst asynchron. Der Übergang „noch keiner" → „da" MUSS durchkommen, sonst
    /// verlieren die zuerst sichtbaren Zeilen ihre Anmeldung dauerhaft und bleiben ohne
    /// Programmzeile.
    ///
    /// Nicht verglichen wird der Minuten-Tick: Er lebt in `ChannelNowNextSubrow` und stößt die
    /// Zeile von innen an; das Überspringen blockt nur Anstöße von außen.
    /// Die Konformität ist bewusst auf den Hauptaktor isoliert: `channel` kann ein SwiftData-
    /// `@Model` sein und ist damit nicht über Aktorgrenzen hinweg sicher lesbar. SwiftUI vergleicht
    /// Ansichten ohnehin auf dem Hauptaktor — die Isolation ist hier eine Aussage über den
    /// tatsächlichen Datenfluss, keine Beruhigung des Übersetzers.
    static func == (lhs: ChannelRow, rhs: ChannelRow) -> Bool {
        lhs.displayIdentity == rhs.displayIdentity
    }

    /// Der vergleichbare Anzeige-Zustand als Wert — gebündelt, damit `==` keine Eigenschaften der
    /// hauptaktor-isolierten Ansicht aus einem `nonisolated` Zusammenhang lesen muss.
    private var displayIdentity: DisplayIdentity {
        DisplayIdentity(
            name: channel.name,
            logoURL: channel.logoURL,
            tvgID: channel.tvgID,
            sourceID: channel.sourceID,
            epgName: channel.epgName,
            epgShiftSeconds: channel.epgShiftSeconds,
            isRadio: channel.isRadio,
            isFavorite: isFavorite,
            isLocked: isLocked,
            layoutMode: effectiveMode,
            isLive: channel.kind == .live,
            isTappable: onTap != nil,
            storeID: nowNextStore.map(ObjectIdentifier.init)
        )
    }

    private struct DisplayIdentity: Equatable {
        let name: String
        let logoURL: String?
        let tvgID: String?
        let sourceID: UUID?
        let epgName: String?
        let epgShiftSeconds: Int?
        let isRadio: Bool
        let isFavorite: Bool
        let isLocked: Bool
        let layoutMode: ChannelRowLayoutMode
        let isLive: Bool
        let isTappable: Bool
        let storeID: ObjectIdentifier?
    }

    /// „Sender, läuft: Titel, bis HH:mm[, Favorit][, Gleich: Y]"; ohne laufende Sendung nur
    /// „Sender[, Favorit][, Gleich: Y]" (B-787-Vorgabe). Einzelne Fragmente halten die Ansage
    /// verständlich und wiederverwendbar.
    /// Kein Prozentwert: der müsste ticken, und ein zweiter Tick je Zeile ist verboten
    /// (B-410/B-732).
    ///
    /// **Baut auf `LiveProgrammePresentation` auf statt selbst zu entscheiden**:
    /// Ob eine „Gleich"-Ansage erscheint, entscheidet ausschließlich
    /// `layout.nextTitle` — dieselbe Quelle, aus der auch die sichtbare Zeile ihre „Gleich"-Zeile
    /// speist. Eine eigene Bedingung wie `nowNext?.now != nil` wäre eine zweite, unabhängige
    /// Antwort auf dieselbe Frage und konnte bei einer EPG-Lücke von der sichtbaren Zeile
    /// abweichen: Die Zeile zeigte „Gleich: …" sichtbar an, VoiceOver verschwieg es.
    private var accessibilityLabel: Text {
        Text(announcementParts.joined(separator: ", "))
    }

    /// Die Bausteine der Ansage (intern, damit der Hosted-Test vor und nach dem Eintreffen des Programms vergleichen
    /// kann). N8: „Danach um HH:mm: Titel“ — der Beginn kommt wie der Titel aus `LiveProgrammePresentation`.
    var announcementParts: [String] {
        ChannelRowAnnouncement.parts(
            layout: LiveProgrammePresentation.make(for: shownNowNext, channelName: channel.name),
            isRadio: channel.isRadio, isFavorite: isFavorite, isLocked: isLocked
        )
    }

    @ViewBuilder
    private var rowContent: some View {
        if let onTap {
            // B-447: `.contentShape` macht die GANZE Zeile trefferbar — ohne sie ist der leere
            // `Spacer`-Bereich rechts (und die Lücken der HStack) kein Tap-Ziel, es reagierte nur
            // auf Logo/Text. Muster `CatalogGridScreen.rows`/`groupRowLabel`.
            Button(action: onTap) { rowLabel.contentShape(Rectangle()) }
                .channelRowButtonStyle()
        } else {
            rowLabel
        }
    }

    /// Logo und Textblock. Maße aus `ChannelRowMetrics` (R8a-2, Plan 6.2): Abstand 16, Innenabstand 12, Mindesthöhe
    /// 72/88; die Höhe des Textblocks ist fest (N7, `ChannelRowText`), die Zeile springt nicht, wenn Jetzt/Gleich
    /// eintrifft.
    private var rowLabel: some View {
        let metrics = ChannelRowMetrics(fieldClass: logoFieldClass)
        return HStack(spacing: metrics.logoToText) {
            channelLogo
                .overlay(alignment: .bottomTrailing) { lockBadge }
                .designMeasured(ChannelRowLogoMetrics.logoMeasureID)
            VStack(alignment: .leading, spacing: 0) {
                nowNextSubrow
            }
            .designMeasured(ChannelRowLogoMetrics.textMeasureID)
            Spacer()
        }
        // Apple TV (R8a-3): Spalt zwischen Fokusring und Inhalt; sonst 0.
        .padding(.horizontal, metrics.horizontalPadding)
        .padding(.vertical, metrics.verticalPadding)
        .frame(minHeight: metrics.minimumHeight)
    }

    /// Die Programmzeile liegt seit B-732 in einem **eigenen, überspringbaren** Baustein
    /// (`ChannelNowNextSubrow` am Dateiende). Hier bleibt nur die Weiche.
    ///
    /// **Warum die Auslagerung:** Am Gerät gemessen (2026-08-24) bauen sich die Zeilen dieser
    /// Listen zwei- bis viermal je Sekunde vollständig neu auf — auch ohne Berührung. Nicht diese
    /// Häufigkeit war teuer (sie blieb im Gegenexperiment unverändert), sondern was dabei je Zeile
    /// entsteht: eine eigene `TimelineView`, ein angehängter Task, zwei Texte, ein Balken. Bei 95
    /// geladenen Zeilen reichte das für unbrauchbares Stottern, auch auf einem iPad Air M3.
    ///
    /// Ein zweiter Messarm hat belegt, dass **nicht** der beobachtete Lesezugriff die Kosten trägt:
    /// Liest die Zeile ihre Programmdaten weiterhin, zeichnet sie aber nicht, ist das Stottern weg.
    /// Tickt weiter, solange `lookup`/`nowNextStore` existieren — AUCH ohne aktuelle Sendung
    /// (Lücke oder noch keine EPG-Antwort). Die ERSTE Antwort holt bereits `NowNextRegistration`
    /// beim Erscheinen der Zeile (`rowAppeared` → `loadIfNeeded`); der Tick hier ist trotzdem
    /// nötig, weil danach nichts mehr `loadIfNeeded` anstößt außer dem Ablauf des Eintrags — sonst
    /// bemerkt eine sichtbar bleibende Zeile nie, wenn eine Lücke endet oder die laufende Sendung
    /// abläuft. Nur wenn der Store selbst noch fehlt (Sender-Sheet vor dem asynchronen Aufbau,
    /// B-707), gibt es nichts zum Ticken — dann zeigt ein statischer Fallback wenigstens sofort
    /// den Sendernamen statt einer leeren Zeile.
    @ViewBuilder
    private var nowNextSubrow: some View {
        if let lookup, let nowNextStore {
            ChannelNowNextSubrow(
                nowNext: shownNowNext,
                lookup: lookup,
                store: nowNextStore,
                channelName: channel.name,
                isFavorite: isFavorite,
                isRadio: channel.isRadio,
                layoutMode: effectiveMode,
                showsLiveDot: channel.kind == .live
            )
            .equatable()
        } else {
            channelNameFallback
        }
    }

    /// Statischer Ersatz für die tickende Zeile, solange kein Store existiert — derselbe Textblock wie die Hauptzeile
    /// ohne laufende Sendung, aber ohne `TimelineView`/`.task`: es gibt nichts zu laden.
    private var channelNameFallback: some View {
        ChannelRowText(
            layout: LiveProgrammePresentation.make(for: nil, channelName: channel.name),
            progress: nil,
            isFavorite: isFavorite,
            isRadio: channel.isRadio,
            mode: effectiveMode,
            showsLiveDot: channel.kind == .live
        )
    }

    /// Schloss am Logo (B-876 PR 8) — eigenes Symbol, nicht nur Farbe; die Ansage steht im Label der Zeile.
    @ViewBuilder
    private var lockBadge: some View {
        if isLocked {
            Image(systemName: "lock.fill")
                .font(.caption2.weight(.bold))
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .padding(Spacing.s4)
                .background(DesignTokens.elevatedBackground(for: colorScheme), in: Circle())
                .overlay(Circle().stroke(DesignTokens.separator(for: colorScheme), lineWidth: 1))
                .accessibilityHidden(true)
        }
    }

    /// B-900: eigener Ladeweg, Kachelton, Initialen — Begründung an `ChannelLogoView`.
    /// `.equatable()` hält den Logo-Teil aus dem Neuaufbau der Zeile heraus; `.id` sorgt bei
    /// geänderter Logo-Adresse (neuer Abgleich) für frischen Zustand statt des alten Bildes.
    private var channelLogo: some View {
        ChannelLogoView(
            urlString: channel.logoURL,
            name: channel.name,
            slot: ChannelRowLogoMetrics.slot(for: dynamicTypeSize, fieldClass: logoFieldClass),
            epgIcon: channel.epgIconKey
        )
        .equatable()
        .id(channel.logoURL)
    }
}

private extension View {
    /// **Trennlinie der Senderzeile** (B-787, Nutzerentscheid am Bildschirm 2026-09-04).
    ///
    /// Zwei Abweichungen vom System-Standard, beide aus dem Vergleich am Entwurf entschieden:
    /// - **Eingerückt bis zur Textspalte** statt über die volle Breite. Die Zeile trägt bereits
    ///   einen waagerechten Strich — den Fortschrittsbalken. Eine zweite Linie, die kurz darunter
    ///   auf gleicher Höhe beginnt, konkurriert optisch mit ihm; die Einrückung trennt beide
    ///   klar und hält Logo und Zeile als eine Einheit zusammen.
    /// - **Trennton der App** statt des kühlen System-Graus, das gegen den warmen CINÉ-Papierton
    ///   als Fremdkörper wirkt.
    ///
    /// Sitzt bewusst an der Zeile, nicht an den einzelnen Listen: Sonst müssten Favoriten,
    /// Quellenliste, Player-Sheet und Live-Liste dieselbe Einrückung je einzeln pflegen.
    /// tvOS kennt weder `listRowSeparatorTint` noch die Trenner-Ausrichtung — dort no-op.
    @ViewBuilder
    func channelRowSeparator(
        _ scheme: ColorScheme, dynamicTypeSize: DynamicTypeSize, fieldClass: LogoFieldClass
    ) -> some View {
        #if os(iOS)
        listRowSeparatorTint(DesignTokens.separator(for: scheme))
            .alignmentGuide(.listRowSeparatorLeading) { _ in
                ChannelRowLogoMetrics.separatorLeadingInset(for: dynamicTypeSize, fieldClass: fieldClass)
            }
        #else
        self
        #endif
    }

    /// Kanal-Zeilen-Stil (B-208): tvOS zeichnet den Fokus über den Hausstil `.iptvTvFocus`,
    /// iOS unverändert `.plain`. (B-754: Der alte Text nannte hier `.borderless` und begründete
    /// die Wahl damit, `.plain` unterdrücke den Fokusschein — beides trifft nicht zu.) Wird nur
    /// intern von `ChannelRow.rowContent` genutzt (`ChannelGroupScreen`/`LiveListScreen` bauen
    /// `ChannelRow` auf, ohne den Stil selbst anzufassen).
    @ViewBuilder
    func channelRowButtonStyle() -> some View {
        #if os(tvOS)
        buttonStyle(.iptvTvFocus(cornerRadius: Radius.current.card))
        #else
        buttonStyle(.plain)
        #endif
    }
}

/// **Die Programmzeile einer Kanalzeile — bewusst als eigener, vergleichbarer Baustein** (B-732).
///
/// `ChannelRow` selbst lässt sich nicht überspringen: Sie trägt eine `onTap`-Closure und eine
/// Store-Referenz, die SwiftUI bei jedem Neuaufbau als „verändert" gelten lässt. Dieser Teil hier
/// hängt dagegen nur an vier Werten — Programm, Schlüssel, Sendername, Favorit-Status. Solange
/// alle vier gleich bleiben, überspringt SwiftUI ihn samt `TimelineView`, Task-Vergleich und
/// Balkenaufbau.
///
/// **Der Store ist absichtlich NICHT Teil der Gleichheit.** Er ist je Liste konstant; ihn
/// mitzuvergleichen würde das Überspringen zunichtemachen, ohne etwas zu schützen — genau der
/// Grund, aus dem `ChannelRow` als Ganzes nicht übersprungen werden kann.
///
/// **Der Minuten-Tick bleibt unangetastet und läuft AUCH ohne laufende Sendung** (B-787): eine
/// Lücke oder eine laufende Sendung, die gleich endet, muss weiter angestoßen werden — die erste
/// Antwort holt bereits `NowNextRegistration` beim Erscheinen der Zeile, danach stößt nur noch
/// der Ablauf des Eintrags einen neuen `loadIfNeeded`-Versuch an. `.equatable()` blockt nur
/// Anstöße von außen. Ein GEMEINSAMER Tick für alle Zeilen wäre die naheliegende Optimierung und
/// ist ausdrücklich verboten: Genau das hat bei B-410 einen AttributeGraph-Absturz bei
/// zehntausenden Kanälen erzeugt (Begründung stand vor B-732 an dieser Stelle und gilt
/// unverändert).
///
/// **Seit B-787 zeichnet dieser Baustein den gesamten neuen Zeilenaufbau**, nicht mehr nur
/// Titel/Balken/Nächste: die kleine, sekundäre Sendername-Zeile (nur MIT laufender Sendung) und
/// der Favoriten-Stern gehören jetzt dazu, weil ihre Sichtbarkeit vom selben tickenden `nowNext`
/// abhängt wie der Rest — eine Trennung hätte Stern/Name aus dem Vergleich gerissen und den Skip
/// zunichtegemacht (siehe Doku oben zum Store).
struct ChannelNowNextSubrow: View, Equatable {
    let nowNext: NowNext?
    let lookup: LiveProgrammeLayout.ChannelLookup
    let store: NowNextViewStore
    let channelName: String
    let isFavorite: Bool
    /// B-893 Teil 3: Teil der Gleichheit, sonst bliebe das Abzeichen nach einem Import stehen.
    let isRadio: Bool
    /// R8a-2 (N7): Teil der Gleichheit, sonst bliebe die Höhe nach einem Wechsel „Liste“ ↔ „Programm aus“ stehen.
    let layoutMode: ChannelRowLayoutMode
    /// Roter Punkt nur an Live-Sendern; Teil der Gleichheit wie der Modus.
    let showsLiveDot: Bool

    /// `nonisolated`, weil `View` seit Swift 6 auf dem Hauptaktor liegt und eine Gleichheit ohne
    /// diesen Vermerk die Isolationsgrenze kreuzen würde. Der Vergleich rührt den Speicher nicht
    /// an — er liest ausschließlich Werttypen —, also ist der Vermerk hier eine Aussage über den
    /// Code und keine Beruhigung des Übersetzers.
    nonisolated static func == (lhs: ChannelNowNextSubrow, rhs: ChannelNowNextSubrow) -> Bool {
        lhs.nowNext == rhs.nowNext
            && lhs.lookup == rhs.lookup
            && lhs.channelName == rhs.channelName
            && lhs.isFavorite == rhs.isFavorite
            && lhs.isRadio == rhs.isRadio
            && lhs.layoutMode == rhs.layoutMode
            && lhs.showsLiveDot == rhs.showsLiveDot
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            content(now: context.date)
                .task(id: context.date) {
                    guard store.tick(lookup, at: context.date) else { return }
                    await store.loadIfNeeded(lookup, at: context.date)
                }
        }
    }

    private func content(now: Date) -> some View {
        let layout = LiveProgrammePresentation.make(for: nowNext, channelName: channelName)
        return ChannelRowText(
            layout: layout,
            progress: nowNext?.now.map { LiveProgrammeLayout.progress(for: $0, at: now) },
            isFavorite: isFavorite,
            isRadio: isRadio,
            mode: layoutMode,
            showsLiveDot: showsLiveDot
        )
    }
}
