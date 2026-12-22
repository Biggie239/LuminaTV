import SwiftUI
import IPTVModels
import IPTVSync

/// Welcher Bereich der Rail gerade gewählt ist (B-525, Handoff „Split-View statt Endlos-Liste").
/// Bewusst NICHT persistiert (`@State` in `TVSettingsSplitView`) — die Rail startet bei jedem
/// Einstieg in den Tab wieder bei „Quellen" bzw. beim Leerzustand, es gibt keinen sinnvollen
/// geräteübergreifenden „zuletzt offener Bereich"-Zustand.
///
/// B-905 PR 7b (P7-N5): liegt als reiner Baustein in `Apple/Shared`, damit die gehosteten Tests
/// die Sichtbarkeit des Bereichs „TV-Programm“ und die Tor-Zuordnung der Routen prüfen können.
enum SettingsArea: Hashable, CaseIterable {
    case sources
    /// B-905 PR 7b: „TV-Programm“ (EPG-Quellen). Nur sichtbar, wenn der Build die Quellen-Liste
    /// anbietet (`EPGSourcesReleaseGate`).
    case tvProgramme
    /// B-908 P7-2 (Plan §31.2 B, E34 a, E36 c, E44): „Mediathek“ — was die App aus den Quellen zeigt. Steht an der
    /// Stelle von „Metadaten“ (B-902 PR 7); „Inhalt“ (B-906) verlässt die Rail und ist eine Zeile hier. Die Seite hat
    /// keinen Zustand zu spiegeln (`chipValue` `.none`).
    case library
    /// B-838: Suchfilter für Erwachseneninhalte (gerätelokal, ab Werk an).
    case search
    case playback
    case appearance
    case iCloud
    /// B-876: PIN und Sperren. Nur sichtbar, wenn der Build den Jugendschutz anbietet
    /// (`SettingsArea.offered`).
    case parentalControl
    case about
    /// B-728: reiner Aktionsbereich wie `about` — kein eigener Zustand, deshalb `chipValue`
    /// `.none` in `TVSettingsRail`.
    case reset

    var title: LocalizedStringKey {
        switch self {
        case .sources: "Quellen"
        case .tvProgramme: "TV-Programm"
        case .library: "Mediathek"
        case .search: "Suche"
        case .playback: "Wiedergabe"
        case .appearance: "Darstellung"
        case .iCloud: "iCloud"
        case .parentalControl: "Jugendschutz"
        case .about: "Über LuminaTV"
        case .reset: "Lokal löschen"
        }
    }
}

extension SettingsArea {
    /// Die Bereiche, die diese Fassung der App zeigt. „TV-Programm“ erscheint nur bei offenem
    /// `EPGSourcesReleaseGate`, „Jugendschutz“ nur bei offenem `ParentalControlReleaseGate` —
    /// sonst bleibt die Rail unverändert.
    static func offered(
        parentalControlOffered: Bool = ParentalControlReleaseGate.isOfferedInThisBuild,
        epgSourcesOffered: Bool = EPGSourcesReleaseGate.isOfferedInThisBuild
    ) -> [SettingsArea] {
        allCases.filter { area in
            switch area {
            case .parentalControl: parentalControlOffered
            case .tvProgramme: epgSourcesOffered
            default: true
            }
        }
    }
}

/// Zentrales Routen-Enum für alle Drill-in-Ziele aus dem Split-View (B-525). Alle
/// `navigationDestination(for: TVSettingsRoute.self)`-Registrierungen sitzen an der Shell
/// (`TVSettingsSplitView`) — niemals in einem der Panes bzw. deren lazy Zeilen-Content (B-412).
///
/// B-905 PR 7b (P7-N5): liegt als reiner Baustein in `Apple/Shared`, damit die gehosteten Tests
/// `sensitiveArea` für alle Routen prüfen können.
enum TVSettingsRoute: Hashable {
    case addSource
    case sourceDetail(UUID)
    /// B-905 PR 7b: Detailseite einer Zeile des Bereichs „TV-Programm“ (Anbieter, eigene Quelle
    /// oder nicht übernommenes Altfeld).
    case tvProgrammeDetail(UUID)
    /// B-905 PR 7c: Neue eigene XMLTV-Adresse auf Apple TV hinzufügen.
    case tvProgrammeAdd
    /// B-905 PR 7c: Adresse einer eigenen Quelle auf Apple TV eingeben oder ändern (Feld immer leer, N-5).
    case tvProgrammeAddress(UUID)
    /// B-905 PR 8 (§6.3): Fehlende Adresse einer eigenen EPG-Quelle vom iPhone übertragen.
    case tvProgrammeTransfer(UUID)
    case categorySelection(DiscoverGroupSelectionTarget)
    /// B-733 PR 6: Programmführer-Unterseite — eigene XMLTV-Adresse AUF DER APPLE TV eintragen
    /// (Nutzerentscheid 2026-08-22). Push aus der „Programmführer"-Zeile in `TVSourceDetailScreen`,
    /// nur `kind == .m3uURL`.
    case sourceEPG(UUID)
    /// B-728: Stufe 1 der Reset-Bestätigung.
    case resetConfirmation
    /// B-789: Rechtliche Hinweise (Danksagungen/Lizenzen, TMDB, Nutzungsbedingungen,
    /// Datenschutz, Impressum) — Push aus dem Über-Pane.
    case legalNotices
    /// B-789: Der mitgelieferte LGPL-Volltext, eine Ebene unter `legalNotices`.
    case vlcKitLicenseText
    /// B-911: Die GPL von LuminaTV, eine Ebene unter `legalNotices`.
    case luminaTVLicenseText
    /// B-876 PR 5: „PIN vergessen?" — „Lokal löschen" nur für dieses Apple TV, ohne iCloud-Schalter
    /// und ohne Fernbereinigung.
    case forgottenPINReset
    /// B-909 PR 4: „Vom iPhone übertragen“ für den MDBList-Schlüssel (Karte „MDBList“ in „Metadaten“).
    case mdblistTransfer
    /// B-906 PR E: „Sperren verwalten“ auf der Jugendschutz-Seite führt hierher (Push; die Menü-Taste kehrt zurück).
    /// Die Seite verlangt kein Tor: Die Schlösser fragen die PIN selbst.
    case contentOverview
    /// B-906 PR E: „Gesperrte Sender“ der Quelle — nur in offener Sitzung, deshalb hinter dem Tor der Schlösser.
    case lockedChannels(UUID)
    /// B-908 P7-2 (E44): Zeile „Metadaten ›“ der Mediathek — Push auf das unveränderte `TVSettingsTMDBPane`. Ohne Tor,
    /// wie das Pane vorher in der Rail (TMDB-Hinweis und MDBList-Karte sind offene Flächen).
    case libraryMetadata

    /// Der sensible Bereich, dessen Tor das Ziel umschließt (B-906 PR A, Plan 3.3). `nil`: offen.
    /// `.forgottenPINReset` bleibt bewusst offen (B-876, Entscheid 4: der einzige Weg ohne PIN, nur
    /// lokal). Ein neuer Fall braucht eine Antwort, sonst übersetzt der Compiler nicht.
    var sensitiveArea: ParentalSensitiveArea? {
        switch self {
        case .addSource, .sourceDetail, .tvProgrammeDetail, .tvProgrammeAdd, .tvProgrammeAddress,
             .tvProgrammeTransfer, .categorySelection, .sourceEPG: .sourceManagement
        case .resetConfirmation: .appReset
        case .lockedChannels: .contentLocks
        case .legalNotices, .vlcKitLicenseText, .luminaTVLicenseText, .forgottenPINReset, .mdblistTransfer, .contentOverview,
             .libraryMetadata: nil
        }
    }
}

/// **Die Mediathek auf dem Apple TV** (B-908 P7-2, Plan §31.2 B): welche Blöcke das Pane zeigt und wohin die Zeilen
/// führen, als reine Werte (ohne View prüfbar, MT1–MT5).
///
/// Keine eigene Ladelogik: Die Zeilen schieben nur auf Bestehendes (`.contentOverview`, `.sourceDetail`,
/// `.libraryMetadata`); PIN-Tore bleiben an den Zielen (E36 c).
enum TVSettingsLibraryRules {
    /// Die Blöcke in Anzeigereihenfolge. Die Zeile „Startseite“ trägt die aktive Quelle, damit ihr Ziel nicht aus
    /// einer zweiten Lesung stammt.
    enum Block: Hashable {
        case titleGrouping, sections, content, home(UUID), metadata

        /// Das Ziel einer Zeile; Karten haben keines.
        var route: TVSettingsRoute? {
            switch self {
            case .titleGrouping, .sections: nil
            case .content: .contentOverview
            case .home(let sourceID): .sourceDetail(sourceID)
            case .metadata: .libraryMetadata
            }
        }
    }

    /// **Die aktive Quelle der Mediathek: genau die wirksame Kennung des Quellenwechsel-Koordinators**, und nur, solange
    /// die Quelle noch existiert. Kein Ersatzwert: Meldet der Koordinator nach einem gescheiterten Wechsel absichtlich
    /// keine aktive Quelle, fehlt die Zeile (MT3), statt die älteste Quelle zu öffnen. Es genügen die Kennungen; ganze
    /// Quellenkopien (mit Entdecken-Auswahl) liest die Mediathek nie.
    static func activeSourceID(effective: UUID?, existing: [UUID]) -> UUID? {
        guard let effective, existing.contains(effective) else { return nil }
        return effective
    }

    /// Der Titel-Schalter steht nur bei offenem Lese-Tor (Grundsatz 2); „Startseite der aktiven Quelle“ nur mit aktiver
    /// Quelle.
    static func blocks(readGateIsOpen: Bool, activeSourceID: UUID?) -> [Block] {
        var blocks: [Block] = readGateIsOpen ? [.titleGrouping] : []
        blocks += [.sections, .content]
        if let activeSourceID { blocks.append(.home(activeSourceID)) }
        blocks.append(.metadata)
        return blocks
    }
}
