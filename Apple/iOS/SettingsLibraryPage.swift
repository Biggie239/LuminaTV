import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// **„Mediathek“** (B-908 P7-1, Plan §31.2 A; E34 a, E35 a): was die App aus den Quellen zeigt, an einer Stelle.
///
/// Umgezogen, ohne Verhalten zu ändern: „Bereiche“ (vorher „Darstellung“), „Startseite“ (Bühne und Entdecken), „Metadaten“
/// und „Wertungen“ (vorher „Startseite & Suche“) und die Seite „Inhalt“ (vorher eigene Zeile der Übersicht). Jeder
/// Abschnitt behält Schlüssel, Abschnitt-Ansicht, Ziel und PIN-Tor. Die Seite selbst hat kein Tor (`gatedArea == nil`):
/// „Inhalt“ fragt seine PIN selbst, und die Startseiten-Zeilen sind an die Lese-Epoche gebunden (`LockBound`).
///
/// Alle Ziele hängen am `Form` (B-412), nie an einer der Zeilen.
struct SettingsLibraryPage: View {
    /// Die Blöcke in Anzeigereihenfolge. Ein reiner Wert, damit Reihenfolge und Tor-Abhängigkeit ohne Hosting prüfbar sind.
    enum Block: Equatable {
        case titleGrouping, sections, content, home, metadata, ratings
    }

    /// Der Titel-Schalter steht nur bei offenem Lese-Tor da (Grundsatz 2); alles andere gibt es in jedem Build.
    static func blocks(readGateIsOpen: Bool = TitleGroupingReadGate.snapshot.isOpen) -> [Block] {
        (readGateIsOpen ? [.titleGrouping] : []) + [.sections, .content, .home, .metadata, .ratings]
    }

    /// Das Lese-Tor, bei jedem Zeichnen frisch gefragt. Ein Test reicht den Wert je Ansicht hinein, statt das
    /// prozessweite Tor zu verstellen.
    var readGateIsOpen: () -> Bool = { TitleGroupingReadGate.snapshot.isOpen }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(SourceSwitchCoordinator.self) private var sourceSwitchCoordinator
    @Query(sort: [SortDescriptor(\Source.createdAt)]) private var sources: [Source]
    @AppStorage(ActiveSourceStore.defaultsKey) private var activeSourceIDRaw = ""

    @State private var discoverTarget: DiscoverGroupSelectionTarget?
    /// B-909: Ziel „MDBList“ hängt wie die anderen Ziele am `Form` (B-412), nicht an der Zeile.
    @State private var isShowingMDBList = false
    /// E34 a: Ziel der Zeile „Inhalt“, ebenfalls am `Form`.
    @State private var isShowingContent = false

    private var activeSource: Source? {
        let committed = UUID(uuidString: activeSourceIDRaw)
        let sourceID = sourceSwitchCoordinator.effectiveSourceID(committedSourceID: committed)
        return sources.first { $0.id == sourceID }
    }

    var body: some View {
        SettingsPageScaffold(title: "Mediathek") {
            ForEach(Self.blocks(readGateIsOpen: readGateIsOpen()), id: \.self) { block in
                switch block {
                case .titleGrouping: SettingsTitleGroupingSection()
                case .sections: SettingsSectionsVisibilitySection()
                case .content: contentSection
                case .home:
                    SettingsDiscoverSection(
                        source: activeSource.map { SourceSnapshot(copying: $0) },
                        onSelect: { discoverTarget = $0 }
                    )
                case .metadata: SettingsTMDBSection()
                case .ratings: SettingsMDBListSection(isShowingPage: $isShowingMDBList)
                }
            }
        }
        .navigationDestination(item: $discoverTarget) { target in
            DiscoverGroupSelectionScreen(target: target)
        }
        .navigationDestination(isPresented: $isShowingMDBList) {
            SettingsMDBListPage()
        }
        .navigationDestination(isPresented: $isShowingContent) {
            ContentOverviewPage(entry: .settingsTile)
        }
    }

    /// „Inhalt“: Ausblenden und Sperren der Kategorien. Die Seite fragt ihre PIN selbst; die Zeile zeigt keinen
    /// Kategorienamen. Ohne Abschnittsüberschrift, damit VoiceOver „Inhalt“ nur einmal liest (Nutzerentscheid 2026-12-12).
    private var contentSection: some View {
        Section {
            Button {
                isShowingContent = true
            } label: {
                HStack(spacing: Spacing.s12) {
                    Text("Inhalt")
                        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    Spacer(minLength: 12)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: ControlMetrics.phone.minTarget.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Inhalt"))
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }
}
