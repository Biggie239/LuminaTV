import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVMetadata
import IPTVSync

#if os(iOS)
/// Eigenständiger CINÉ-Einstellungen-Hub für iPhone und iPad (B-837, Nutzerentscheid 2026-10-28,
/// Variante B „Übersicht mit Unterseiten"; iPad wie iPhone, Nutzerentscheid 2026-10-29). iOS/iPadOS
/// erreichen ihn als Push aus „Mehr".
///
/// **Auf allen Größen derselbe Weg:** Die Übersicht ist eine Liste; ein Tipp setzt `settingsSelectedPage` (im Router, B-953),
/// und die Seite wird per `navigationDestination(item:)` auf den umgebenden `NavigationStack`
/// geschoben. Keine zweite Anordnung, keine Größenklassen-Weiche — damit gibt es weder einen
/// verschachtelten Navigationscontainer noch einen Zustandsverlust beim Drehen oder Verkleinern des
/// Fensters. Dieselbe Auswahl setzen die Router-Einsprünge („Quelle hinzufügen/bearbeiten").
///
/// Die fachlichen Unterseiten der Quellenverwaltung bleiben native Pushes (siehe `SettingsPages`).
struct SettingsView: View {
    @Environment(AppRouter.self) private var router
    @Environment(ParentalControlModel.self) private var parentalControl
    @Query(sort: [SortDescriptor(\Source.createdAt)]) private var sources: [Source]
    @AppStorage(AppearanceMode.storageKey) private var appearanceModeRaw = AppearanceMode.defaultMode.rawValue
    /// B-882: Kurzwert der Darstellung der Bilder (nur, solange der Wähler angeboten wird).
    @AppStorage(ArtworkPresentation.key) private var artworkPresentationRaw = ""
    @AppStorage(ArtworkPresentation.detailKey) private var detailPresentationRaw = ""
    /// B-898 R3b: Angebot und Vorgabe von „Automatisch“ dieses Fensters.
    @Environment(\.artworkContext) private var artworkContext

    /// Ein Messstand für Übersichtszeile und Seite „Speicher & Downloads".
    @State private var posterCache = PosterDiskCacheStatus()
    /// B-905 PR 6: Bietet der Build die Quellen-Liste an? Geschlossen gibt es weder die Seite noch den Kurzwert noch
    /// die Zählansicht (Muster `parentalControlOffered`).
    let epgSourcesOffered: Bool
    /// Die Kurzwert-Zahl der Zeile „TV-Programm“; nur die offen eingehängte Zählansicht setzt sie.
    @State private var epgSourceCount: Int?

    init(epgSourcesOffered: Bool = EPGSourcesReleaseGate.isOfferedInThisBuild) {
        self.epgSourcesOffered = epgSourcesOffered
    }

    private var values: SettingsOverviewValues {
        SettingsOverviewValues(
            sourceCount: sources.count,
            appearance: AppearanceMode.resolved(fromRawValue: appearanceModeRaw),
            artworkPresentation: sharedPresentation,
            posterCacheBytes: posterCache.occupiedBytes,
            version: AppVersionLabel.current(),
            epgSourceCount: epgSourcesOffered ? epgSourceCount : nil
        )
    }

    /// Kurzwert nur, wenn Startseite und Detailseite dieselbe Wahl zeigen; sonst nennt die
    /// Zeile wie bisher nur das Erscheinungsbild (eine Angabe für zwei Werte wäre falsch). Die Zeile
    /// zeigt die **Wahl** („Automatisch“), nicht das Ergebnis.
    private var sharedPresentation: ArtworkPresentationChoice? {
        guard ArtworkPresentation.isOffered else { return nil }
        let stage = ArtworkPresentation.choice(raw: artworkPresentationRaw, context: artworkContext)
        let detail = ArtworkPresentation.choice(raw: detailPresentationRaw, context: artworkContext)
        return stage == detail ? stage : nil
    }

    private var wantsSourcesPage: Bool {
        Self.wantsSourcesPage(
            isAddSourceRequested: router.isAddSourceRequested,
            pendingSourceEditID: router.pendingSourceEditID,
            sources: sources
        )
    }

    var body: some View {
        // B-906 PR A: Die Übersicht ist frei; jeder sensible Bereich hat sein eigenes Tor (siehe
        // `SettingsPageContent`). Ein Router-Sprung („Quelle hinzufügen") schlägt die Seite „Quellen"
        // auf und wartet dort hinter ihrem Tor.
        overview
            // Sperrt das Tor der offenen Seite (Hintergrund), räumt der Wirt sie ab; sie läge sonst
            // über der Sperrseite. Beobachtet wird die Menge der offenen Tore, nicht die Auswahl:
            // Eine Router-Anfrage darf die Seite hinter einem geschlossenen Tor aufschlagen und
            // dort warten. Seiten ohne Tor bleiben stehen.
            // B-953: Die Regel greift nur, solange diese Ansicht sichtbar ist. Liegt über der Seite eine Unterseite, räumt
            // `AppRootView` den Mehr-Tab ab (die Auswahl liegt dafür im Router, `AppRouter.settingsSelectedPage`).
            .onChange(of: openAreas) { _, open in
                if let area = router.settingsSelectedPage?.gatedArea, !open.contains(area) { router.settingsSelectedPage = nil }
            }
    }

    /// Die sensiblen Bereiche, deren Tor gerade offen ist.
    private var openAreas: Set<ParentalSensitiveArea> {
        Set(ParentalSensitiveArea.allCases.filter { parentalControl.gate(for: $0) == .open })
    }

    private var overview: some View {
        @Bindable var router = router
        return SettingsOverviewList(
            selection: $router.settingsSelectedPage, values: values, epgSourcesOffered: epgSourcesOffered
        )
            .background { epgCounter }
            .navigationDestination(item: $router.settingsSelectedPage) { page in
                SettingsPageContent(page: page, posterCache: posterCache, epgSourcesOffered: epgSourcesOffered)
            }
            .task { await posterCache.refresh() }
            // `.task(id:)` statt `.onChange`: feuert auch beim ersten Erscheinen mit bereits
            // gesetzter Anfrage (der Regelfall: Einstellungen werden erst durch sie geöffnet).
            .task(id: wantsSourcesPage) {
                if wantsSourcesPage { router.settingsSelectedPage = .sources }
            }
    }

    /// Die Zählansicht gibt es nur offen: Sie trägt die einzige zusätzliche Abfrage der Übersicht.
    @ViewBuilder
    private var epgCounter: some View {
        if epgSourcesOffered {
            EPGSourcesCountReader(sources: sources, count: $epgSourceCount)
        }
    }

    /// **Router-Anfragen („Quelle hinzufügen", „Quelle bearbeiten") landen auf der Seite
    /// „Quellen".** Reine Regel, herausgelöst für einen Hosted-Test.
    ///
    /// Eine Kennung ohne passende Quelle zählt nicht — sonst sprängen die Einstellungen bei jedem
    /// Öffnen dorthin, solange eine veraltete Kennung stehen bleibt (siehe
    /// `SettingsSourcesPage.resolvePendingSourceEdit`). Die Quellenliste kann direkt nach einem
    /// Import noch leer sein; der Wert wird mit ihr wahr und stößt dann die Navigation an.
    static func wantsSourcesPage(
        isAddSourceRequested: Bool,
        pendingSourceEditID: UUID?,
        sources: [Source]
    ) -> Bool {
        if isAddSourceRequested { return true }
        guard let id = pendingSourceEditID else { return false }
        return sources.contains { $0.id == id }
    }
}

/// **Liest die Kurzwert-Zahl für „TV-Programm“** (B-905 PR 6a): eine kleine, unsichtbare Ansicht mit eigener Abfrage der
/// Änderungszeilen, nur bei offenem Schalter eingehängt (Muster `EPGReconcileWatcher`). Sie rechnet mit derselben
/// reinen Funktion wie die Seite, ohne Adress-Schnappschuss — die Zahl hängt nicht davon ab.
struct EPGSourcesCountReader: View {
    let sources: [Source]
    @Binding var count: Int?
    @Query private var changes: [EPGSourceChange]

    private var effectiveCount: Int {
        EPGSourceListState.build(sources: sources, changes: changes, metas: [], addresses: nil).effectiveOwnCount
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: effectiveCount, initial: true) { _, new in count = new }
    }
}
#else
/// Apple TV zeigt die Einstellungen über `TVSettingsSplitView`. Dieser Platzhalter hält nur
/// `MoreHubView` übersetzbar, das tvOS mitkompiliert, aber nie anzeigt.
struct SettingsView: View {
    var body: some View {
        EmptyView()
    }
}
#endif
