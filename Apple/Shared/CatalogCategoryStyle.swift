import SwiftUI
import IPTVDesignSystem
import IPTVModels
import IPTVSync

struct CatalogGroupRow: Identifiable, Hashable {
    let sourceID: UUID
    let groupTitle: String?
    let channelCount: Int
    /// Nur für die Vorauswahl der Start-Kategorie — siehe `AdultGroupClassifier`.
    var adultChannelCount = 0
    /// B-834: Kategorie trägt einen Stern (Stern-Zeile, „Favorit entfernen"). Die Identität
    /// bleibt `id` — der Stern ändert sie nicht.
    var isFavorite = false
    /// B-876: gesperrt, aber die Sitzung ist offen — Schloss-Symbol und „gesperrt" für VoiceOver.
    var isLocked = false
    /// B-906 PR C: erkannte Erwachsenen-Kategorie laut Gruppenabfrage (`ChannelGroupSummary.isRecognized`).
    var isRecognized = false
    var id: String { "\(sourceID.uuidString)|\(groupTitle ?? "")" }
}

extension CatalogGroupRow {
    /// Der einzige Weg von der Gruppenabfrage in die Zeile (Tabs und Quellenwechsel).
    init(summary: ChannelGroupSummary) {
        self.init(
            sourceID: summary.sourceID, groupTitle: summary.groupTitle, channelCount: summary.channelCount,
            adultChannelCount: summary.adultChannelCount, isFavorite: summary.isFavorite,
            isLocked: summary.isLocked, isRecognized: summary.isRecognized
        )
    }

    func lockSubject(kind: ChannelKind) -> GroupLockSubject {
        GroupLockSubject(
            key: HiddenGroupKey(sourceID: sourceID, kind: kind, groupTitle: groupTitle), isRecognized: isRecognized
        )
    }
}

struct CatalogGroupSection: Identifiable {
    let id: String
    let title: String?
    let rows: [CatalogGroupRow]
}

struct CatalogGroupLoadTaskID: Equatable {
    let sourceIDs: [UUID]
    let importPresented: Bool
    /// Die Abdrücke der Favoritenzeilen: Eine Änderung an derselben Zeile (Anker, Kennung, Datum) liest neu, nicht nur eine neue ID.
    let favorites: [FavoriteRowSignature]
    let hiddenGroupIDs: [UUID]
    let favoriteGroupIDs: [UUID]
    /// B-542: Hintergrund-Serien-Heal fertig — Favoriten-Zähler neu lesen.
    let seriesHealRevision: Int
    /// B-876: Die Lese-Epoche (Sperrstand plus Katalog-Zähler) ändert, was die Liste zeigt — eine neue
    /// Epoche liest neu. Ohne PIN und in offener Sitzung konstant.
    let lockEpoch: ContentLockEpoch
    /// B-908 P6-7c-2a: Die Zahl der „Favoriten“-Zeile hängt an der Betriebsart (samt Katalogzähler) und am Schreib-Tor (samt Generation);
    /// jeder Wechsel liest sie neu. `titleList` ist `nil` ohne Betriebsart.
    let titleList: TitleListTrigger?
    let writeGate: TitleGroupingReleaseGate.Snapshot
    /// Der Nachfolger der einen Wiederholung bei abweichender Ausblendungsmarke (`TitleFavoriteSettle.Outcome.retry`).
    let countRetryCount: Int
}

/// Gemeinsame visuelle Hülle der Kategorienlisten für Filme, Serien und LiveTV.
struct CatalogCategoryList<Content: View>: View {
    let colorScheme: ColorScheme
    private let content: Content

    init(
        colorScheme: ColorScheme,
        @ViewBuilder content: () -> Content
    ) {
        self.colorScheme = colorScheme
        self.content = content()
    }

    var body: some View {
        List { content }
            .listStyle(.plain)
            .background(DesignTokens.background(for: colorScheme))
    }
}

/// Gemeinsame Zeilenoptik der Kategorienlisten und der Favoriten-Zeile aller drei Einstiege (B-898 R7b):
/// Mindesthöhe aus `ControlMetrics`, Innenabstand 12, Titel in der Rolle Zeilentitel, der Zähler in der Rolle Meta
/// auf einer Fläche, die Trennlinie aus dem Token. Stern und Schloss stehen in Text sekundär, **nie in Amber**
/// (Leitprinzip 3); der Zustand steht zusätzlich im VoiceOver-Label.
struct CatalogCategoryRow: View {
    let title: String
    let count: Int
    let systemImage: String?
    let showsChevron: Bool
    /// B-834: Favoriten-Kategorie — Stern vor dem Titel, VoiceOver ergänzt „Favorit".
    var isFavoriteGroup = false
    /// B-876: Die Kategorie ist gesperrt, die Sitzung offen — Schloss-Symbol, VoiceOver ergänzt „gesperrt".
    var isLocked = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: Spacing.s12) {
            rowTitle
            Spacer()
            Text(count.formatted())
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .padding(.horizontal, Spacing.s8)
                .padding(.vertical, Spacing.s4)
                .background(Capsule().fill(DesignTokens.chipFill(for: colorScheme)))
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(TextRole.meta.font.weight(.semibold))
                    .foregroundStyle(DesignTokens.tertiaryText(for: colorScheme))
                    .accessibilityHidden(true)
            }
        }
        .font(TextRole.lineTitle.font)
        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
        .padding(.vertical, Spacing.s12)
        .frame(minHeight: ControlMetrics.listRowMinHeight)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(DesignTokens.separator(for: colorScheme))
                .frame(height: Spacing.hairline)
        }
        // Nur Debug: Messmarke für den Messtest der Kategorienliste (Randlinie).
        .designMeasured("category-row.\(title)")
        .favoriteGroupAccessibility(isFavoriteGroup, title: title, count: count, isLocked: isLocked)
    }

    @ViewBuilder
    private var rowTitle: some View {
        if isLocked {
            symbolLabel("lock.fill")
        } else if isFavoriteGroup {
            symbolLabel("star.fill")
        } else if let systemImage {
            symbolLabel(systemImage)
        } else {
            Text(title)
        }
    }

    /// Symbol und Titel; das Symbol steht in Text sekundär.
    private func symbolLabel(_ name: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: name).foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        }
    }
}

#if !os(tvOS)
/// Lade- und Leerzustand einer Kategorienliste mit **demselben Titel an derselben Stelle** wie die Liste selbst
/// (Plan 4, Zustände; Muster `tvHeaderedState`). Der Titel steht als erste Zeile, der Zustand füllt den Rest.
struct CategoryTitledState<State: View>: View {
    let title: Text
    /// Der wörtliche Name, wenn der Zustand ihn als Zeichenkette bekam — der Kopf meldet ihn dann der Debug-Marke
    /// (Der Test belegt, welcher Name im Kopf steht).
    private let verbatimName: String?
    /// Gemessene Fensterbreite (`GridMetrics.resolvedWindowWidth`), nach der der Rand rechnet.
    let windowWidth: CGFloat
    /// Wurzelseiten (Tabs) oder gepushte Seiten (Gruppen-Raster).
    var kind: PageTitleMetrics.PageKind = .root
    @ViewBuilder let state: State

    /// Fester Seitenname aus dem Katalog der App (lokalisierbar).
    init(
        title: LocalizedStringKey, windowWidth: CGFloat, kind: PageTitleMetrics.PageKind = .root,
        @ViewBuilder state: () -> State
    ) {
        self.title = Text(title)
        self.verbatimName = nil
        self.windowWidth = windowWidth
        self.kind = kind
        self.state = state()
    }

    /// Name vom Anbieter (Gruppenname): wörtlich, nie als Übersetzungsschlüssel.
    init(
        verbatimTitle: String, windowWidth: CGFloat, kind: PageTitleMetrics.PageKind = .pushed,
        @ViewBuilder state: () -> State
    ) {
        self.title = Text(verbatim: verbatimTitle)
        self.verbatimName = verbatimTitle
        self.windowWidth = windowWidth
        self.kind = kind
        self.state = state()
    }

    var body: some View {
        VStack(spacing: 0) {
            if let verbatimName {
                LeinwandPageTitle(verbatim: verbatimName, metrics: PageTitleMetrics(windowWidth: windowWidth, kind: kind))
            } else {
                LeinwandPageTitle(title, metrics: PageTitleMetrics(windowWidth: windowWidth, kind: kind))
            }
            state.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
#endif

extension View {
    /// B-834: Nur Favoriten-Kategorien bekommen ein eigenes VoiceOver-Label; alle anderen
    /// Zeilen behalten das bisherige zusammengesetzte Label.
    ///
    /// B-876: Eine gesperrte (aber gerade geöffnete) Kategorie sagt zusätzlich „gesperrt" an.
    @ViewBuilder
    func favoriteGroupAccessibility(
        _ isFavorite: Bool, title: String, count: Int, isLocked: Bool = false
    ) -> some View {
        if isLocked {
            // Ein Element mit einem Label: ohne das trüge jedes Kind der Zeile das Label erneut.
            accessibilityElement(children: .ignore).accessibilityLabel(Text(
                isFavorite
                    ? "\(String(title)), \(String(CountedText.entries(count))), Favorit, gesperrt"
                    : "\(String(title)), \(String(CountedText.entries(count))), gesperrt"
            ))
        } else if isFavorite {
            accessibilityLabel(Text("\(String(title)), \(String(CountedText.entries(count))), Favorit"))
        } else {
            self
        }
    }

    /// Gemeinsame CINÉ-Geometrie der Kategorienzeilen auf iOS/iPadOS und tvOS.
    func leinwandCategoryRow(horizontalInset: CGFloat, colorScheme: ColorScheme) -> some View {
        #if os(iOS)
        self
            .listRowInsets(EdgeInsets(top: 0, leading: horizontalInset, bottom: 0, trailing: horizontalInset))
            .listRowSeparator(.hidden)
            .listRowBackground(DesignTokens.background(for: colorScheme))
        #else
        self
            .listRowInsets(EdgeInsets(top: 0, leading: horizontalInset, bottom: 0, trailing: horizontalInset))
            .listRowBackground(DesignTokens.background(for: colorScheme))
        #endif
    }

    /// Zeilen-Stil der Button-Gruppen-Zeilen (B-426): tvOS fokussierbar, iOS unverändert schlicht.
    func groupRowButtonStyle() -> some View {
        #if os(tvOS)
        buttonStyle(.iptvTvFocus)
        #else
        buttonStyle(.plain)
        #endif
    }
}
