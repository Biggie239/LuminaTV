import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// Quellen-Pane des tvOS-Split-Views (B-525 Task 2, Handoff „Bereichs-Panes → Quellen (1a)"):
/// Eine Karte je Quelle plus gestrichelte Karte zum Hinzufügen. Ersetzt den `.sources`-Platzhalter.
/// `TVSettingsSplitView.paneContent(for:)` für den nicht-leeren Fall (der Leerzustand bleibt
/// `TVSettingsEmptyStatePane`, Task 1).
/// Karten-Tap → `TVSettingsRoute.sourceDetail(id)`
/// (Stub, Task 7) über die `navigate`-Closure der Shell (Button + `.contextMenu`, weil `.contextMenu`
/// an `NavigationLink`-Zeilen NICHT feuert — B-426); Plus-Karte → `TVSettingsRoute.addSource` (Stub,
/// Task 5) als reguläres `NavigationLink(value:)`. Gedrückt halten öffnet ein `.contextMenu`
/// (Aktivieren/Aktualisieren/Löschen); Löschen läuft über den 6a-Alert (Handoff
/// „Lösch-Bestätigungen (6a/6b)", B-525 Task 8): „Abbrechen" (`role: .cancel`) zuerst deklariert
/// und damit vorfokussiert, die destruktive Aktion darunter. Ist die zu löschende Quelle die
struct TVSettingsSourcesPane: View {
    /// Hängt ein Karten-Ziel an den `NavigationStack`-Pfad der Shell an (B-525 Task 2) —
    /// programmatisch statt `NavigationLink`, damit die Karte ein `Button` mit `.contextMenu` sein
    /// kann. Wird von `TVSettingsSplitView` gereicht.
    let navigate: (TVSettingsRoute) -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Environment(SourceSwitchCoordinator.self) private var sourceSwitchCoordinator
    @Environment(ImportFlowController.self) private var importController
    @Environment(ParentalControlModel.self) private var parentalControl
    @Query(sort: [SortDescriptor(\Source.createdAt)]) private var sources: [Source]
    /// Geräte-lokale aktive Quelle — dieselbe `UserDefaults`-Fläche wie im iOS-Formular
    /// (`SourceManagementRows`) und den Tab-Content-Views (`ActiveSourceStore.resolved`).
    @AppStorage(ActiveSourceStore.defaultsKey) private var activeSourceIDRaw: String = ""
    /// B-773/B-774: dieselbe Schwelle wie auf dem iPhone, ab Werk aus.
    @AppStorage(AutoRefreshSetting.key) private var autoRefreshThresholdRaw = AutoRefreshThreshold.default.rawValue
    @State private var sourcePendingDeletion: Source?
    @State private var errorMessage: String?

    /// Spaltenabstand nach der Pane-Schablone (`TVSettingsResetPane`, R10b-7a).
    private static let columnSpacing: CGFloat = Spacing.s16
    /// Plus-Karte: Strichstärke und Strichmuster der gestrichelten Umrandung.
    private static let dashStyle = StrokeStyle(lineWidth: 3, dash: [10, 8]) // raster-ausnahme: Linienmaß, kein Abstand

    private var activeSourceID: UUID? {
        let committed = UUID(uuidString: activeSourceIDRaw)
        return sourceSwitchCoordinator.effectiveSourceID(committedSourceID: committed)
    }

    private var autoRefreshThreshold: AutoRefreshThreshold {
        AutoRefreshThreshold(rawValue: autoRefreshThresholdRaw) ?? .default
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Self.columnSpacing) {
                sectionCaption

                // B-728: macht einen still verweigerten Start (laufender/unvollständiger Reset) sichtbar.
                if let reason = importController.lastStartRefusal?.reason
                    ?? sourceSwitchCoordinator.lastStartRefusal?.reason {
                    ResetBlockedStartBanner(reason: reason)
                }

                ForEach(sources) { source in
                    TVSettingsSourceCard(
                        source: source,
                        isActive: source.id == activeSourceID,
                        onOpenDetail: { navigate(.sourceDetail(source.id)) },
                        onActivate: { activate(source) },
                        onDelete: { sourcePendingDeletion = source }
                    )
                }

                addSourceCard
                autoRefreshCaption
                ForEach(AutoRefreshThreshold.allCases) { threshold in
                    autoRefreshRow(for: threshold)
                }
                autoRefreshFootnote
                footnote
            }
            // Der Innenabstand bleibt, obwohl der Fokus seit B-754 nicht mehr anhebt: Er bewahrt den
            // vollstaendigen Radius samt Fokusrand an beiden Raendern der ScrollView. Ob er in
            // dieser Hoehe noch noetig ist, klaert die Geraeteabnahme.
            .padding(.horizontal, Spacing.s32)
            .padding(.bottom, Spacing.s24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .alert("Quelle löschen?", isPresented: deletionBinding) {
            // Handoff 6a: „Abbrechen" zuerst deklariert (tvOS fokussiert die erstdeklarierte
            // Aktion vor) — destruktive Aktion darunter, NIE vorfokussiert.
            Button("Abbrechen", role: .cancel) { sourcePendingDeletion = nil }
            Button("Löschen", role: .destructive, action: deleteSource)
        } message: {
            deletionAlertMessage
        }
        .alert("Löschen fehlgeschlagen", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func activate(_ source: Source) {
        // B-906 PR A: Berechtigung unmittelbar vor dem Wechsel (Tor des Quellen-Panes).
        guard let authorization = parentalControl.authorization(for: .sourceManagement) else { return }
        let committed = UUID(uuidString: activeSourceIDRaw)
        sourceSwitchCoordinator.request(
            authorization: authorization,
            target: SourceSnapshot(copying: source),
            committedSourceID: committed,
            container: modelContext.container
        )
    }

    /// Section-Caption „QUELLEN" (`TextRole.small`, `smallTracking`, Versalien; R10b-7a) — führt die
    /// Karten-Spalte an, spiegelt den Sektions-Titel-Stil des Handoffs für alle Bereichs-Panes.
    private var sectionCaption: some View {
        Text("Quellen")
            .font(TextRole.small.font)
            .tracking(TextRole.smallTracking)
            .textCase(.uppercase)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
    }

    /// Gestrichelte Plus-Karte (Text primär, Rand `controlOutline`, E8; Radius `Radius.tv.surface`,
    /// 3 pt gestrichelter Rand) — führt in den (noch gestubbten) Add-Flow.
    private var addSourceCard: some View {
        NavigationLink(value: TVSettingsRoute.addSource) {
            HStack(spacing: Spacing.s20) {
                Text("+")
                    .font(TextRole.rowTitle.font)
                Text("Quelle hinzufügen")
                    .font(TextRole.lineTitle.font)
            }
            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            .padding(.horizontal, Spacing.s40)
            .padding(.vertical, Spacing.s24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Radius.tv.surface)
                    .strokeBorder(
                        DesignTokens.controlOutline(for: colorScheme),
                        style: Self.dashStyle
                    )
            )
        }
        // Fokus über den Hausstil, wie bei allen anderen fokussierbaren Elementen dieser Task
        // (B-516; Begründung korrigiert in B-754 — die alte Fassung berief sich darauf, `.plain`
        // unterdrücke den Fokusschein, was auf tvOS 27 nicht mehr zutrifft).
        .tvActionRowButtonStyle()
        .accessibilityLabel(Text("Quelle hinzufügen"))
        .accessibilityHint(Text("Startet die Einrichtung einer neuen Quelle."))
    }

    /// B-773/B-774: eigene Überschrift, weil hier — wie beim Startverhalten in
    /// `TVSettingsPlaybackPane` — eine Wahl aus fünf Stufen beginnt, kein weiterer Schalter.
    private var autoRefreshCaption: some View {
        Text("Automatische Aktualisierung")
            .font(TextRole.small.font)
            .tracking(TextRole.smallTracking)
            .textCase(.uppercase)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .padding(.top, Spacing.s12)
    }

    /// B-773/B-774: Muster `TVSettingsPlaybackPane.bufferRow` — Haken rechtsbündig als
    /// Zustandssignal in Text primär (Zustand nie ausschließlich über Farbe).
    private func autoRefreshRow(for threshold: AutoRefreshThreshold) -> some View {
        let isSelected = autoRefreshThreshold == threshold
        return Button {
            autoRefreshThresholdRaw = threshold.rawValue
        } label: {
            TVSelectionRowLabel(title: Text(Self.label(for: threshold)), isSelected: isSelected)
        }
        .tvActionRowButtonStyle()
        .accessibilityLabel(Text(Self.label(for: threshold)))
        .accessibilityValue(isSelected ? Text("Ausgewählt") : Text(""))
        // Dieselbe Grenze wie die sichtbare Fußnote darunter, nur kürzer gefasst (Lehre aus
        // `TVSettingsPlaybackPane.bufferRow`: Ansage und sichtbarer Text dürfen nicht auseinanderlaufen).
        .accessibilityHint(Text("Gilt für die aktive Quelle beim Öffnen der App und beim Quellenwechsel, nur im WLAN."))
    }

    /// Wortlaut identisch zu `SettingsAutoRefreshSection.footnote` (iOS) — Produktentscheidung
    /// aus Plan §3.3, beide Plattformen tragen ihre Oberflächentexte selbst.
    private var autoRefreshFootnote: some View {
        Text(
            "Fragt beim Öffnen der App und beim Quellenwechsel, ob die aktive Quelle aktualisiert werden soll, wenn sie älter ist als die gewählte Zeit. Nur im WLAN."
        )
        .font(TextRole.meta.font)
        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        .padding(.horizontal, Spacing.s40)
        .accessibilityElement(children: .combine)
    }

    /// Bedien-Fußnote (Handoff: 25 pt, Tertiärfarbe — es gibt keinen eigenen Tertiär-Token,
    /// `secondaryText` ist der nächstliegende bestehende `DesignTokens`-Wert).
    private var footnote: some View {
        Text("Auswählen: Details öffnen · Gedrückt halten: Aktivieren oder Löschen")
            .font(TextRole.meta.font)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
    }

    private var deletionBinding: Binding<Bool> {
        Binding(get: { sourcePendingDeletion != nil }, set: { if !$0 { sourcePendingDeletion = nil } })
    }

    /// 6a-Alert-Text (Handoff „Lösch-Bestätigungen (6a/6b)“): der Zusatzsatz zum Bühne/Entdecken-
    /// Reset erscheint NUR, wenn `sourcePendingDeletion` die AKTIVE Quelle ist (`activeSourceID`-
    /// Vergleich, dieselbe Auflösung wie oben) — keine neue Reset-Logik, nur der ehrliche Text dazu.
    @ViewBuilder
    private var deletionAlertMessage: some View {
        if let sourcePendingDeletion, sourcePendingDeletion.id == activeSourceID {
            Text("""
            Kanäle, Favoriten, Weiterschauen-Fortschritte und gespeicherte Zugangsdaten dieser \
            Quelle werden entfernt — auf allen Geräten und endgültig. Diese Quelle ist \
            aktuell aktiv — Start-Bühne und Entdecken setzen sich danach automatisch zurück.
            """)
        } else {
            Text("Kanäle, Favoriten, Weiterschauen-Fortschritte und gespeicherte Zugangsdaten dieser Quelle werden entfernt — auf allen Geräten und endgültig.")
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    }

    /// Identische Lösch-Sequenz wie das iOS-Formular — beide rufen den Quellen-Schreibtrichter auf
    /// (`SourceMutationFunnel.delete`, Plan 9b).
    private func deleteSource() {
        guard let source = sourcePendingDeletion else { return }
        let id = source.id
        let credentialRef = source.credentialRef
        sourcePendingDeletion = nil
        let funnel = SourceWriteJobs.funnel(parental: parentalControl, container: modelContext.container)
        Task {
            switch await funnel.delete(sourceID: id, credentialHint: credentialRef) {
            case .removed, .alreadyMissing:
                break
            case .refused, .failed:
                // Sanitierter Text statt `error.localizedDescription` (ADR 0002), identisch zum iOS-Pfad.
                errorMessage = String(localized: "Die Quelle konnte nicht gelöscht werden. Bitte versuche es erneut.")
            }
        }
    }

    /// B-773/B-774: dieselben Texte wie auf dem iPhone (`SettingsAutoRefreshSection.label(for:)`)
    /// — bewusst dupliziert wie `TVSettingsPlaybackPane.label(for:)`, weil beide Plattformen ihre
    /// Oberflächentexte in diesem Projekt selbst tragen.
    static func label(for threshold: AutoRefreshThreshold) -> LocalizedStringKey {
        switch threshold {
        case .off: "Aus"
        case .hours24: "24 Stunden"
        case .days2: "2 Tage"
        case .days4: "4 Tage"
        case .days7: "7 Tage"
        }
    }
}

// `TVSettingsSourceCard` liegt seit B-728 in einer eigenen Datei (SwiftLint `file_length`).
// `SourceKind.displayLabel` wird dort aus `SourceManagementSection.swift` (paketweit `internal`)
// wiederverwendet — EINE Pflegestelle, keine tvOS-Kopie (B-525).
