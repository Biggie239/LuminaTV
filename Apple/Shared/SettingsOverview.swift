import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// Die Unterseiten der Einstellungen auf iPhone und iPad (B-837, Nutzerentscheid
/// 2026-10-28: Variante B „Übersicht mit Unterseiten"; iPad wie iPhone: Push, keine
/// Seitenleiste, Nutzerentscheid 2026-10-29). Apple TV bleibt bei seiner Rail
/// (`TVSettingsSplitView`) und nutzt diese Übersicht nicht — die Datei liegt deshalb nur im
/// iOS-Target.
enum SettingsPage: String, CaseIterable, Identifiable, Hashable {
    case sources
    /// B-905 PR 6: alle Programmquellen mit Status; nur sichtbar, wenn der Build die Quellen-Liste anbietet
    /// (`EPGSourcesReleaseGate`) und hinter demselben Tor wie „Quellen“.
    case tvProgramme
    /// B-908 P7-1 (E34 a): Titel-Schalter, Bereiche, Inhalt, Startseite und Metadaten an einer Stelle; kein Tor (die
    /// umgezogenen Ziele fragen ihre PIN selbst).
    case library
    /// B-908 P7-1 (E35 a): bisher „Startseite & Suche“; hier bleibt nur der Suchfilter.
    case search
    case playback
    case appearance
    case storage
    /// B-876: nur sichtbar, wenn der Build den Jugendschutz anbietet (`ParentalControlReleaseGate`).
    case parentalControl
    case iCloudAndData
    case about

    var id: String { rawValue }

    /// Die zwei Gruppen der Übersicht: was die App tut und zeigt (`content`) und die Systemseiten
    /// (`system`: iCloud, Löschen, App-Informationen). Die Gruppe hängt an der Seite, damit ein
    /// neuer Fall nicht still aus der Übersicht fällt: Er braucht eine Gruppe, sonst übersetzt der
    /// Compiler nicht.
    enum Group {
        case content
        case system
    }

    var group: Group {
        switch self {
        case .sources, .tvProgramme, .library, .search, .playback, .appearance, .storage, .parentalControl: .content
        case .iCloudAndData, .about: .system
        }
    }

    /// Alle Seiten einer Gruppe in Anzeigereihenfolge (die Reihenfolge der Fälle). Der Jugendschutz
    /// steht nur drin, wenn der Build ihn anbietet — sonst verhält sich die Übersicht wie zuvor.
    static func pages(
        in group: Group, parentalControlOffered: Bool = ParentalControlReleaseGate.isOfferedInThisBuild,
        epgSourcesOffered: Bool = EPGSourcesReleaseGate.isOfferedInThisBuild
    ) -> [SettingsPage] {
        allCases.filter {
            $0.group == group && ($0 != .parentalControl || parentalControlOffered)
                && ($0 != .tvProgramme || epgSourcesOffered)
        }
    }

    /// Der sensible Bereich, dessen Tor die Seite umschließt (B-906 PR A). `nil`: Die Seite hat kein
    /// Tor. Die Jugendschutz-Seite verlangt ihre PIN selbst (je Aufenthalt) und steht deshalb hier
    /// nicht. Ein neuer Fall braucht eine Antwort, sonst übersetzt der Compiler nicht.
    var gatedArea: ParentalSensitiveArea? {
        switch self {
        case .sources, .tvProgramme: .sourceManagement
        case .library, .search, .playback, .appearance, .storage, .parentalControl, .iCloudAndData, .about: nil
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .sources: "Quellen"
        case .tvProgramme: "TV-Programm"
        case .library: "Mediathek"
        case .search: "Suche"
        case .playback: "Wiedergabe"
        case .appearance: "Darstellung"
        case .storage: "Speicher & Downloads"
        case .parentalControl: "Jugendschutz"
        case .iCloudAndData: "iCloud & Daten"
        case .about: "Über LuminaTV"
        }
    }

    var systemImage: String {
        switch self {
        case .sources: "externaldrive.connected.to.line.below"
        case .tvProgramme: "tv"
        case .library: "books.vertical"
        case .search: "magnifyingglass"
        case .playback: "play.rectangle"
        case .appearance: "circle.lefthalf.filled"
        case .storage: "internaldrive"
        case .parentalControl: "lock.shield"
        case .iCloudAndData: "icloud"
        case .about: "info.circle"
        }
    }
}

/// Der Kurzwert rechts in einer Übersichtszeile als reiner Wert — ohne Darstellung, damit er
/// testbar ist. Die Darstellung (`text`) und die VoiceOver-Fassung mit Kontext
/// (`accessibilityText`: „2 Quellen", „Version 1.2.2" statt einer nackten Zahl) hängen daran.
enum SettingsOverviewValue: Equatable {
    case count(Int)
    case appearance(AppearanceMode)
    /// B-882: Erscheinungsbild und Darstellung der Bilder — nur, solange der Wähler angeboten wird.
    case appearanceAndPresentation(AppearanceMode, ArtworkPresentationChoice)
    case bytes(Int)
    case version(String)

    var text: Text {
        switch self {
        case .count(let count): Text(count.formatted())
        case .appearance(let mode): Text(mode.label)
        case .appearanceAndPresentation(let mode, let style): Text("\(Text(mode.label)) · \(Text(style.label))")
        case .bytes(let bytes): Text(bytes.formatted(.byteCount(style: .file)))
        case .version(let version): Text(verbatim: version)
        }
    }

    var accessibilityText: Text {
        switch self {
        case .count(let count):
            Text(CountedText.sources(count))
        case .version(let version):
            Text("Version \(String(version))")
        case .appearance, .appearanceAndPresentation, .bytes:
            text
        }
    }
}

/// Die Rohdaten der Kurzwerte. Nur Werte, die schon vorliegen oder billig zu lesen sind; fehlt
/// einer, bleibt die Zeile ohne Wert statt etwas zu behaupten.
struct SettingsOverviewValues: Equatable {
    var sourceCount: Int
    var appearance: AppearanceMode
    /// B-882: Die gewählte Darstellung der Bilder; `nil`, solange der Wähler nicht angeboten wird
    /// (dann zeigt die Zeile wie bisher nur das Erscheinungsbild).
    var artworkPresentation: ArtworkPresentationChoice?
    /// `nil` = Poster-Speicher noch nicht gemessen.
    var posterCacheBytes: Int?
    var version: String
    /// B-905 PR 6: Zahl der wirksamen eigenen Quellen; `nil`, solange die Seite nicht angeboten wird oder die Zahl
    /// nicht vorliegt.
    var epgSourceCount: Int?

    func value(for page: SettingsPage) -> SettingsOverviewValue? {
        switch page {
        case .sources: .count(sourceCount)
        case .tvProgramme: epgSourceCount.map(SettingsOverviewValue.count)
        case .appearance:
            artworkPresentation.map { .appearanceAndPresentation(appearance, $0) } ?? .appearance(appearance)
        case .storage: posterCacheBytes.map(SettingsOverviewValue.bytes)
        case .about: .version(version)
        case .library, .search, .playback, .parentalControl, .iCloudAndData: nil
        }
    }
}

/// Eine Zeile der Übersicht: die gemeinsame Navigationszeile (`SettingsNavigationRow`, B-898 R10a-1) mit
/// Symbolfeld, Titel, optional Kurzwert und Chevron. Ab Barrierefreiheits-Schriftgrößen rutscht der Kurzwert unter
/// den Titel, damit nichts abgeschnitten wird. Die VoiceOver-Beschriftung setzt die umgebende Schaltfläche.
struct SettingsOverviewRow: View {
    let page: SettingsPage
    let value: SettingsOverviewValue?

    var body: some View {
        SettingsNavigationRow(
            title: page.title,
            systemImage: page.systemImage,
            detail: value.map { .value($0.text) } ?? .none,
            measureID: page.rawValue
        )
    }
}

/// Die Übersicht: dieselbe Fläche, derselbe Kopf „Einstellungen" und dieselben warmen Karten wie
/// die frühere Formularseite. Ein Tipp setzt die Auswahl; `SettingsView` schiebt daraufhin die
/// Unterseite auf den umgebenden `NavigationStack` — dieselbe Auswahl, die auch die
/// Router-Einsprünge setzen („Quelle hinzufügen"/„bearbeiten").
///
/// **Bewusst `Button` + `navigationDestination(item:)` und nicht `NavigationLink(value:)`:** Der
/// Stack gehört dem „Mehr"-Hub; sein Pfad ist hier nicht greifbar. Ein wertbasierter Link ließe
/// sich vom Router-Einsprung nicht ansteuern, und zwei Wege zur selben Seite könnten sie doppelt
/// auf den Stack legen. Mit einer Auswahl als einziger Wahrheit gibt es diesen Fall nicht. Die
/// Zeile trägt Button-Eigenschaft von Haus aus; das Chevron zeichnet sie selbst.
struct SettingsOverviewList: View {
    @Binding var selection: SettingsPage?
    let values: SettingsOverviewValues
    /// B-905 PR 6: Geschlossen (Vorgabe) zeigt die Übersicht genau die Seiten von vorher.
    var epgSourcesOffered: Bool = EPGSourcesReleaseGate.isOfferedInThisBuild

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// B-898 R7d: gemessene Fensterbreite; Rand und Titel rechnen nach ihr, nie nach der Size Class.
    @State private var windowWidth: CGFloat = 0

    var body: some View {
        let width = GridMetrics.resolvedWindowWidth(
            measured: windowWidth, isRegularSizeClass: horizontalSizeClass == .regular
        )
        List {
            // Titel als erste Zeile der Liste (Bauart B) statt eines angepinnten Kopfes.
            LeinwandPageTitle(
                Text(AppTab.settings.title),
                metrics: PageTitleMetrics(windowWidth: width),
                appliesHorizontalMargin: false
            )
            .leinwandTitleRow()
            group(.content)
            group(.system)
        }
        .leinwandScrollContentMargins(GridMetrics(windowWidth: width).margin)
        .leinwandFormBackground(colorScheme)
        .background(DesignTokens.background(for: colorScheme))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { windowWidth = $0 }
        .leinwandPageBar(AppTab.settings.title, showsTitle: true)
    }

    private func group(_ group: SettingsPage.Group) -> some View {
        Section {
            ForEach(SettingsPage.pages(in: group, epgSourcesOffered: epgSourcesOffered)) { page in
                Button {
                    selection = page
                } label: {
                    SettingsOverviewRow(page: page, value: values.value(for: page))
                }
                .buttonStyle(.plain)
                // Titel und Kurzwert getrennt, der Wert mit Kontext („2 Quellen" statt „2").
                .accessibilityLabel(Text(page.title))
                .accessibilityValue(values.value(for: page)?.accessibilityText ?? Text(verbatim: ""))
                .settingsRowBackground(colorScheme, measureID: page.rawValue)
            }
        }
    }
}
