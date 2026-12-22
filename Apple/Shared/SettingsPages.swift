import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

// Nur im iOS-Target: Apple TV zeigt die Einstellungen über `TVSettingsSplitView`.

/// Rahmen jeder Einstellungs-Unterseite (B-837): dasselbe `Form` mit CINÉ-Hintergrund und Rändern wie die frühere
/// Gesamtseite — nur mit dem Seitentitel statt „Einstellungen". Seit B-898 R7d steht der Titel als erste Zeile im
/// scrollenden Formular (Rolle Seitentitel, zwei Zeilen, Schrumpfen bis 80 %), nicht mehr angepinnt in 28 pt.
struct SettingsPageScaffold<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// B-898 R7d: gemessene Fensterbreite; Rand und Titel rechnen nach ihr, nie nach der Size Class.
    @State private var windowWidth: CGFloat = 0

    private var effectiveWindowWidth: CGFloat {
        GridMetrics.resolvedWindowWidth(measured: windowWidth, isRegularSizeClass: horizontalSizeClass == .regular)
    }

    var body: some View {
        Form {
            // Titel als erste Zeile des Formulars (Bauart B) statt eines angepinnten Kopfes. Gepushte Seite:
            // Rolle Seitentitel mit Schrumpfen bis 80 %, damit auch „Speicher & Downloads“ auf schmalen iPhones passt.
            LeinwandPageTitle(
                Text(title), metrics: PageTitleMetrics(windowWidth: effectiveWindowWidth, kind: .pushed),
                appliesHorizontalMargin: false
            )
            .leinwandTitleRow()
            content
        }
        .leinwandScrollContentMargins(GridMetrics(windowWidth: effectiveWindowWidth).margin)
        .leinwandFormBackground(colorScheme)
        .background(DesignTokens.background(for: colorScheme))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .leinwandPageBar(title, showsTitle: true)
    }
}

/// Wählt die Inhaltsseite zu einer `SettingsPage`. Die Seiten verwenden die bisherigen Sektions-Views
/// unverändert weiter; nur ihre Anordnung ist neu.
struct SettingsPageContent: View {
    let page: SettingsPage
    let posterCache: PosterDiskCacheStatus
    /// B-905 PR 6: Nur ein Build, der die Quellen-Liste anbietet, hat die Seite „TV-Programm“. Geschlossen fehlt sie:
    /// kein Modell, keine Abfrage, kein Zugriff auf den Koordinator.
    var epgSourcesOffered: Bool = EPGSourcesReleaseGate.isOfferedInThisBuild

    var body: some View {
        switch page {
        // B-906 PR A: Das Tor sitzt um die ganze Seite „Quellen"; ihre Router-Verbraucher entstehen erst
        // hinter dem offenen Tor, eine Anfrage bleibt bis dahin liegen.
        case .sources: ParentalSensitiveGateView(area: .sourceManagement) { SettingsSourcesPage() }
        // B-905 PR 6a: dasselbe Tor wie „Quellen“ (N-4); nur offen eingehängt.
        case .tvProgramme:
            if epgSourcesOffered {
                ParentalSensitiveGateView(area: .sourceManagement) { SettingsTVProgrammePage() }
            }
        case .library: SettingsLibraryPage()
        case .search: SettingsSearchPage()
        case .playback: SettingsPlaybackPage()
        case .appearance: SettingsAppearancePage()
        case .storage: SettingsStoragePage(posterCache: posterCache)
        case .parentalControl: SettingsParentalControlPage()
        case .iCloudAndData: SettingsICloudAndDataPage()
        case .about: SettingsAboutPage()
        }
    }
}

// MARK: - Quellen

/// „Quellen": Quellenverwaltung samt allen Unterseiten und die automatische Aktualisierung der
/// aktiven Quelle. Hier laufen auch die Router-Anfragen „Quelle bearbeiten" und „Quelle hinzufügen"
/// auf (`AppRouter.pendingSourceEditID`, `isAddSourceRequested`); `SettingsView` schlägt dafür diese
/// Seite auf.
///
/// B-412: Alle `.navigationDestination` hängen am `Form` (hier: am Scaffold-Inhalt), nie an einer
/// der lazy Zeilen der Sektionen.
///
/// Die Seite entsteht erst beim Aufschlagen; ihre `.task(id:)`-Konsumenten feuern deshalb auch
/// mit bereits gesetzter Anfrage (siehe unten). Ihr Ziel schieben sie aber erst, wenn die eigene
/// Einblendung durch ist (`hasSettled`) — sonst bleibt ein direkt nachgeschobenes Ziel leer.
struct SettingsSourcesPage: View {
    @Environment(AppRouter.self) private var router
    @Environment(ImportFlowController.self) private var importController
    @Query(sort: [SortDescriptor(\Source.createdAt)]) private var sources: [Source]

    @State private var isAddingSource = false
    @State private var isPresentingCredentialTransfer = false // NEU (B-520)
    @State private var editingSource: Source?
    @State private var channelsSource: Source?
    /// `true`, sobald die Einblendung dieser Seite durch ist. Router-Einsprünge schieben ihr Ziel
    /// erst dann: Wird „Quelle bearbeiten" noch während des Pushes dieser Seite auf den Stack
    /// gelegt, bleibt das Ziel leer und weiß (Sichtprüfung 2026-10-29, Weg „Quelleneinstellungen"
    /// nach dem Import: Hub → Einstellungen → Quellen → Bearbeiten in drei Pushes am Stück).
    @State private var hasSettled = false

    var body: some View {
        SettingsPageScaffold(title: "Quellen") {
            SourceManagementSection(
                isAddingSource: $isAddingSource,
                isPresentingCredentialTransfer: $isPresentingCredentialTransfer,
                editingSource: $editingSource,
                channelsSource: $channelsSource
            )

            SettingsAutoRefreshSection()
        }
        .navigationDestination(isPresented: $isAddingSource) {
            SourceEditView(mode: .add)
        }
        // B-520 (W7, B-412-sicher): exakt das `isAddingSource`-Muster — Registrierung direkt am
        // `Form`, NICHT in einer der lazy Zeilen von `SourceManagementSection`.
        .navigationDestination(isPresented: $isPresentingCredentialTransfer) {
            CredentialPairingScanView()
        }
        .navigationDestination(item: $editingSource) { source in
            SourceEditView(mode: .edit(SourceSnapshot(copying: source)))
        }
        // `.task(id:)` statt `.onChange`: feuert auch beim ERSTEN Erscheinen dieser Ansicht mit
        // bereits gesetztem `pendingSourceEditID` — genau der Fall, in dem der Nutzer die
        // Einstellungen in dieser Sitzung noch nie geöffnet hatte (B-733 PR 5, Blocker 1/T2, der
        // Regelfall). `.onChange` allein hätte das nicht nachgeholt.
        .task(id: PendingRequestKey(editID: router.pendingSourceEditID, hasSettled: hasSettled)) {
            resolvePendingSourceEdit()
        }
        // `@Query` liefert direkt nach dem Import oft noch eine leere
        // `sources`-Liste, während `pendingSourceEditID` schon gesetzt ist — genau dann griff der
        // obige `.task(id:)` ins Leere und löschte die Kennung trotzdem. Dieser zweite Trigger holt
        // den Versuch nach, sobald die Liste tatsächlich befüllt ist.
        .onChange(of: sources.count) {
            resolvePendingSourceEdit()
        }
        // B-737: dasselbe lebenszyklusfeste Muster wie `pendingSourceEditID` oben — `.task(id:)`
        // feuert auch beim ALLERERSTEN Erzeugen dieser Ansicht mit bereits gesetzter Anfrage
        // (der Regelfall: der Nutzer öffnet die Einstellungen in dieser Sitzung zum ersten Mal
        // über den Nullzustand). §3.7: Der obige `.task(id: router.pendingSourceEditID)` läuft
        // unabhängig davon — `AppRouter.openSourceSettings`/`openAddSource` verhindern bereits
        // beim Setzen, dass beide gleichzeitig aktiv sind.
        .task(id: PendingRequestKey(addRequested: router.isAddSourceRequested, hasSettled: hasSettled)) {
            guard hasSettled else { return }
            if router.consumeAddSourceRequest(isImportPresented: importController.isPresented) {
                isAddingSource = true
            }
        }
        .task {
            // Die Dauer der Push-Animation; SwiftUI meldet ihr Ende nicht. Wird die Seite vorher
            // verlassen, endet die Aufgabe hier — ohne gewartet zu haben, gilt sie nicht als
            // eingeblendet.
            do {
                try await Task.sleep(for: .milliseconds(600))
            } catch {
                return
            }
            hasSettled = true
        }
        .navigationDestination(item: $channelsSource) { source in
            SourceChannelListView(sourceID: source.id, sourceName: source.displayName)
        }
    }

    /// Löst `router.pendingSourceEditID` nur auf, wenn die Quelle tatsächlich gefunden wurde
    /// Vorher wurde die Kennung auch dann gelöscht, wenn `sources`
    /// noch leer war — der Wunsch war dann spurlos weg, ausgerechnet direkt nach einem Import.
    /// Bleibt die Quelle dauerhaft unauffindbar (z. B. inzwischen gelöscht), bleibt die Kennung
    /// stehen, löst aber nichts weiter aus: Beide Trigger oben sind idempotent und feuern nur bei
    /// einer tatsächlichen Änderung von `pendingSourceEditID` oder `sources.count`, nie per Timer
    /// oder Schleife. Das ist kein Dauerzustand, sondern ein inertes Leerlaufen.
    private func resolvePendingSourceEdit() {
        guard hasSettled else { return }
        let resolution = Self.resolvePendingSourceEdit(pendingID: router.pendingSourceEditID, sources: sources)
        if let source = resolution.source {
            editingSource = source
        }
        router.pendingSourceEditID = resolution.remainingPendingID
    }

    /// Identität der Einsprung-Konsumenten: neu feuern, sobald sich die Anfrage ODER das Ende der
    /// Einblendung ändert.
    private struct PendingRequestKey: Hashable {
        var editID: UUID?
        var addRequested = false
        var hasSettled: Bool
    }

    /// Reine Kernregel von `resolvePendingSourceEdit()`, herausgelöst für einen Hosted-Test ohne
    /// die Seite zu hosten (Absicherung
    /// "soweit ohne Hosting möglich"). Liefert die zu übernehmende Quelle (falls gefunden) sowie
    /// den Wert, den `pendingSourceEditID` danach tragen soll.
    static func resolvePendingSourceEdit(
        pendingID: UUID?,
        sources: [Source]
    ) -> (source: Source?, remainingPendingID: UUID?) {
        guard let id = pendingID else { return (nil, nil) }
        guard let source = sources.first(where: { $0.id == id }) else { return (nil, id) }
        return (source, nil)
    }
}

// MARK: - Suche

/// „Suche": der Suchfilter für Erwachseneninhalte. Bühne, Entdecken, Metadaten und Wertungen stehen seit
/// B-908 P7-1 (E35 a) in der Mediathek (`SettingsLibraryPage`).
struct SettingsSearchPage: View {
    var body: some View {
        SettingsPageScaffold(title: "Suche") {
            SettingsSearchSection()
        }
    }
}

// MARK: - Wiedergabe, Darstellung, Speicher

struct SettingsPlaybackPage: View {
    var body: some View {
        SettingsPageScaffold(title: "Wiedergabe") {
            SettingsPlaybackSection()
        }
    }
}

struct SettingsAppearancePage: View {
    var body: some View {
        SettingsPageScaffold(title: "Darstellung") {
            SettingsAppearanceSection()
        }
    }
}

/// „Speicher & Downloads": die Mobilfunk-Freigabe für Downloads (nur iPhone/iPad, Produktentscheidung
/// B-624) und der Poster-Zwischenspeicher.
struct SettingsStoragePage: View {
    let posterCache: PosterDiskCacheStatus

    var body: some View {
        SettingsPageScaffold(title: "Speicher & Downloads") {
            SettingsDownloadsSection()
            SettingsPosterCacheSection(status: posterCache)
        }
    }
}

// MARK: - iCloud & Daten, Über

/// „iCloud & Daten": iCloud-Abgleich und „Lokal löschen". Das Ziel der Löschbestätigung hängt am
/// `Form` und nicht an der Sektion (B-412, B-728).
struct SettingsICloudAndDataPage: View {
    @Environment(CloudKitSyncStatusStore.self) private var cloudKitSyncStatus
    @Environment(ParentalControlModel.self) private var parentalControl
    @State private var isShowingResetConfirmation = false

    var body: some View {
        SettingsPageScaffold(title: "iCloud & Daten") {
            SettingsiCloudSection()
            SettingsResetSection(isShowingResetConfirmation: $isShowingResetConfirmation)
        }
        // B-729: Ein Auffrischen je ERSCHEINEN dieser Seite — nicht mehr. Die Rückkehr aus dem
        // Hintergrund fängt `AppBootstrapView` über `scenePhase`; `.task` feuert dabei nicht, weil
        // die View am Leben bleibt. Der Kontostatus steht nur hier (B-837: vorher auf der
        // Gesamtseite).
        .task { await cloudKitSyncStatus.refreshAccountStatus() }
        .navigationDestination(isPresented: $isShowingResetConfirmation) {
            // B-906 PR A: Das Tor sitzt am Ziel; „Lokal löschen…" selbst bleibt erreichbar.
            ParentalSensitiveGateView(area: .appReset) { ResetConfirmationScreen() }
        }
        // Sperrt die Sitzung, räumt die Seite ihr sensibles Ziel selbst ab: sonst läge es nach der
        // erneuten PIN-Eingabe von selbst wieder offen.
        .onChange(of: parentalControl.gate(for: .appReset) == .open) { _, isOpen in
            if !isOpen { isShowingResetConfirmation = false }
        }
    }
}

/// „Über LuminaTV": Datenschutz, Support, Rechtliches, Diagnoseberichte und Version.
struct SettingsAboutPage: View {
    /// B-789: dasselbe Muster für die Seite „Rechtliches" aus `SettingsAboutSection`.
    @State private var isShowingLegalNotices = false

    var body: some View {
        SettingsPageScaffold(title: "Über LuminaTV") {
            SettingsAboutSection(isShowingLegalNotices: $isShowingLegalNotices)
        }
        .navigationDestination(isPresented: $isShowingLegalNotices) {
            LegalNoticesScreen()
        }
    }
}
