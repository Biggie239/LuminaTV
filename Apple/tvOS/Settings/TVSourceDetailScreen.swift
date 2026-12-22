import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// Quellen-Detail 5a (B-525 Task 7, Handoff „Quellen-Detail (5a)"): Push aus dem Quellen-Pane
/// („‹ Quellen"). Titel + Meta einzeilig, darunter zwei Spalten:
/// - Links: **Aktive Quelle** (Toggle) · Section STARTSEITE (Start-Bühne/Filme/Serien entdecken,
///   Wert + „›", öffnet 6c über `navigate(.categorySelection(...))`) · Fußnote. Ausgelagert in
///   `TVSourceDetailScreen+Startseite.swift`.
/// - Rechts: Section ZUGANG (read-only Server/Benutzername bzw. Playlist-Host, Zuletzt aktualisiert)
///   · Aktualisieren · rot abgesetzter Löschen-Button. Ausgelagert in
///   `TVSourceDetailScreen+Zugang.swift`.
///
/// Beide Extensions folgen dem file_length-Aufteilungs-Muster `SourceEditView`/
/// `SourceEditView+Actions.swift` — reine strukturelle Trennung, keine Verhaltensänderung. Die
/// dafür non-`private` Member unten sind SE-0169-bedingt (Swifts `private` ist datei-scoped und für
/// eine Extension in einer ANDEREN Datei nicht erreichbar, identische Begründung wie dort).
///
/// Ersetzt `TVSettingsRouteStubScreen` für `TVSettingsRoute.sourceDetail`. `sourceID` statt eines
/// Snapshots (Route trägt nur die `UUID`) — die eigene `@Query` bleibt reaktiv auf Umbenennungen/
/// Löschungen (auch per CloudKit-Sync), anders als ein einmalig geladener Snapshot.
struct TVSourceDetailScreen: View {
    let sourceID: UUID
    /// B-905 PR 7c (E-07): steuert die Zeile „Programmführer“. Geschlossen unverändert.
    var epgSourcesOffered: Bool = EPGSourcesReleaseGate.isOfferedInThisBuild
    /// Hängt die 6c-Kategorie-Wahl an den `NavigationStack`-Pfad der Shell an (Muster
    /// `TVSettingsSourcesPane.navigate`). Non-`private`: `+Startseite`-Extension navigiert.
    let navigate: (TVSettingsRoute) -> Void
    /// B-905 PR 7c (E-07): wechselt in den Bereich „TV-Programm“ statt auf die alte Seite.
    var onOpenTVProgramme: (() -> Void)?

    @Environment(\.modelContext) var modelContext
    @Environment(\.dismiss) var dismiss
    @Environment(\.colorScheme) var colorScheme
    @Environment(ImportFlowController.self) var importController
    @Environment(SourceSwitchCoordinator.self) var sourceSwitchCoordinator
    @Environment(ParentalControlModel.self) var parentalControl
    @Query(sort: [SortDescriptor(\Source.createdAt)]) var sources: [Source]
    /// B-623: Reagiert auf das tatsächliche lokale Zeitstempel-Schreiben statt nur auf das
    /// frühere Schließen des Import-Overlays.
    @Query var sourceMetadata: [CachedSourceMeta]
    /// Dieselbe `UserDefaults`-Fläche wie `TVSettingsSourcesPane`/das iOS-Formular.
    @AppStorage(ActiveSourceStore.defaultsKey) var activeSourceIDRaw: String = ""

    // Titel-Meta (Muster `TVSettingsSourceCard.updateCounts`) — non-`private`: `lastRefreshedText`
    // (ZUGANG-Zeile „Zuletzt aktualisiert") lebt in der ausgelagerten Extension.
    @State var liveCount = 0
    @State var vodCount = 0
    @State var seriesCount = 0

    // STARTSEITE — exakt das Zustands-/Loader-Muster aus `SettingsDiscoverSection` (B-512).
    // Non-`private`: lebt in `TVSourceDetailScreen+Startseite.swift`.
    @AppStorage(HeroGroupSelectionStore.revisionKey) var heroSelectionRevision = 0
    /// B-786 PR 3: Entdecken ist eine Mehrfachauswahl, die Start-Bühne bleibt Einzelwahl.
    /// B-876 PR 7b: Die Zustände tragen die Lese-Epoche (`LockBound`); gezeigt wird nur, was unter der
    /// jetzigen Epoche zulässig ist, sonst synchron „lädt".
    @State var filmBound = LockBound(DiscoverGroupSelectionListLoadState.idle)
    @State var seriesBound = LockBound(DiscoverGroupSelectionListLoadState.idle)
    @State var heroBound = LockBound(DiscoverGroupSelectionLoadState.idle)
    /// B-979: Die sperrgerechte Favoritenzahl der Start-Bühne (E9) und die Favoriten, aus denen sie entsteht.
    @State var favoriteCountBound = LockBound(HeroStageFavoriteCountState.loading)
    @Query var favorites: [FavoriteChannel]
    var filmState: DiscoverGroupSelectionListLoadState {
        filmBound.shown(under: parentalControl.lockEpoch, neutral: .loading)
    }
    var seriesState: DiscoverGroupSelectionListLoadState {
        seriesBound.shown(under: parentalControl.lockEpoch, neutral: .loading)
    }
    var heroState: DiscoverGroupSelectionLoadState {
        heroBound.shown(under: parentalControl.lockEpoch, neutral: .loading)
    }
    var favoriteCountState: HeroStageFavoriteCountState {
        favoriteCountBound.shown(under: parentalControl.lockEpoch, neutral: .loading)
    }
    @State var retryRevision = 0

    // ZUGANG (read-only) — non-`private`, s. Doku oben.
    @State var zugang = ZugangDisplay.loading
    @State var hasLocalEPGOverride = false

    /// Geräte-lokale Revision (B-525 Task 7): erhöht sich bei jedem erfolgreichen
    /// Credential-Schreiben (`receiveCredential`, `+Zugang`-Extension). Die Quellen-Pane-Karte
    /// (`TVSettingsSourcesPane`) beobachtet dieselbe `AppStorage`-Fläche, um ihren gecachten
    /// „Zugangsdaten eingeben"-Hinweis auch OHNE erneuten Import-Lauf aufzufrischen, sobald dieser
    /// Detail-Screen ein Secret übernommen hat. Non-`private`: `+Zugang`-Extension inkrementiert
    /// (SE-0169, s. Datei-Doku).
    @AppStorage("sourceCredentialRevision") var credentialRevision = 0

    // Löschen — 6a-Alert (Handoff „Lösch-Bestätigungen (6a/6b)“, B-525 Task 8), Button + Pending-
    // State leben in `TVSourceDetailScreen+Zugang.swift`. Non-`private`.
    @State var isPresentingDeleteConfirmation = false
    @State var deletionErrorMessage: String?

    init(
        sourceID: UUID,
        epgSourcesOffered: Bool = EPGSourcesReleaseGate.isOfferedInThisBuild,
        navigate: @escaping (TVSettingsRoute) -> Void,
        onOpenTVProgramme: (() -> Void)? = nil
    ) {
        self.sourceID = sourceID
        self.epgSourcesOffered = epgSourcesOffered
        self.navigate = navigate
        self.onOpenTVProgramme = onOpenTVProgramme
        _sourceMetadata = Query(
            filter: #Predicate<CachedSourceMeta> { $0.sourceID == sourceID },
            sort: [SortDescriptor(\CachedSourceMeta.lastRefreshedAt, order: .reverse)]
        )
    }

    static let columnSpacing: CGFloat = Spacing.s20
    private static let columnGap: CGFloat = Spacing.s64

    // Non-`private`: `loadSelections` (`+Startseite`-Extension) prüft nach dem `await` gegen den
    // AKTUELLEN `source`, nicht gegen den zum Aufrufzeitpunkt übergebenen Parameter (Stale-Task-Guard).
    var source: Source? { sources.first(where: { $0.id == sourceID }) }

    var body: some View {
        Group {
            if let source {
                detail(for: source)
            } else {
                Color.clear
            }
        }
        // Verteidigungslinie für den seltenen Fall, dass die Quelle anderweitig verschwindet
        // (z. B. CloudKit-Löschung von einem anderen Gerät, während dieser Screen offen ist) —
        // sauber zurück statt eines leeren/kaputten Screens.
        .task { if source == nil { dismiss() } }
        .onChange(of: sources.map(\.id)) { _, ids in
            if !ids.contains(sourceID) { dismiss() }
        }
    }

    @ViewBuilder
    private func detail(for source: Source) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s32) {
                header(for: source)

                HStack(alignment: .top, spacing: Self.columnGap) {
                    leftColumn(for: source)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .focusSection()

                    rightColumn(for: source)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .focusSection()
                }
            }
            .padding(.horizontal, Spacing.s80)
            .padding(.vertical, Spacing.s48)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .leinwandScreenBackground(colorScheme)
        .task(id: importController.isPresented) {
            guard !importController.isPresented else { return }
            await loadCounts(for: source)
        }
        .restartingTask(id: startseiteLoadID(for: source)) { await loadSelections(for: source) }
        .task(id: source.id) {
            for await _ in ModelSaveTicks.stream(touching: ["HiddenGroup", "CachedChannelGroup"]) {
                await loadSelections(for: source)
            }
        }
        // B-733 PR 6: `credentialRevision` in der ID, nicht nur `source.id` — `TVSourceEPGScreen`
        // erhöht dieselbe `AppStorage`-Fläche nach erfolgreichem Speichern, damit die ZUGANG-
        // Anzeige beim Zurücknavigieren die neue Übersteuerung zeigt statt eines veralteten Stands
        // (derselbe Mechanismus wie `receiveCredential`s Inkrement, hier über die Task-ID statt
        // eines direkten `loadZugang`-Aufrufs, weil dieser Screen zum Zeitpunkt des Speicherns gar
        // nicht sichtbar ist).
        .task(id: "\(source.id)|\(credentialRevision)") { await loadZugang(for: source) }
        .alert("Quelle löschen?", isPresented: $isPresentingDeleteConfirmation) {
            // Handoff 6a: „Abbrechen" zuerst deklariert (tvOS fokussiert die erstdeklarierte
            // Aktion vor) — destruktive Aktion darunter, NIE vorfokussiert.
            Button("Abbrechen", role: .cancel) {}
            Button("Löschen", role: .destructive) { delete(source) }
        } message: {
            deletionAlertMessage(for: source)
        }
        .alert("Löschen fehlgeschlagen", isPresented: deletionErrorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deletionErrorMessage ?? "")
        }
    }

    // MARK: - Titel + Meta

    private func header(for source: Source) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s20) {
            Text(source.displayName)
                .font(TextRole.pageTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Text(metaText)
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .lineLimit(1)
        }
    }

    /// Identischer Aufbau zu `TVSettingsSourceCard.countsText` (Quellen-Pane) — dieselbe Kennzahl,
    /// hier in der Titelzeile statt auf der Karte.
    private var metaText: String {
        guard let source else { return "" }
        let live = liveCount.formatted()
        let vod = CountedText.movies(vodCount)
        let series = CountedText.series(seriesCount)
        return String(localized: "\(String(source.kind.displayLabel)) · \(String(live)) Live · \(String(vod)) · \(String(series))")
    }

    private func loadCounts(for source: Source) async {
        let cache = ChannelCacheRepository.make(modelContainer: modelContext.container)
        let id = source.id
        liveCount = (try? await cache.channelCount(sourceID: id, kind: .live)) ?? 0
        vodCount = (try? await cache.channelCount(sourceID: id, kind: .vod)) ?? 0
        seriesCount = (try? await cache.channelCount(sourceID: id, kind: .series)) ?? 0
    }

    /// Der neueste Wert gewinnt auch bei historischen Duplikaten; der Platzhalter steht für
    /// „noch nie" und darf nicht als sehr alter Zeitpunkt in der Oberfläche erscheinen.
    var lastRefreshedAt: Date? {
        guard let stamp = sourceMetadata.first?.lastRefreshedAt,
              stamp != CachedSourceMeta.neverRefreshed else { return nil }
        return stamp
    }

    /// 6a-Alert-Text (Handoff „Lösch-Bestätigungen (6a/6b)“): identische Bedingung zu
    /// `TVSettingsSourcesPane.deletionAlertMessage` — der Zusatzsatz zum Bühne/Entdecken-Reset
    /// erscheint NUR, wenn `source` (dieser Detail-Screen zeigt immer genau eine) die AKTIVE
    /// Quelle ist. Kein neuer Reset-Pfad, nur der ehrliche Text zur bestehenden Selbstheilung.
    @ViewBuilder
    private func deletionAlertMessage(for source: Source) -> some View {
        let resolvedActiveID = ActiveSourceStore.resolved(
            rawStoredID: activeSourceIDRaw, among: sources.map { SourceSnapshot(copying: $0) }
        )
        if resolvedActiveID == source.id {
            Text("""
            Kanäle, Favoriten, Weiterschauen-Fortschritte und gespeicherte Zugangsdaten dieser \
            Quelle werden entfernt — auf allen Geräten und endgültig. Diese Quelle ist \
            aktuell aktiv — Start-Bühne und Entdecken setzen sich danach automatisch zurück.
            """)
        } else {
            Text("Kanäle, Favoriten, Weiterschauen-Fortschritte und gespeicherte Zugangsdaten dieser Quelle werden entfernt — auf allen Geräten und endgültig.")
        }
    }
}

// B-525 Task 7 (file_length-Aufteilung, Muster `SourceEditView`/`SourceEditView+Actions.swift`):
// linke Spalte (Aktiv-Toggle + STARTSEITE) lebt in `TVSourceDetailScreen+Startseite.swift`, rechte
// Spalte (ZUGANG + Aktualisieren + Löschen) in `TVSourceDetailScreen+Zugang.swift` — reine
// strukturelle Aufteilung, keine Verhaltensänderung.
