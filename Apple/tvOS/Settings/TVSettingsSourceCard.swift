import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// Einzelne Quellen-Karte (Handoff 1a): Aktiv-Punkt links (gefüllt bzw. leerer Ring, ohne Schein),
/// Name + Meta-Zeile in der Mitte, AKTIV-Badge rechts, sofern aktiv. Ein `Button` (kein
/// `NavigationLink`), dessen Tap `onOpenDetail` auslöst — nur so feuert das `.contextMenu`
/// (Gedrückt halten: Aktivieren/Aktualisieren/Löschen) zuverlässig (B-426, Muster
/// `CatalogGridScreen`/`LiveListScreen`).
///
/// Eigene Datei seit B-728 (Trennung von `TVSettingsSourcesPane.swift`, SwiftLint
/// `file_length`) — reine Verschiebung, kein Verhaltensunterschied.
struct TVSettingsSourceCard: View {
    let source: Source
    /// B-440: diese Quelle ist die aktive (markiert). „Als aktive Quelle verwenden" erscheint im
    /// Kontextmenü nur, wenn sie es NICHT ist.
    let isActive: Bool
    /// Tap-Aktion: navigiert zum Quellen-Detail (die Shell hängt die Route an ihren Pfad an).
    let onOpenDetail: () -> Void
    let onActivate: () -> Void
    let onDelete: () -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(ImportFlowController.self) private var importController
    @Environment(\.colorScheme) private var colorScheme
    @State private var liveCount = 0
    @State private var vodCount = 0
    @State private var seriesCount = 0
    /// B-623: Direkte Beobachtung der lokalen Meta-Zeile statt eines einmaligen Reads beim
    /// Overlay-Schließen; so erreicht auch ein verzögertes Schreiben die Karte zuverlässig.
    @Query private var sourceMetadata: [CachedSourceMeta]
    /// B-301/B-517: CloudKit und iCloud Keychain syncen unabhängig — die Quelle kann vor ihrem
    /// Secret ankommen (bzw. auf Apple TV nie, siehe B-517-Hinweis unten).
    @State private var isWaitingForCredentials = false
    /// Geräte-lokale Revision (B-525 Task 7): dieselbe `AppStorage`-Fläche wie
    /// `TVSourceDetailScreen.credentialRevision` — erhöht sich, sobald der Detail-Screen dort ein
    /// Secret übernimmt (`receiveCredential`). Ohne diesen Recheck blieb die Karte „Zugangsdaten
    /// eingeben" zeigen, bis irgendein Import-Lauf `updateCredentialPresence()` erneut auslöste
    /// (Stale-State-Fix, s. `.task(id: credentialRevision)` unten).
    @AppStorage("sourceCredentialRevision") private var credentialRevision = 0

    /// Seitenlänge des Aktiv-Punkts.
    private static let dotSide: CGFloat = 16 // raster-ausnahme: Zeichengröße, kein Abstand

    init(
        source: Source,
        isActive: Bool,
        onOpenDetail: @escaping () -> Void,
        onActivate: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.source = source
        self.isActive = isActive
        self.onOpenDetail = onOpenDetail
        self.onActivate = onActivate
        self.onDelete = onDelete
        let sourceID = source.id
        _sourceMetadata = Query(
            filter: #Predicate<CachedSourceMeta> { $0.sourceID == sourceID },
            sort: [SortDescriptor(\CachedSourceMeta.lastRefreshedAt, order: .reverse)]
        )
    }

    var body: some View {
        // Button (nicht NavigationLink) + `.contextMenu` (B-426): an NavigationLink-Zeilen feuert
        // `.contextMenu` nicht — die Navigation läuft deshalb programmatisch über `onOpenDetail`.
        Button(action: onOpenDetail) {
            cardContent
                .contentShape(Rectangle())
        }
        .tvActionRowButtonStyle()
        .contextMenu {
            if !isActive {
                Button("Als aktive Quelle verwenden", action: onActivate)
            }
            Button("Aktualisieren", action: refresh)
            Button("Löschen", role: .destructive, action: onDelete)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(source.displayName))
        .accessibilityValue(isActive ? Text("Aktive Quelle") : Text(""))
        .accessibilityHint(Text(
            "Öffnet die Details. Gedrückt halten für Aktivieren, Aktualisieren oder Löschen."
        ))
        // Zählt beim Erscheinen und erneut, sobald ein Import-Lauf endet —
        // identisches Muster zu `SourceRow.updateCounts` im iOS-Formular.
        .task(id: importController.isPresented) {
            guard !importController.isPresented else { return }
            await updateCounts()
            updateCredentialPresence()
        }
        // B-525: schlanker Recheck NUR der Credential-Präsenz, sobald der Detail-Screen
        // ein Secret geschrieben hat — bewusst OHNE `updateCounts()` (das bleibt ausschließlich am
        // `.task(id: importController.isPresented)` oben), sonst löste jede Credential-Übertragung
        // unnötige Zähl-Queries für ALLE Karten aus.
        .task(id: credentialRevision) {
            updateCredentialPresence()
        }
    }

    private var cardContent: some View {
        HStack(alignment: .top, spacing: Spacing.s32) {
            activeDot
                .padding(.top, Spacing.s12)

            VStack(alignment: .leading, spacing: Spacing.s8) {
                Text(source.displayName)
                    .font(TextRole.lineTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .lineLimit(1)
                Text(countsText)
                    .font(TextRole.body.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                Text(lastRefreshedText)
                    .font(TextRole.meta.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                // B-892: Laufzeit laut Anbieter, nur Xtream mit bekanntem Datum.
                if let subscription = SubscriptionMetaLookup.status(kind: source.kind, metas: sourceMetadata) {
                    SubscriptionExpiryLine(status: subscription, font: TextRole.meta.font)
                }
                if isWaitingForCredentials {
                    // B-517: Apple TV synct App-Keychain-Items grundsätzlich NIE über iCloud
                    // (Apple-Grenze) — eine klare Handlungsaufforderung zur Direkteingabe statt
                    // eines nie eintreffenden „Wartet auf…"-Texts.
                    Label {
                        Text("Zugangsdaten auf diesem Apple TV eingeben")
                            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    } icon: {
                        Image(systemName: "key")
                            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    }
                    .font(TextRole.meta.font)
                }
            }

            Spacer(minLength: 0)

            if isActive {
                activeBadge
            }
        }
        .padding(.horizontal, Spacing.s40)
        .padding(.vertical, Spacing.s24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.elevatedBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: Radius.tv.surface))
    }

    /// Aktiv-Punkt: gefüllt (ohne Schein), sonst leerer Ring (Handoff 1a). Zustand wird zusätzlich
    /// über `activeBadge` UND `accessibilityValue` vermittelt — nie nur über die Punkt-Farbe.
    @ViewBuilder
    private var activeDot: some View {
        if isActive {
            Circle()
                .fill(DesignTokens.primaryText(for: colorScheme))
                .frame(width: Self.dotSide, height: Self.dotSide)
        } else {
            Circle()
                .strokeBorder(DesignTokens.secondaryText(for: colorScheme), lineWidth: 3)
                .frame(width: Self.dotSide, height: Self.dotSide)
        }
    }

    /// AKTIV-Badge: Outline-Pille (Rand `controlOutline`, Text primär; E8), Schrift `TextRole.small` (R10b-7a).
    private var activeBadge: some View {
        Text("AKTIV")
            .font(TextRole.small.font)
            .tracking(TextRole.smallTracking)
            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            .padding(.horizontal, Spacing.s20)
            .padding(.vertical, Spacing.s8)
            .overlay(
                Capsule().strokeBorder(DesignTokens.controlOutline(for: colorScheme), lineWidth: 2)
            )
    }

    private func refresh() {
        importController.start(source: SourceSnapshot(copying: source), container: modelContext.container)
    }

    /// Fertiger `String` statt roher Zahlen-Interpolation (iOS-26-Warning, Muster
    /// `SourceRow.countsText`) — `formatted()` lokalisiert jede Zahl einzeln.
    private var countsText: String {
        let live = liveCount.formatted()
        let vod = CountedText.movies(vodCount)
        let series = CountedText.series(seriesCount)
        return String(localized: "\(String(source.kind.displayLabel)) · \(String(live)) Live · \(String(vod)) · \(String(series))")
    }

    /// Identische Herleitung zu `SourceRow.lastRefreshedText` (Bestands-Geräte ohne
    /// `CachedSourceMeta`-Eintrag zeigen „unbekannt" statt der irreführenden Erst-Import-Meldung).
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
