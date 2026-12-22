import Foundation
import IPTVModels

/// **Mehrere Entdecken-Kategorien je Quelle und Art** (B-786 Teil 1).
///
/// Die bisherige Wahl war genau ein Wert je (Quelle, Art). Hier steht die Listenfassung: der
/// Zustand, sein Speicherschlüssel, der Deckel und die Auflösung gegen die real vorhandenen
/// Gruppen. Bewusst getrennt von `DiscoverGroupSelectionResolver`, damit der Einzelwert-Pfad
/// unverändert weiterläuft, solange ihn noch jemand nutzt (PR 1 ändert kein App-Verhalten).

/// Höchstzahl gleichzeitig gewählter Entdecken-Kategorien **je Art** (Filme, Serien).
///
/// **Stand 2026-09-05: eine Annahme, kein Messwert** (Nutzerentscheid, Plan §3.4). Die
/// Speicherrechnung spricht dagegen — sechs Entdecken-Reihen ergeben zusammen mit Weiterschauen,
/// Favoriten und den zwei Trend-Reihen zehn Reihen à 20 Plakaten, also rund 117 MB gegen einen
/// 64-MB-Bildspeicher (`PosterImageCache`). Der Fehlerfall ist gutartig: verdrängte Plakate werden
/// beim Schieben von der Platte nachgeladen, es stürzt nichts ab und es wird nichts falsch
/// angezeigt. Genau deshalb steht die Zahl hier als **eine** benannte Konstante: Ergibt die
/// nachzuholende Messung etwas anderes, ist das eine Zeile.
public enum DiscoverRailLimit {
    /// Höchstzahl je Art. Gilt zweifach — im Wähler **und** im Lader (Plan §8): ein Deckel, den
    /// nur die Oberfläche kennt, ist keiner. Alte Stände, Gerätewechsel und Handbearbeitung an
    /// den Einstellungen kämen sonst ungedeckelt durch.
    public static let perKind = 3
}

/// Geräte-lokaler Auswahlzustand einer Entdecken-**Liste**.
///
/// Drei unterscheidbare Zustände — dieselbe Trennung wie beim Einzelwert, nur eine Ebene weiter:
///
/// - `.unset`: noch nie gewählt. Der Resolver setzt die größte Gruppe nur als Anzeige ein.
/// - `.selected(groupTitles: [])`: **bewusst leer**. Der Nutzer hat alle Kategorien abgewählt;
///   das ist eine Entscheidung, keine Lücke, und wird deshalb **nicht** geheilt.
/// - `.selected(groupTitles: [...])`: die Liste in Anzeigereihenfolge. `nil` bleibt darin ein
///   echter Eintrag — der „Ohne Gruppe"-Bucket.
public enum DiscoverGroupSelectionListState: Sendable, Equatable, Codable {
    case unset
    case selected(groupTitles: [String?])
}

/// Stabiler UserDefaults-Schlüssel der Listenfassung.
///
/// **Bewusst ein anderer Schlüssel als der Einzelwert** (`discoverGroupSelection.` im Singular):
/// Ein alter App-Stand, der nur den Einzelwert kennt, findet ihn unverändert vor und läuft weiter.
/// Gruppentitel werden nie in den Schlüssel eingebettet — Quelle und Art bilden feste, getrennte
/// Komponenten, genau wie in `DiscoverGroupSelectionStorageKey`.
public struct DiscoverGroupSelectionListStorageKey: Sendable, Equatable, Hashable {
    public let rawValue: String

    public init(sourceID: UUID, kind: ChannelKind) {
        rawValue = "discoverGroupSelections.\(sourceID.uuidString.lowercased()).\(kind.rawValue)"
    }
}

extension DiscoverGroupSelectionResolver {
    /// Löst eine gespeicherte Liste gegen die real vorhandenen Gruppen auf.
    ///
    /// **Tote Einträge werden beim LESEN gefiltert, nicht persistiert entfernt.** Das ist der
    /// Kern: Eine Kategorie kann vorübergehend fehlen, weil sie ausgeblendet ist
    /// (`HiddenGroup`), weil der Anbieter sie umbenannt hat oder weil der Katalog gerade neu
    /// importiert wird. Würde der Eintrag dabei aus dem Speicher gelöscht, käme die Kategorie
    /// nach dem Wiedereinblenden nicht zurück — der Nutzer müsste sie neu wählen, ohne je etwas
    /// abgewählt zu haben.
    ///
    /// Nur wenn **alle** Einträge tot sind und der Zustand nicht bewusst leer war, greift derselbe
    /// Anzeige-Fallback wie beim Einzelwert: die größte Gruppe, ohne sie festzuschreiben.
    ///
    /// Der Deckel (`DiscoverRailLimit.perKind`) wird hier ebenfalls angewendet — ein zu langer
    /// gespeicherter Stand darf nicht über den Lader hinaus wirken (Plan §8).
    public static func resolveList(
        available: [ChannelGroupSummary],
        stored: DiscoverGroupSelectionListState,
        limit: Int = DiscoverRailLimit.perKind
    ) -> [ChannelGroupSummary] {
        resolveList(
            available: available,
            stored: stored,
            limit: limit,
            localizedComparison: { $0.localizedStandardCompare($1) }
        )
    }

    /// Test-Seam für den `.orderedSame`-Fall — dieselbe Naht wie beim Einzelwert-`resolve`.
    static func resolveList(
        available: [ChannelGroupSummary],
        stored: DiscoverGroupSelectionListState,
        limit: Int,
        localizedComparison: (String, String) -> ComparisonResult
    ) -> [ChannelGroupSummary] {
        guard !available.isEmpty else { return [] }

        if case let .selected(groupTitles) = stored {
            // Bewusst leer: keine Reihe dieser Art, und ausdrücklich keine Heilung.
            guard !groupTitles.isEmpty else { return [] }
            let matched = matchedGroups(for: groupTitles, in: available, limit: limit)
            if !matched.isEmpty { return matched }
            // Alle Einträge tot — fällt unten in denselben Fallback wie `.unset`.
        }

        let fallback = largestGroup(in: available, localizedComparison: localizedComparison)
        guard let fallback else { return [] }
        return [fallback]
    }

    /// Die gespeicherten Titel in **Speicherreihenfolge** auf vorhandene Gruppen abgebildet.
    ///
    /// Die Reihenfolge stammt bewusst aus der Liste, nicht aus `available`: Sie ist die vom
    /// Nutzer gewählte Anzeigereihenfolge. Dubletten fallen weg — zwei Reihen desselben Inhalts
    /// wären für niemanden nützlich und kosteten doppelt Plakat-Budget.
    /// Die gespeicherten Titel auf vorhandene Gruppen abgebildet — **ohne** Heilung.
    ///
    /// Das ist der Unterschied zu `resolveList`: Eine leere Liste bleibt hier leer, statt auf die
    /// größte Gruppe zu fallen. Genau das braucht die Oberfläche nach einem Tippen (B-786 PR 3):
    /// Sie muss den neuen Stand **sofort** anzeigen, und „alles abgewählt" ist dabei ein gültiges
    /// Ergebnis, kein Anlass zur Selbstheilung.
    public static func groups(
        matching groupTitles: [String?],
        in available: [ChannelGroupSummary],
        limit: Int = DiscoverRailLimit.perKind
    ) -> [ChannelGroupSummary] {
        matchedGroups(for: groupTitles, in: available, limit: limit)
    }

    private static func matchedGroups(
        for groupTitles: [String?],
        in available: [ChannelGroupSummary],
        limit: Int
    ) -> [ChannelGroupSummary] {
        var seen: Set<String?> = []
        var matched: [ChannelGroupSummary] = []
        for groupTitle in groupTitles {
            guard matched.count < limit else { break }
            guard seen.insert(groupTitle).inserted else { continue }
            guard let group = available.first(where: { $0.groupTitle == groupTitle }) else { continue }
            matched.append(group)
        }
        return matched
    }
}

extension DiscoverGroupSelectionResolver {
    /// Welcher Kategorie die Start-Bühne folgt, solange sie keine eigene Wahl hat (B-786).
    ///
    /// **Der erste Eintrag der Liste ist nicht dasselbe wie die erste sichtbare Reihe.** Steht in
    /// der Liste `[A, B]` und A ist ausgeblendet oder vom Anbieter umbenannt, zeigen die
    /// Entdecken-Reihen `[B]` — der rohe erste Eintrag wäre aber weiterhin A. Die Bühne fiele dann
    /// mangels A auf die größte Gruppe zurück und zeigte etwas Drittes, während die Beschriftung
    /// „Wie die erste Filme-Reihe" verspricht, dass sie B zeigt.
    ///
    /// Deshalb wird der Follow-Wert gegen **dieselbe** Auflösung gebildet, die auch die Reihen
    /// erzeugt. Bleibt nichts übrig, ist die Antwort `.unset` und nicht etwa „keine Bühne": Der
    /// Aufrufer fällt dann auf die größte Gruppe zurück, ohne diesen Fallback festzuschreiben.
    public static func stageFollowSelection(
        available: [ChannelGroupSummary],
        storedList: DiscoverGroupSelectionListState
    ) -> DiscoverGroupSelectionState {
        // Ausdrücklich OHNE den Fallback der Listen-Auflösung: Ein `.unset` muss hier `.unset`
        // bleiben, damit die Bühne ihren eigenen Weg geht, statt einen geerbten Fallback zu erben.
        guard case let .selected(groupTitles) = storedList, !groupTitles.isEmpty else {
            return .unset
        }
        // Ohne den Listen-Anzeige-Fallback: Eine vollständig tote Liste darf die Bühne nicht auf
        // die größte Gruppe heften, sonst folgte sie nicht mehr den Entdecken-Reihen.
        guard let first = groups(matching: groupTitles, in: available).first else { return .unset }
        return .selected(groupTitle: first.groupTitle)
    }
}

/// **Die Auswahl, wie sie auf dem Bildschirm erscheint** (B-786, Umbau nach PR #484).
///
/// Die Oberfläche hält keine eigene Kopie der Auswahl mehr, sondern leitet sie bei jedem Zeichnen
/// aus dem Speicher ab. Der Speicher ist damit die einzige Wahrheit — und weil er synchron
/// lesbar ist, kann die Ableitung nie veralten.
///
/// **Warum das eine eigene Funktion ist und nicht `resolveList` an der Aufrufstelle:** Der Name
/// sagt, wofür das Ergebnis gedacht ist — die sichtbare Auswahl, nicht den Speicherstand.
public enum DiscoverGroupSelectionPresentation {
    /// - Parameter stored: der gespeicherte Stand, synchron gelesen.
    /// - Returns: die anzuzeigenden Kategorien in Auswahlreihenfolge; leer, wenn der Nutzer alle
    ///   abgewählt hat.
    public static func selected(
        groups: [ChannelGroupSummary],
        stored: DiscoverGroupSelectionListState,
        limit: Int = DiscoverRailLimit.perKind
    ) -> [ChannelGroupSummary] {
        DiscoverGroupSelectionResolver.resolveList(
            available: groups, stored: stored, limit: limit
        )
    }
}
