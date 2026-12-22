import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVMetadata
import IPTVSync

/// tvOS-Einstellungen-Shell (B-525, Handoff-IDs 1a/5b):
/// Split-View statt der bisherigen Formular-Endlosliste (`SettingsView`, weiterhin iOS/iPadOS-Pfad,
/// unangetastet). Links die Bereichs-Rail (`TVSettingsRail`), rechts das Pane des gewählten
/// Bereichs — ein Zeilen-Tap in der Rail wechselt NUR `selectedArea` (kein Push), echte Drill-ins
/// (Quelle hinzufügen, Quellen-Detail, Kategorie-Wahl, TV-Programm-Detail) laufen über `TVSettingsRoute`.
///
/// B-905 PR 7b (V-01/V-13): Lese- und Schreibmodell sowie die `@Query` für den Rail-Zähler entstehen
/// nur bei offenem `epgSourcesOffered` über `TVSettingsEPGHost`. Geschlossen ändert sich nichts.
struct TVSettingsSplitView: View {
    var epgSourcesOffered: Bool = EPGSourcesReleaseGate.isOfferedInThisBuild
    /// Nur für Tests/Prüfstand: vorverdrahtete Modelle statt Live-Container.
    var injectedEPGModel: EPGSourcesModel?
    var injectedEPGWrite: EPGSourceWriteModel?

    var body: some View {
        if epgSourcesOffered {
            TVSettingsEPGHost(
                injectedModel: injectedEPGModel,
                injectedWrite: injectedEPGWrite
            ) { ownCount, model, write, pendingFocus in
                TVSettingsSplitContent(
                    epgSourcesOffered: true,
                    epgOwnSourceCount: ownCount,
                    epgModel: model,
                    epgWrite: write,
                    pendingFocus: pendingFocus
                )
            }
        } else {
            TVSettingsSplitContent(
                epgSourcesOffered: false,
                epgOwnSourceCount: nil,
                epgModel: nil,
                epgWrite: nil,
                pendingFocus: .constant(nil)
            )
        }
    }
}

/// B-905 PR 7b (V-01/V-13): Besitzt Lese-/Schreibmodell und die Zähler-Abfrage der Shell — wird nur
/// bei offenem Schalter eingehängt.
private struct TVSettingsEPGHost<Content: View>: View {
    @Query private var sources: [Source]
    @Query private var changes: [EPGSourceChange]
    @Query private var metas: [CachedSourceMeta]
    @State private var model: EPGSourcesModel
    @State private var write: EPGSourceWriteModel
    @State private var pendingFocus: EPGSourceTVRules.PendingFocus?
    let content: (Int, EPGSourcesModel, EPGSourceWriteModel, Binding<EPGSourceTVRules.PendingFocus?>) -> Content

    init(
        injectedModel: EPGSourcesModel?,
        injectedWrite: EPGSourceWriteModel?,
        @ViewBuilder content: @escaping (Int, EPGSourcesModel, EPGSourceWriteModel, Binding<EPGSourceTVRules.PendingFocus?>) -> Content
    ) {
        _model = State(initialValue: injectedModel ?? EPGSourcesModel())
        _write = State(initialValue: injectedWrite ?? EPGSourceWriteModel())
        self.content = content
    }

    var body: some View {
        let state = EPGSourceListState.build(sources: sources, changes: changes, metas: metas, addresses: nil)
        let ownCount = EPGSourceTVRules.railChipCount(for: state)
        content(ownCount, model, write, $pendingFocus)
    }
}

private struct TVSettingsSplitContent: View {
    let epgSourcesOffered: Bool
    let epgOwnSourceCount: Int?
    let epgModel: EPGSourcesModel?
    let epgWrite: EPGSourceWriteModel?
    @Binding var pendingFocus: EPGSourceTVRules.PendingFocus?

    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Query(sort: [SortDescriptor(\Source.createdAt)]) private var sources: [Source]
    @AppStorage(AppearanceMode.storageKey) private var appearanceModeRaw = AppearanceMode.defaultMode.rawValue

    @Environment(CloudKitSyncStatusStore.self) private var cloudKitSyncStatus
    @Environment(AppRouter.self) private var router
    @Environment(ImportFlowController.self) private var importController
    @Environment(ParentalControlModel.self) private var parentalControl

    @State private var selectedArea: SettingsArea = .sources
    @FocusState private var focusedRailArea: SettingsArea?
    /// Drill-in-Pfad der Shell (B-525 Task 2). Die Shell besitzt ihren eigenen `NavigationStack`
    /// (AppRootView wrappt den tvOS-Zweig nicht mehr), damit die Quellen-Karten `TVSettingsRoute`
    /// PROGRAMMATISCH pushen können: an einer `NavigationLink`-Zeile feuert `.contextMenu` nicht
    /// (B-426, empirisch iOS/tvOS-26-Sim), deshalb ist die Karte ein `Button` + `.contextMenu`, der
    /// per `navigate`-Closure hier anhängt — kein zweites konkurrierendes `.navigationDestination`.
    ///
    /// **Type-erased `NavigationPath`, NICHT `[TVSettingsRoute]`**: Der Stack ist
    /// HETEROGEN — der Add-Flow pusht ab 3a einen `SourceKind` (`TVAddSourceTypeScreen` via
    /// `NavigationLink(value: kind)`). Ein typisiertes `[TVSettingsRoute]`-Array kann einen
    /// `SourceKind` nicht aufnehmen; die Xtream-/M3U-Karten blieben dadurch stumm inert (nur die
    /// iPhone-Karte über `.navigationDestination(isPresented:)` hätte funktioniert). `NavigationPath`
    /// nimmt beide Werttypen auf — Apples dokumentiertes Muster für gemischte Stacks.
    @State private var navigationPath = NavigationPath()
    /// Ob der Pfad ein sensibles Ziel trägt (B-906 PR A). `NavigationPath` ist type-erased und lässt
    /// sich nicht lesen; dieser Merker wird in `push(_:)` und beim Erscheinen eines sensiblen Ziels
    /// gesetzt und fällt mit dem leeren Pfad.
    /// Er entscheidet, ob das Wieder-Sperren den Pfad abräumen muss.
    @State private var pathHoldsSensitiveRoute = false

    /// Geometrie aus dem Handoff („Layout-System", 1a/1c/2a–2c/5b): Ränder 80 pt (overscan-sicher),
    /// Rail 480 pt, Gap 56 pt zwischen Rail und Pane.
    private static let horizontalInset: CGFloat = Spacing.s80
    private static let railWidth: CGFloat = 480 // raster-ausnahme: Handoff-Geometrie Rail 480 pt
    private static let columnGap: CGFloat = 56 // raster-ausnahme: Handoff-Geometrie Spalte 56 pt zwischen Rail und Pane

    private var appearanceMode: AppearanceMode {
        AppearanceMode.resolved(fromRawValue: appearanceModeRaw)
    }

    var body: some View {
        NavigationStack(path: $navigationPath) {
            // B-906 PR A: Kein Tor an der Wurzel mehr; jeder sensible Bereich trägt seins (Quellen-Pane,
            // sensible Ziele). Ohne Jugendschutz im Build sind alle Tore immer offen.
            splitContent
                // B-729: Ein Auffrischen je ERSCHEINEN der Einstellungen. Der Rail-Chip zeigt den
                // Kontostatus neben jedem Bereich, nicht nur im iCloud-Pane — er darf deshalb
                // nicht auf den ersten Besuch dieses Bereichs warten. Die Rückkehr aus dem
                // Hintergrund fängt `AppBootstrapView`, nicht dieser Aufruf.
                .task { await cloudKitSyncStatus.refreshAccountStatus() }
                // Absichtlich weiterhin KEIN `.task(id: router.pendingSourceEditID)` hier
                // (Nutzerentscheid 2026-08-22, PR 5 — bewusst NICHT rückgängig gemacht in PR 6,
                // B-733):
                // Der „Quelleneinstellungen"-Knopf im Import-Fenster bleibt auf tvOS aus —
                // der Anlege-Ablauf liegt unsichtbar darunter und deutet dessen Schließen als
                // „Import fertig"; ein zweiter, gleichzeitig navigierender Konsument würde genau
                // den schon einmal behobenen Fehler wieder öffnen. `TVSourceEPGScreen` (PR 6)
                // macht das Eintragen einer eigenen Adresse auf der Apple TV zwar jetzt möglich —
                // aber ausschließlich über Einstellungen → Quelle → „Programmführer", NICHT über
                // diesen Knopf. `AppRouter.pendingSourceEditID` bleibt auf tvOS deshalb weiterhin
                // von NIEMANDEM gelesen — das ist beabsichtigt, kein Versehen.
                //
                // B-737 fügt DANEBEN einen getrennten Konsumenten für `router.isAddSourceRequested`
                // hinzu (unten) — ein eigener Add-Pfad, ausschließlich vom leeren Startzustand
                // ausgelöst, keine Wiederkehr des oben beschriebenen EPG-Nachtrags-Problems: Er
                // navigiert ebenfalls NICHT, solange ein Import-Vollbild steht (Dreierregel, Plan
                // B-737 §4), und `AppRouter.openSourceSettings`/`openAddSource` verhindern bereits
                // beim Setzen, dass beide Anfragen gleichzeitig aktiv sind (§3.7).
                // B-906 PR A: Die Anfrage wählt den Bereich „Quellen" sofort, wird aber erst bei offenem
                // Tor verbraucht (Kennung enthält den Torzustand).
                .task(id: [router.isAddSourceRequested, isSourceAreaOpen]) {
                    resolveAddSourceRequest()
                }
                // Sperrt ein Tor (Hintergrund), räumt der Wirt sensible Ziele ab: Gepushte Ziele liegen
                // sonst über der Sperrseite und nach erneuter PIN von selbst wieder offen. Ziele ohne
                // Tor (Rechtliches, Metadaten-Kopplung) bleiben stehen.
                .onChange(of: openAreas) { old, open in
                    if old.contains(.sourceManagement), !open.contains(.sourceManagement) {
                        // AT-4: Beim Wieder-Sperren verspätete Adress-Rückläufe verwerfen.
                        pendingFocus = nil
                        epgModel?.stop()
                    }
                    if pathHoldsSensitiveRoute, !open.isSuperset(of: old) { dropSensitivePath() }
                }
                .onChange(of: navigationPath.count) { _, count in
                    if count == 0 { pathHoldsSensitiveRoute = false }
                }
                // Alle Drill-in-Ziele hängen HIER an der Shell (B-412) — Karten pushen
                // programmatisch über `navigationPath`, Plus-/Leerzustand-Karte über
                // `NavigationLink(value:)`; beide landen im gemeinsamen `NavigationPath`.
                .navigationDestination(for: TVSettingsRoute.self) { route in
                    gated(route)
                }
        }
        .onChange(of: selectedArea) { _, area in
            if area != .tvProgramme { pendingFocus = nil }
        }
        .onDisappear { pendingFocus = nil }
        // B-905 PR 7b: Außen am NavigationStack — bleibt über jeden Push ins Detail aktiv
        // (ein `.task` am Root-Inhalt wird auf tvOS beim Push abgebrochen). Endet sofort beim Wieder-Sperren.
        .task(id: epgSourcesOffered && isSourceAreaOpen) {
            guard epgSourcesOffered, isSourceAreaOpen, let epgModel, let epgWrite else { return }
            epgModel.attach(container: modelContext.container)
            epgWrite.attach(container: modelContext.container, proceed: parentalControl.sourceWriteProceed)
            epgModel.requestAddressRead()
            await epgModel.observeLiveStreams()
        }
    }

    /// Die sensiblen Bereiche, deren Tor gerade offen ist.
    private var openAreas: Set<ParentalSensitiveArea> {
        Set(ParentalSensitiveArea.allCases.filter { parentalControl.gate(for: $0) == .open })
    }

    private var isSourceAreaOpen: Bool { parentalControl.gate(for: .sourceManagement) == .open }

    /// Hängt ein Ziel an den Pfad der Shell an und merkt sich, ob es sensibel ist.
    private func push(_ route: TVSettingsRoute) {
        if route.sensitiveArea != nil { pathHoldsSensitiveRoute = true }
        navigationPath.append(route)
    }

    private func dropSensitivePath() {
        navigationPath = NavigationPath()
        pathHoldsSensitiveRoute = false
    }

    /// B-906 PR A: Sensible Ziele stehen hinter dem Tor ihres Bereichs; die übrigen (auch „PIN
    /// vergessen?") sind frei. Das Tor am Ziel entscheidet über Sperrseite oder Inhalt.
    @ViewBuilder
    private func gated(_ route: TVSettingsRoute) -> some View {
        if let area = route.sensitiveArea {
            TVParentalSensitiveGate(area: area, onForgotPIN: { push(.forgottenPINReset) }) {
                destination(for: route)
            }
            // Auch `NavigationLink(value:)` (Plus-Karte, Leerzustand) schiebt am Helfer vorbei; das
            // Erscheinen des Ziels ist der verlässliche Zeitpunkt.
            .onAppear { pathHoldsSensitiveRoute = true }
        } else {
            destination(for: route)
        }
    }

    @ViewBuilder
    private func destination(for route: TVSettingsRoute) -> some View {
        switch route {
        case .addSource:
            // B-525 Task 5: echter Flow-Einstieg (3a Typ-Wahl) statt Stub. Die
            // flow-interne Navigation (3a → Formular → 5c/5d) läuft über EIGENE, lokale
            // `.navigationDestination`-Registrierungen an `TVAddSourceTypeScreen`/
            // `TVAddSourceFormScreen` (andere Wert-Typen als `TVSettingsRoute`) — KEINE
            // zweite konkurrierende Registrierung für `TVSettingsRoute` selbst.
            // `onFinish` leert den Pfad komplett (poppt 3a + Formular + Ergebnis auf
            // einen Schlag zurück ins Quellen-Pane), statt Ebene für Ebene zu poppen.
            TVAddSourceTypeScreen(
                epgSourcesOffered: epgSourcesOffered,
                onFinish: { navigationPath = NavigationPath() }
            )
        case .sourceDetail(let sourceID):
            // B-525 Task 7: echtes Quellen-Detail (5a) statt Stub. `navigate` hängt die
            // 6c-Kategorie-Wahl an denselben Shell-Pfad an (identische Closure wie am
            // Quellen-Pane oben). PR 7c (E-07): Programmführer-Zeile wechselt in „TV-Programm“.
            TVSourceDetailScreen(
                sourceID: sourceID,
                epgSourcesOffered: epgSourcesOffered,
                navigate: { push($0) },
                onOpenTVProgramme: {
                    selectedArea = .tvProgramme
                    navigationPath = NavigationPath()
                }
            )
        case .tvProgrammeDetail, .tvProgrammeAdd, .tvProgrammeAddress, .tvProgrammeTransfer:
            tvProgrammeDestination(for: route)
        case .categorySelection(let target):
            // B-525 Task 7: echte Kategorie-Wahl (6c) statt Stub.
            TVCategorySelectionScreen(target: target)
        case .sourceEPG(let sourceID):
            // B-733 PR 6 / B-905 PR 7c (E-08): Programmführer-Unterseite.
            TVSourceEPGScreen(sourceID: sourceID, epgSourcesOffered: epgSourcesOffered)
        case .resetConfirmation, .forgottenPINReset, .legalNotices, .vlcKitLicenseText, .luminaTVLicenseText, .mdblistTransfer:
            secondaryDestination(for: route)
        case .contentOverview, .lockedChannels:
            contentDestination(for: route)
        case .libraryMetadata:
            // B-908 P7-2 (E44): das unveränderte Pane als Unterseite; die Fläche (Ränder, Boden) liefert hier die Shell,
            // weil das Pane sonst nur in der rechten Spalte steht.
            TVSettingsTMDBPane(navigate: { push($0) })
                .padding(.horizontal, Self.horizontalInset)
                .padding(.vertical, Spacing.s48)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .leinwandScreenBackground(colorScheme)
                .focusSection()
        }
    }

    @ViewBuilder
    private func tvProgrammeDestination(for route: TVSettingsRoute) -> some View {
        // B-905 PR 7b/7c: Unterseiten aus „TV-Programm“ (B-412: an der Shell).
        if let epgModel, let epgWrite {
            switch route {
            case .tvProgrammeDetail(let rowID):
                TVEPGSourceDetailScreen(
                    rowID: rowID,
                    model: epgModel,
                    write: epgWrite,
                    navigate: { push($0) },
                    onFinishWithFocus: { pendingFocus = $0 }
                )
            case .tvProgrammeAdd:
                TVEPGSourceAddScreen(write: epgWrite) { createdID in
                    pendingFocus = .afterAdd(createdID)
                }
            case .tvProgrammeAddress(let rowID):
                TVEPGSourceAddressScreen(rowID: rowID, model: epgModel, write: epgWrite)
            case .tvProgrammeTransfer(let rowID):
                CredentialPairingReceiveView(scope: .epgSource(rowID), epgSourcesOffered: epgSourcesOffered)
            default:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private func secondaryDestination(for route: TVSettingsRoute) -> some View {
        switch route {
        case .resetConfirmation:
            TVResetConfirmationScreen()
        case .legalNotices:
            TVLegalNoticesScreen(navigate: { push($0) })
        case .vlcKitLicenseText:
            LicenseTextScreen(title: LegalNoticesText.licenseTextRowTitle, resource: .vlcKit)
        case .luminaTVLicenseText:
            LicenseTextScreen(title: LegalNoticesText.luminaTVLicenseRowTitle, resource: .luminaTV)
        case .forgottenPINReset:
            TVResetConfirmationScreen(isForgottenPIN: true)
        case .mdblistTransfer:
            TVMDBListTransferScreen()
        default:
            EmptyView()
        }
    }

    /// B-906 PR E: Ziele der Seite „Inhalt“. „Gesperrte Sender“ hängt wie alle Ziele an der Shell (B-412).
    @ViewBuilder
    private func contentDestination(for route: TVSettingsRoute) -> some View {
        switch route {
        case .contentOverview:
            // Von „Sperren verwalten“ aufgeschoben, vorgewählt wie die Kachel in den Einstellungen.
            TVContentOverviewScreen(
                entry: .parentalControl, placement: .fullScreen, openLockedChannels: { push(.lockedChannels($0)) }
            )
        case .lockedChannels(let sourceID):
            TVLockedChannelsScreen(sourceID: sourceID)
        default:
            EmptyView()
        }
    }

    /// B-876 PR 5: PIN und Sperren; „PIN vergessen?" führt auf „Lokal löschen" (nur dieses Gerät).
    /// B-906 PR E: „Sperren verwalten“ schiebt die Seite „Inhalt“ auf. (B-908 P7-2: „Inhalt“ ist keine Rail-Seite mehr.)
    private var parentalPane: some View {
        TVSettingsParentalControlPane(
            isFront: navigationPath.isEmpty,
            onForgotPIN: { push(.forgottenPINReset) },
            onManageLocks: { push(.contentOverview) }
        )
    }

    private var splitContent: some View {
        VStack(alignment: .leading, spacing: Spacing.s32) {
            // Eigener Titel: Der Split-View hier ist eine statische Zwei-Spalten-Fläche mit eigenem
            // Geometrie-Vorgabewert (Titelrolle `pageTitle`, Spalte 800).
            Text("Einstellungen")
                .font(TextRole.pageTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .accessibilityAddTraits(.isHeader)

            HStack(alignment: .top, spacing: Self.columnGap) {
                TVSettingsRail(
                    selectedArea: $selectedArea,
                    focusedArea: $focusedRailArea,
                    sourceCount: sources.count,
                    appearanceLabel: appearanceMode.label,
                    epgSourcesOffered: epgSourcesOffered,
                    epgOwnSourceCount: epgOwnSourceCount
                )
                .frame(width: Self.railWidth)

                paneContent(for: selectedArea)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    // Fokusführung Rail ↔ Pane (Handoff „Fokus-Reihenfolge Split-View: Tab-Bar ↕
                    // Rail ↔ Pane"): eigene Fokus-Sektion, damit die Siri-Remote-Richtungstaste
                    // zwischen Rail und Pane sauber springt statt Zeilen quer zu lesen.
                    .focusSection()
            }
        }
        .padding(.horizontal, Self.horizontalInset)
        .padding(.top, Spacing.s48)
        .padding(.bottom, Spacing.s48)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .leinwandScreenBackground(colorScheme)
    }

    /// B-737-Dreierregel (Plan §4): Bereich auf Quellen setzen, den Pfad ERSETZEN statt anhängen
    /// (ein offener Drill-in — etwa die Zurücksetzen-Bestätigung, die auch ohne Quellen erreichbar
    /// ist — läge sonst obenauf einem alten Stapel), und nicht navigieren, solange ein
    /// Import-Vollbild steht (die Anfrage verfällt dann, `AppRouter.consumeAddSourceRequest`).
    private func resolveAddSourceRequest() {
        // B-906 PR A: Der Bereich „Quellen" wird sofort gewählt (die Sperrseite steht dann dort), die
        // Anfrage aber erst bei offenem Tor verbraucht; hinter einem geschlossenen Tor wird nichts
        // gepusht.
        guard router.isAddSourceRequested else { return }
        selectedArea = .sources
        guard isSourceAreaOpen,
              router.consumeAddSourceRequest(isImportPresented: importController.isPresented) else { return }
        pathHoldsSensitiveRoute = true
        navigationPath = NavigationPath([TVSettingsRoute.addSource])
    }

    @ViewBuilder
    private func paneContent(for area: SettingsArea) -> some View {
        switch area {
        case .sources:
            // B-906 PR A: Das Tor „Quellen" umschließt das Pane samt Leerzustand (Q6). `isFront`:
            // Liegt ein Ziel darüber, fragt dieses Tor nicht nach der PIN.
            TVParentalSensitiveGate(
                area: .sourceManagement,
                isFront: navigationPath.isEmpty,
                onForgotPIN: { push(.forgottenPINReset) }
            ) {
                if sources.isEmpty {
                    // Leerzustand 5b ersetzt das Quellen-Pane komplett, solange keine Quelle existiert.
                    TVSettingsEmptyStatePane()
                } else {
                    // B-525 Task 2: echtes Quellen-Pane (Karten, Aktiv-Badge, Add-Karte). Die
                    // `navigate`-Closure hängt Karten-Ziele an den Shell-Pfad an (Button + `.contextMenu`
                    // statt `NavigationLink`, s. `navigationPath`-Doc).
                    TVSettingsSourcesPane(navigate: { push($0) })
                }
            }
        case .tvProgramme:
            tvProgrammePane
        case .library:
            // B-908 P7-2: Zeilen pushen auf Bestehendes; `isFront` bringt den Fokus nach der Menü-Taste zurück.
            TVSettingsLibraryPane(isFront: navigationPath.isEmpty, navigate: { push($0) })
        case .search, .playback, .appearance, .iCloud:
            generalPane(for: area)
        case .parentalControl:
            parentalPane
        case .about:
            TVSettingsAboutPane(navigate: { push($0) })
        case .reset:
            TVSettingsResetPane(navigate: { push($0) })
        }
    }

    @ViewBuilder
    private var tvProgrammePane: some View {
        // B-905 PR 7b (V-02): hinter demselben Jugendschutz-Tor wie „Quellen“.
        if let epgModel, let epgWrite {
            TVParentalSensitiveGate(
                area: .sourceManagement,
                isFront: navigationPath.isEmpty,
                onForgotPIN: { push(.forgottenPINReset) },
                content: {
                    TVSettingsTVProgrammePane(
                        model: epgModel,
                        write: epgWrite,
                        isFront: navigationPath.isEmpty,
                        pendingFocus: $pendingFocus,
                        focusedRailArea: $focusedRailArea,
                        isActiveVisit: { selectedArea == .tvProgramme && navigationPath.isEmpty && isSourceAreaOpen },
                        navigate: { push($0) }
                    )
                }
            )
        }
    }

    @ViewBuilder
    private func generalPane(for area: SettingsArea) -> some View {
        switch area {
        case .search:
            TVSettingsSearchPane()
        case .playback:
            TVSettingsPlaybackPane()
        case .appearance:
            TVSettingsAppearancePane()
        case .iCloud:
            TVSettingsiCloudPane()
        default:
            EmptyView()
        }
    }
}
