// Nur iPhone/iPad: Die Quellenverwaltung hängt an `SettingsSourcesPage` (iOS-Ziel); Apple TV nutzt
// `TVSettingsSourcesPane`. Der Compiler belegt die Unerreichbarkeit auf tvOS (R12 PR B).
#if os(iOS)
import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// Quellen-Verwaltung fürs Einstellungen-Formular (Phase 4.4, B-403)
/// — löst `SourceListView` + `AddSourceView` als
/// primären Einstieg ab (deren eigentliches Löschen inkl. pbxproj-Referenzen folgt in Task 7, sobald
/// die alten Sheet-Aufrufer aus `AppRootView` raus sind). Zwei `Section`s, einbettbar in ein
/// `Form`/eine `List`: die Zeilen selbst und der „Quelle hinzufügen"-Einstieg darunter.
/// Unterseiten werden GEPUSHT (`navigationDestination`), nie als Sheet — B-403 ist strukturell
/// dagegen (tvOS-Sheets sind für dieses Formular kaputt: falsche Dimensionen, verdeckte Controls).
///
/// B-412: Die drei Navigations-Ziele (Hinzufügen/Bearbeiten/Kanäle) werden NICHT mehr von dieser
/// Section selbst als `.navigationDestination` getragen — die Section (und alles darunter) steckt
/// im `Form` von `SettingsSourcesPage`, also einem lazy Container; ein `.navigationDestination`, das an
/// Zeilen-/Section-Inhalt INNERHALB eines `Form`/`List` hängt, wird laut Apple künftig ignoriert.
/// Die drei `@State`-Zustände wandern deshalb als Bindings zum Aufrufer (`SettingsSourcesPage`), der sie
/// am `Form` selbst registriert (außerhalb von dessen lazy Zeilen-Closure) — Verhalten identisch,
/// nur der Ort der Registrierung ändert sich.
struct SourceManagementSection: View {
    @Binding var isAddingSource: Bool
    /// B-520: Einstieg „Auf Apple TV übertragen" (s. `SourceManagementRows`).
    @Binding var isPresentingCredentialTransfer: Bool
    @Binding var editingSource: Source?
    @Binding var channelsSource: Source?

    var body: some View {
        SourceManagementRows(
            isAddingSource: $isAddingSource,
            isPresentingCredentialTransfer: $isPresentingCredentialTransfer,
            editingSource: $editingSource,
            channelsSource: $channelsSource
        )
    }
}

/// Die eigentlichen Zeilen — B-440 „Quelle = Space": ALLE Quellen (kein Profil-Scoping mehr), die
/// aktive Quelle ist markiert und per Zeilen-Aktion umschaltbar. Kein separater Screen (Design).
private struct SourceManagementRows: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(ImportFlowController.self) private var importController
    @Environment(SourceSwitchCoordinator.self) private var sourceSwitchCoordinator
    @Environment(ParentalControlModel.self) private var parentalControl
    @Environment(\.colorScheme) private var colorScheme
    @Query(sort: [SortDescriptor(\Source.createdAt)]) private var sources: [Source]
    /// Geräte-lokale aktive Quelle — Umschalter der App (kein Vermischen). Setzen aktiviert sofort.
    @AppStorage("activeSourceID") private var activeSourceIDRaw: String = ""

    /// Von `SourceManagementSection` durchgereichte Bindings (B-412) — der eigentliche
    /// `.navigationDestination` sitzt am `Form` in `SettingsSourcesPage`, nicht hier.
    @Binding var isAddingSource: Bool
    @Binding var isPresentingCredentialTransfer: Bool
    @Binding var editingSource: Source?
    @Binding var channelsSource: Source?
    @State private var sourcePendingDeletion: Source?
    @State private var errorMessage: String?

    /// Aufgelöste aktive Quelle (gespeicherte Wahl gültig → bleibt, sonst älteste, sonst nil) —
    /// treibt die „aktiv"-Markierung, konsistent mit den Tab-Reads (`ActiveSourceStore.resolved`).
    private var activeSourceID: UUID? {
        let committed = UUID(uuidString: activeSourceIDRaw)
        return sourceSwitchCoordinator.effectiveSourceID(committedSourceID: committed)
    }

    var body: some View {
        // Keine Abschnittsüberschrift: Die Seite trägt „Quellen“ bereits als Titel im Inhalt; die gleichlautende
        // Überschrift darunter war doppelt (Nutzerentscheid 2026-12-05, R10a-3).
        Section {
            // B-728: Import/Quellenwechsel verweigern still, solange ein Reset läuft oder
            // unvollständig ist — dieser Hinweis macht den Grund sichtbar.
            if let reason = importController.lastStartRefusal?.reason
                ?? sourceSwitchCoordinator.lastStartRefusal?.reason {
                ResetBlockedStartBanner(reason: reason)
            }

            if sources.isEmpty {
                ContentUnavailableView {
                    Label("Keine Quellen", systemImage: "tray")
                } description: {
                    Text("Füge über „Quelle hinzufügen“ eine M3U-Playlist oder einen Xtream-Zugang hinzu.")
                }
            } else {
                ForEach(sources) { source in
                    SourceRow(
                        source: source,
                        isActive: source.id == activeSourceID,
                        onActivate: { activate(source) },
                        onEdit: { editingSource = source },
                        onRefresh: { refresh(source) },
                        onDelete: { sourcePendingDeletion = source },
                        onShowChannels: { channelsSource = source }
                    )
                }
            }

            Button {
                isAddingSource = true
            } label: {
                SettingsActionRowLabel(title: "Quelle hinzufügen", leadingSymbol: "plus")
            }
            .leinwandFocusableButtonStyle()
            .settingsActionRowInsets()
            .accessibilityLabel(Text("Quelle hinzufügen"))

            // B-520: Sender-Einstieg — die Apple TV ist in dieser Kopplung die EMPFANGENDE Seite
            // (Einstieg dafür in `SourceEditView`, `#if os(tvOS)`, Task 7).
            Button {
                isPresentingCredentialTransfer = true
            } label: {
                SettingsActionRowLabel(title: "Auf Apple TV übertragen", leadingSymbol: "qrcode.viewfinder")
            }
            .leinwandFocusableButtonStyle()
            .settingsActionRowInsets()
            .accessibilityLabel(Text("Zugangsdaten auf Apple TV übertragen"))
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
        .confirmationDialog(
            "Quelle löschen?",
            isPresented: deletionBinding,
            titleVisibility: .visible
        ) {
            Button("Löschen", role: .destructive, action: deleteSource)
            Button("Abbrechen", role: .cancel) { sourcePendingDeletion = nil }
        } message: {
            Text("Kanäle, Favoriten, Weiterschauen-Fortschritte und gespeicherte Zugangsdaten dieser Quelle werden entfernt — auf allen Geräten und endgültig.")
        }
        .alert("Löschen fehlgeschlagen", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func activate(_ source: Source) {
        // B-906 PR A: Berechtigung unmittelbar vor dem Wechsel; ohne offenes Tor passiert nichts
        // (das Tor der Seite zeigt dann die Sperrseite).
        guard let authorization = parentalControl.authorization(for: .sourceManagement) else { return }
        let committed = UUID(uuidString: activeSourceIDRaw)
        sourceSwitchCoordinator.request(
            authorization: authorization,
            target: SourceSnapshot(copying: source),
            committedSourceID: committed,
            container: modelContext.container
        )
    }

    private var deletionBinding: Binding<Bool> {
        Binding(get: { sourcePendingDeletion != nil }, set: { if !$0 { sourcePendingDeletion = nil } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    /// „Aktualisieren" (Bestand-Verhalten via `ImportFlowController`, Task 5): kein manueller
    /// Import-Aufruf mehr wie im alten `SourceListContent.refresh` — der Controller zeigt sein
    /// eigenes blockierendes Overlay (`ImportProgressScreen`, Verdrahtung Task 7) mit Fortschritt,
    /// Abbruch und Zusammenfassung; ein Doppel-Tap ist dort bereits abgefangen (`start` ist ein
    /// No-op, solange ein Lauf aktiv ist).
    private func refresh(_ source: Source) {
        importController.start(source: SourceSnapshot(copying: source), container: modelContext.container)
    }

    private func deleteSource() {
        guard let source = sourcePendingDeletion else { return }
        let id = source.id
        let credentialRef = source.credentialRef
        sourcePendingDeletion = nil
        let funnel = SourceWriteJobs.funnel(parental: parentalControl, container: modelContext.container)
        Task {
            // B-906 PR A (Plan 9b): Zeile, Secret und Cache löscht allein der Trichter; Referenz und
            // Freigabe werden im Tor ausgewertet. `alreadyMissing` heißt: Ziel erreicht.
            switch await funnel.delete(sourceID: id, credentialHint: credentialRef) {
            case .removed, .alreadyMissing:
                break
            case .refused, .failed:
                // Statischer, sanitierter Text statt `error.localizedDescription` (ADR 0002).
                errorMessage = String(localized: "Die Quelle konnte nicht gelöscht werden. Bitte versuche es erneut.")
            }
        }
    }
}

/// Einzelne Zeile: Name, Typ-Badge, kind-getrennte Kanalzahlen, „Zuletzt aktualisiert" und
/// Warte-Badge (Muster `SourceRow` in `SourceListView`, Bestand). Ein Tap öffnet einen
/// `confirmationDialog` mit den Aktionen (inkl. „Als aktive Quelle", B-440) statt `.swipeActions`.
/// „Kanäle anzeigen" ist der einzige verbliebene Navigationsweg zu
/// `SourceChannelListView` (Favoriten-Toggle), seit `SourceListView` entfernt wurde — gepusht via
/// `navigationDestination`, nie als Sheet (B-403). B-412: der Push selbst wird über `onShowChannels`
/// nach oben gereicht (`SourceManagementRows` → `channelsSource`), diese Zeile hält dafür keinen
/// eigenen `@State` mehr — sie steckt als `ForEach`-Inhalt in einem `Form`, ein hier registrierter
/// `.navigationDestination` läge in lazy Zeilen-Content.
private struct SourceRow: View {
    let source: Source
    /// B-440: diese Quelle ist die aktive (markiert). Die Zeilen-Aktion „Als aktive Quelle" wird
    /// nur angeboten, wenn sie es NICHT ist.
    let isActive: Bool
    let onActivate: () -> Void
    let onEdit: () -> Void
    let onRefresh: () -> Void
    let onDelete: () -> Void
    let onShowChannels: () -> Void
    @Environment(\.modelContext) private var modelContext
    @Environment(ImportFlowController.self) private var importController
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var liveCount = 0
    @State private var vodCount = 0
    @State private var seriesCount = 0
    /// B-623: Der lokale Zeitstempel ist selbst der Datenfluss und trifft erst nach dem tatsächlichen
    /// `markRefreshed`-Schreiben ein — auch wenn ein anderer Fenster-Import vorher noch das Tor hält.
    @Query private var sourceMetadata: [CachedSourceMeta]
    /// B-301: CloudKit und iCloud Keychain syncen unabhängig — die Quelle kann vor ihrem Secret
    /// ankommen. Probe = ein lokaler Keychain-Read beim Erscheinen + nach jedem Import-Ende.
    @State private var isWaitingForCredentials = false
    @State private var isPresentingActions = false
    init(
        source: Source,
        isActive: Bool,
        onActivate: @escaping () -> Void,
        onEdit: @escaping () -> Void,
        onRefresh: @escaping () -> Void,
        onDelete: @escaping () -> Void,
        onShowChannels: @escaping () -> Void
    ) {
        self.source = source
        self.isActive = isActive
        self.onActivate = onActivate
        self.onEdit = onEdit
        self.onRefresh = onRefresh
        self.onDelete = onDelete
        self.onShowChannels = onShowChannels
        let sourceID = source.id
        _sourceMetadata = Query(
            filter: #Predicate<CachedSourceMeta> { $0.sourceID == sourceID },
            sort: [SortDescriptor(\CachedSourceMeta.lastRefreshedAt, order: .reverse)]
        )
    }
    var body: some View {
        Button {
            isPresentingActions = true
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: Spacing.s4) {
                    nameAndBadge
                    Text(countsText)
                        .font(.caption)
                        .foregroundStyle(secondaryLineStyle)
                    Text(lastRefreshedText)
                        .font(.caption2)
                        .foregroundStyle(secondaryLineStyle)
                    // B-892: Laufzeit laut Anbieter, nur Xtream mit bekanntem Datum.
                    if let subscription = SubscriptionMetaLookup.status(kind: source.kind, metas: sourceMetadata) {
                        SubscriptionExpiryLine(status: subscription)
                    }
                    if isWaitingForCredentials {
                        // iPhone/iPad: Die Zugangsdaten treffen per iCloud-Keychain-Sync ein. Die Direkteingabe
                        // auf dem Apple TV (B-517) liegt in `TVSettingsSourcesPane`, nicht hier.
                        // B-898 R10a-3 (N3): Zustand neutral über Symbol und Text, kein Orange.
                        Label("Wartet auf iCloud-Zugangsdaten…", systemImage: "icloud.and.arrow.down")
                            .font(.caption)
                            .foregroundStyle(secondaryLineStyle)
                    }
                }
                Spacer()
                // B-440: „aktiv"-Markierung — die App zeigt genau diese Quelle in allen Tabs.
                if isActive {
                    Label("Aktive Quelle", systemImage: "checkmark.circle.fill")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(activeMarkStyle)
                        .font(.title3)
                }
            }
            .contentShape(Rectangle())
        }
        .sourceRowButtonStyle()
        .accessibilityElement(children: .combine)
        .accessibilityValue(isActive ? Text("Aktive Quelle") : Text(""))
        .accessibilityHint(Text("Als aktive Quelle wählen, Kanäle anzeigen, Aktualisieren, Bearbeiten oder Löschen"))
        .confirmationDialog(source.displayName, isPresented: $isPresentingActions, titleVisibility: .visible) {
            if !isActive {
                Button("Als aktive Quelle verwenden", action: onActivate)
            }
            Button("Kanäle anzeigen", action: onShowChannels)
            Button("Aktualisieren", action: onRefresh)
            Button("Bearbeiten", action: onEdit)
            Button("Löschen", role: .destructive, action: onDelete)
            Button("Abbrechen", role: .cancel) {}
        }
        // Zählt beim Erscheinen (id-Wechsel von „nichts" auf den
        // Startwert löst den Task auch beim ersten Erscheinen aus) und erneut, sobald ein
        // Import-Lauf endet (`isPresented` → false). Global statt pro-Zeile getriggert (anders
        // als der alte `isRefreshing`-Ansatz in `SourceListView`): das Overlay blockiert
        // währenddessen ohnehin den ganzen Bildschirm, welche Quelle konkret lief, ist für den
        // günstigen Re-Count nicht nötig zu wissen.
        .task(id: importController.isPresented) {
            guard !importController.isPresented else { return }
            await updateCounts()
            updateCredentialPresence()
        }
    }
    /// Name und Typ-Badge nebeneinander: Abstände von der Skala (B-898 R10a-3).
    @ViewBuilder
    private var nameAndBadge: some View {
        // Ab Bedienungshilfe-Schrift steht der Typ-Chip unter dem Namen, sonst würde er gekürzt („M3U-Pl…“).
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Spacing.s4))
            : AnyLayout(HStackLayout(spacing: Spacing.s8))
        layout {
            Text(source.displayName)
                .font(.body.weight(.semibold))
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            typeBadge
        }
    }

    /// Farbe der Nebenzeilen: Rolle „Text sekundär“.
    private var secondaryLineStyle: AnyShapeStyle {
        AnyShapeStyle(DesignTokens.secondaryText(for: colorScheme))
    }

    /// Häkchen der aktiven Quelle: Text primär (E8, N6).
    private var activeMarkStyle: AnyShapeStyle {
        AnyShapeStyle(DesignTokens.primaryText(for: colorScheme))
    }

    private var typeBadge: some View {
        // Chip-Bauform wie `SubscriptionTrialBadge`, Abstände von der Skala.
        Text(source.kind.displayLabel)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .padding(.horizontal, Spacing.s8)
            .padding(.vertical, Spacing.s4)
            // Fläche 2: `chipFill` ist dieselbe Rolle wie die Zeilenfläche und bliebe auf ihr unsichtbar.
            .background(Capsule().fill(DesignTokens.surface2(for: colorScheme)))
    }
    /// Fertiger `String` statt roher Zahlen-Interpolation im `Text("...")`-Literal (iOS-26-Warning,
    /// siehe Bestand-`SourceRow.subtitle`) — `formatted()` lokalisiert jede Zahl einzeln.
    private var countsText: String {
        let live = liveCount.formatted()
        let vod = CountedText.movies(vodCount)
        let series = CountedText.series(seriesCount)
        return String(localized: "\(String(live)) Live · \(String(vod)) · \(String(series))")
    }
    /// Bestands-Geräte hatten vor B-409 bereits `CachedChannel`-Zeilen, aber
    /// noch KEINEN `CachedSourceMeta`-Eintrag (der wird erst beim NÄCHSTEN Import geschrieben) —
    /// ohne diese Unterscheidung zeigte die Zeile „Noch nie aktualisiert", obwohl die Quelle
    /// erkennbar schon (irgendwann, vor der Umstellung) importiert wurde. `nil` + vorhandene
    /// lokale Kanäle → „unbekannt" statt der irreführenden Erst-Import-Meldung; heilt sich beim
    /// nächsten Refresh von selbst (dann schreibt `ChannelCacheRepository.markRefreshed` den
    /// Meta-Eintrag). `nil` + keine Kanäle bleibt echt „Noch nie aktualisiert".
    private var lastRefreshedText: String {
        guard let lastRefreshedAt else {
            let hasLocalChannels = liveCount + vodCount + seriesCount > 0
            return hasLocalChannels
                ? String(localized: "Zuletzt aktualisiert: unbekannt")
                : String(localized: "Noch nie aktualisiert")
        }
        return String(localized: "Zuletzt aktualisiert \(String(lastRefreshedAt.formatted(.relative(presentation: .named))))")
    }
    /// Der neueste Wert gewinnt auch bei historischen Duplikaten; der Platzhalter steht für
    /// „noch nie" und darf nicht als sehr alter Zeitpunkt in der Oberfläche erscheinen.
    private var lastRefreshedAt: Date? {
        guard let stamp = sourceMetadata.first?.lastRefreshedAt,
              stamp != CachedSourceMeta.neverRefreshed else { return nil }
        return stamp
    }
    private func updateCredentialPresence() {
        guard let credentialRef = source.credentialRef else {
            isWaitingForCredentials = false
            return
        }
        isWaitingForCredentials = (try? SourceCredentialStore.live().load(credentialRef: credentialRef)) == nil
    }
    private func updateCounts() async {
        let cache = ChannelCacheRepository.make(modelContainer: modelContext.container)
        let sourceID = source.id
        liveCount = (try? await cache.channelCount(sourceID: sourceID, kind: .live)) ?? 0
        vodCount = (try? await cache.channelCount(sourceID: sourceID, kind: .vod)) ?? 0
        seriesCount = (try? await cache.channelCount(sourceID: sourceID, kind: .series)) ?? 0
    }
}
#endif
