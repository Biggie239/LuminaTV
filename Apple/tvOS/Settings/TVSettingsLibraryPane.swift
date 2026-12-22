import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// **„Mediathek“ im tvOS-Split-View** (B-908 P7-2, Plan §31.0/§31.2 B; E34 a, E36 c, E44): was die App aus den Quellen
/// zeigt, an einer Stelle — zwei Karten und drei Zeilen.
///
/// Reihenfolge: Karte „Titel“ (nur bei offenem Lese-Tor), Karte „Bereiche“ (aus „Darstellung“ umgezogen), Zeile
/// „Inhalt ›“, Zeile „Startseite der aktiven Quelle ›“ (nur mit aktiver Quelle) und Zeile „Metadaten ›“.
///
/// **Keine eigene Ladelogik:** Die Zeilen pushen nur auf Bestehendes (`TVSettingsLibraryRules.Block.route`); die PIN-Tore
/// bleiben an den Zielen. Das Pane liest nichts aus Katalog oder Auswahl — die aktive Quelle kommt wie im Quellen-Pane
/// aus der gerätelokalen Wahl und dem Quellenwechsel-Koordinator, und jede Lesung folgt ihr, statt beim Öffnen
/// einzufrieren.
///
/// **Fokus:** Jedes Element ist eine eigene Fokus-Sektion. Nach der Menü-Taste (`isFront` wird wieder wahr) kehrt der
/// Fokus auf die Zeile zurück, die das Ziel geöffnet hat — auch nach der PIN-Abfrage der Startseite-Zeile.
struct TVSettingsLibraryPane: View {
    /// Liegt ein Ziel über der Shell? `false` solange eines offen ist.
    var isFront = true
    let navigate: (TVSettingsRoute) -> Void
    /// Das Lese-Tor, bei jedem Zeichnen frisch gefragt (ein Test reicht den Wert je Ansicht hinein).
    var readGateIsOpen: () -> Bool = { TitleGroupingReadGate.snapshot.isOpen }

    private enum RowID: Hashable { case content, home, metadata }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(SourceSwitchCoordinator.self) private var sourceSwitchCoordinator
    @Query(sort: [SortDescriptor(\Source.createdAt)]) private var sources: [Source]
    @AppStorage(ActiveSourceStore.defaultsKey) private var activeSourceIDRaw: String = ""
    @FocusState private var focusedRow: RowID?
    /// Die Zeile, die das offene Ziel geöffnet hat; dorthin kehrt der Fokus zurück.
    @State private var returnRow: RowID?

    /// Die aktive Quelle wie überall sonst: die wirksame Kennung des Koordinators (gerätelokale Wahl, Quellenwechsel),
    /// geprüft nur gegen die Kennungen der vorhandenen Quellen — frisch je Zeichnen, nie beim Öffnen gemerkt, ohne
    /// Ersatzquelle und ohne Quellenkopien.
    private var activeSourceID: UUID? {
        let committed = UUID(uuidString: activeSourceIDRaw)
        return TVSettingsLibraryRules.activeSourceID(
            effective: sourceSwitchCoordinator.effectiveSourceID(committedSourceID: committed),
            existing: sources.map(\.id)
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s16) {
                ForEach(TVSettingsLibraryRules.blocks(readGateIsOpen: readGateIsOpen(), activeSourceID: activeSourceID), id: \.self) { block in
                    switch block {
                    case .titleGrouping: TVSettingsTitleGroupingCard().focusSection()
                    case .sections: TVSettingsSectionsVisibilityCard().focusSection()
                    case .content: row("Inhalt", id: .content, block: block)
                    case .home: row("Startseite der aktiven Quelle", id: .home, block: block)
                    case .metadata: row("Metadaten", id: .metadata, block: block)
                    }
                }
            }
            .padding(.horizontal, Spacing.s32)
            .padding(.bottom, Spacing.s24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: isFront) { _, front in
            if front, let returnRow { focusedRow = returnRow }
        }
    }

    /// Eine Zeile mit Titel und Chevron (Chevron für VoiceOver ausgeblendet), Push auf das Ziel des Blocks.
    private func row(_ title: LocalizedStringKey, id: RowID, block: TVSettingsLibraryRules.Block) -> some View {
        Button {
            guard let route = block.route else { return }
            returnRow = id
            navigate(route)
        } label: {
            HStack {
                Text(title)
                    .font(TextRole.lineTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                Spacer(minLength: Spacing.s16)
                Image(systemName: "chevron.right")
                    .font(TextRole.meta.font.weight(.semibold))
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Spacing.s40)
            .padding(.vertical, Spacing.s24)
            .frame(maxWidth: .infinity)
            .background(DesignTokens.elevatedBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: Radius.tv.surface))
        }
        .tvActionRowButtonStyle()
        .focused($focusedRow, equals: id)
        .focusSection()
        .accessibilityLabel(Text(title))
    }
}
