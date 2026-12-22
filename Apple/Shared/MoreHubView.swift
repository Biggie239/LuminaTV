import SwiftUI
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// Eigener iOS-/iPadOS-Hub für die beiden Ziele, die sonst im weißen System-Overflow „Mehr"
/// landen. tvOS behält seine direkten Tabs und verwendet diesen Screen nicht.
struct MoreHubView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.appDefaults) private var appDefaults
    @Environment(AppRouter.self) private var router
    @Environment(SourceSwitchCoordinator.self) private var sourceSwitchCoordinator
    /// B-877: Der Untertitel der Suche nennt nur die sichtbaren Bereiche; der Zähler macht ihn reaktiv.
    @AppStorage(ContentSectionVisibility.revisionKey) private var contentSectionVisibilityRevision = 0
    /// B-898 R7d: gemessene Fensterbreite; Rand und Titel rechnen nach ihr, nie nach der Size Class.
    @State private var windowWidth: CGFloat = 0
    @State private var showsSearch = false
    #if os(iOS)
    @State private var showsDownloads = false
    #endif

    private var visibleKinds: [ChannelKind] {
        _ = contentSectionVisibilityRevision
        return ContentSectionVisibility.visibleKinds(defaults: appDefaults)
    }

    private var effectiveWindowWidth: CGFloat {
        GridMetrics.resolvedWindowWidth(measured: windowWidth, isRegularSizeClass: horizontalSizeClass == .regular)
    }

    private var horizontalInset: CGFloat {
        GridMetrics(windowWidth: effectiveWindowWidth).margin
    }

    var body: some View {
        @Bindable var router = router
        return List {
            // B-898 R7d: Titel als erste Zeile der Liste (Bauart B) statt eines angepinnten Kopfes.
            LeinwandPageTitle(
                Text(AppTab.more.title),
                metrics: PageTitleMetrics(windowWidth: effectiveWindowWidth),
                appliesHorizontalMargin: false
            )
            .leinwandTitleRow()

            moreRow(
                title: AppTab.search.title,
                subtitle: LocalizedStringKey(ContentSectionVisibility.searchSubtitle(kinds: visibleKinds)),
                systemImage: AppTab.search.systemImage,
                measureID: "search"
            ) { showsSearch = true }

            #if os(iOS)
            // Downloads gibt es nur auf iOS/iPadOS. Ein eigener Tab waere fuer ein Nebenfeature
            // zu laut (Produktentscheidung P5-2) — der Hub ist der vorgesehene Platz.
            moreRow(
                title: "Downloads",
                subtitle: "Offline verfügbare Filme und Folgen",
                systemImage: "arrow.down.circle",
                measureID: "downloads"
            ) { showsDownloads = true }
            #endif

            moreRow(
                title: AppTab.settings.title,
                subtitle: "Quellen, Darstellung und Metadaten",
                systemImage: AppTab.settings.systemImage,
                measureID: "settings"
            ) { router.moreShowsSettings = true }
        }
        .leinwandScrollContentMargins(horizontalInset)
        .leinwandFormBackground(colorScheme)
        .background(DesignTokens.background(for: colorScheme))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .leinwandPageBar(AppTab.more.title, showsTitle: true)
        .navigationDestination(isPresented: $showsSearch) {
            SearchScreen()
        }
        // B-953: Der Schalter liegt im Router (`AppRouter.moreShowsSettings`), damit der Wirt beim Sperren die Route kennt.
        .navigationDestination(isPresented: $router.moreShowsSettings) {
            SettingsView()
        }
        #if os(iOS)
        .navigationDestination(isPresented: $showsDownloads) {
            DownloadsScreen()
        }
        #endif
        // B-730: Der Hub als Ganzes ist vom Quellen-Abriss ausgenommen, weil hier der Wechsel
        // ausgelöst wird und der Fehlerweg hierher zurückführt. Zwei seiner Ziele zeigen aber
        // sehr wohl Quellen-Inhalt: Die Suche pusht Film- und Serien-Detailseiten, die
        // Downloads-Liste gehört ebenfalls zur Quelle. Ohne diese Zeile bliebe genau dort eine
        // Seite der bisherigen Quelle stehen — dieselbe Lücke, die der Abriss in den anderen
        // Tabs schließt, nur auf iPhone und iPad. Auf tvOS ist die Suche ein eigener Tab und
        // deshalb schon abgedeckt.
        //
        // Bewusst über die `isPresented`-Schalter statt über einen Identitätswechsel am Hub:
        // Ein Abriss nähme die Einstellungen mit, und der Nutzer stünde nach dem Wechsel nicht
        // mehr dort, wo er ihn ausgelöst hat.
        .onChange(of: sourceSwitchCoordinator.homeRevealGeneration) { _, _ in
            showsSearch = false
            #if os(iOS)
            showsDownloads = false
            #endif
        }
        .onAppear(perform: openRequestedSettings)
        .onChange(of: router.shouldOpenSettingsFromMore) { _, requested in
            if requested {
                openRequestedSettings()
            }
        }
    }

    /// Zeile des Hubs: die gemeinsame Navigationszeile der Einstellungen (`SettingsNavigationRow`, B-898 R10a-1)
    /// mit dem Untertitel des Hubs.
    private func moreRow(
        title: LocalizedStringKey,
        subtitle: LocalizedStringKey,
        systemImage: String,
        measureID: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action, label: {
            SettingsNavigationRow(
                title: title, systemImage: systemImage, detail: .subtitle(subtitle), measureID: measureID
            )
        })
        .buttonStyle(.plain)
        .settingsRowBackground(colorScheme, measureID: measureID)
    }

    private func openRequestedSettings() {
        guard router.shouldOpenSettingsFromMore else { return }
        router.shouldOpenSettingsFromMore = false
        router.moreShowsSettings = true
    }
}

/// Die Navigationszeile der Einstellungen (B-898 R10a-1, Zeilensprache): Symbolfeld, Titel, optional Untertitel
/// oder Kurzwert, Chevron. **Eine** Zeile für „Mehr“ und die Einstellungs-Übersicht (vorher zwei Kopien mit
/// farbiger `NavigationTile`, B-837, DES-0009). Das Feld ist neutral (Nutzerentscheid N1): Symbol in Text primär
/// auf Fläche 2, Maße aus `SettingsRowMetrics`.
///
/// - Mit Untertitel (Hub) stehen Titel und Untertitel untereinander; Mindesthöhe 60.
/// - Mit Kurzwert (Übersicht) steht der Wert rechts; ab Bedienungshilfe-Schrift rutscht er unter den Titel.
///   Mindesthöhe 44.
///
/// VoiceOver: Das Symbolfeld und der Chevron sind verborgen; Label und Wert setzt die umgebende Schaltfläche.
struct SettingsNavigationRow: View {
    enum Detail {
        case none
        case subtitle(LocalizedStringKey)
        case value(Text)
    }

    let title: LocalizedStringKey
    let systemImage: String
    var detail: Detail = .none
    /// Kennung für die Messtests (nur Debug): Symbolfeld und Titel melden unter ihr ihren Rahmen.
    let measureID: String

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var fieldSide = SettingsRowMetrics.symbolFieldSide

    var body: some View {
        HStack(spacing: SettingsRowMetrics.symbolToText) {
            symbolField
            texts
            chevron
        }
        .frame(maxWidth: .infinity, minHeight: minimumHeight, alignment: .leading)
        .contentShape(.rect)
    }

    private var minimumHeight: CGFloat {
        if case .subtitle = detail { SettingsRowMetrics.minimumHeightWithSubtitle } else { SettingsRowMetrics.minimumHeight }
    }

    private var symbolField: some View {
        Image(systemName: systemImage)
            .font(.callout.weight(.semibold))
            .foregroundStyle(SettingsRowMetrics.symbolForeground(for: colorScheme))
            .frame(width: fieldSide, height: fieldSide)
            .background(
                SettingsRowMetrics.symbolFieldFill(for: colorScheme),
                in: .rect(cornerRadius: SettingsRowMetrics.symbolFieldRadius)
            )
            .designMeasured("settingsRow.symbol.\(measureID)")
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var texts: some View {
        switch detail {
        case .none:
            titleText
            Spacer(minLength: SettingsRowMetrics.titleToTrailing)
        case .subtitle(let subtitle):
            VStack(alignment: .leading, spacing: SettingsRowMetrics.titleToDetail) {
                titleText.font(.headline)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
            Spacer(minLength: SettingsRowMetrics.titleToTrailing)
        case .value(let value):
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: SettingsRowMetrics.titleToDetail) {
                    titleText
                    valueText(value)
                }
                Spacer(minLength: SettingsRowMetrics.titleToTrailing)
            } else {
                titleText
                Spacer(minLength: SettingsRowMetrics.titleToTrailing)
                valueText(value)
            }
        }
    }

    private var titleText: some View {
        Text(title)
            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            .multilineTextAlignment(.leading)
            .designMeasured("settingsRow.title.\(measureID)")
    }

    private func valueText(_ value: Text) -> some View {
        value
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            // Unter dem Titel (Bedienungshilfe-Schrift) linksbündig wie der Titel, sonst rechts an der Zeile.
            .multilineTextAlignment(dynamicTypeSize.isAccessibilitySize ? .leading : .trailing)
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.footnote.weight(.semibold))
            .foregroundStyle(DesignTokens.tertiaryText(for: colorScheme))
            .accessibilityHidden(true)
    }
}

extension View {
    /// Zeilenfläche der Navigationszeilen: Fläche der Leinwand (`elevatedBackground`), wie `leinwandListRowBackground`.
    /// Meldet den Rahmen der Zeile unter `settingsRow.cell.<id>` (nur Debug), damit der Messtest die linke Kante
    /// der Zeile gegen die Randlinie prüfen kann. Nur innerhalb der `List` anwenden. tvOS: ohne Wirkung.
    @ViewBuilder
    func settingsRowBackground(_ colorScheme: ColorScheme, measureID: String) -> some View {
        #if os(iOS)
        listRowBackground(
            DesignTokens.elevatedBackground(for: colorScheme).designMeasured("settingsRow.cell.\(measureID)")
        )
        #else
        self
        #endif
    }
}
