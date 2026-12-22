import Foundation

/// **Die reine Rechnung hinter einer Fassungswahl** (B-908 P4a): aus den freien Fassungen eines Titels die
/// Reihenfolge der Auswahl, die Kurzformen und die vorausgewählte Fassung. Ohne Oberfläche, Speicher und Uhr; die
/// Regeln selbst liegen in `TitleVersionPreference` und `VersionLabel`, hier steht nur ihre Zusammensetzung.
///
/// - Die **angetippte** Fassung steht zuerst (E2), die übrigen nach `playlistPosition` (die Positionen selbst bleiben für die Vorauswahl erhalten).
/// - Die Vorauswahl ist der Einstieg, solange er im Pool steht; **offline** bevorzugt sie zuerst eine fertig geladene
///   freie Fassung (E6, L14). Nur Fassungen der übergebenen Liste zählen — ein Download einer gesperrten Fassung, die
///   gar nicht in der Liste steht, bleibt wirkungslos.
/// - Eine gültige Wahl des Nutzers (`selectedID`) bleibt bestehen, solange sie in der Liste steht.
/// - Der Sprachcode jedes Kandidaten kommt **vom Aufrufer** (K12): Er liest erst das führende Tag des Eintrags, dann
///   die Kategorie (`CategoryLanguageTagger` liegt in `IPTVMetadata`).
///
/// Aufrufer folgt mit dem neu geplanten Detailpaket (Plan §24); bis dahin ist die Rechnung nur durch Tests belegt.
public struct TitleVersionPlan: Sendable, Equatable {
    /// Ein Eintrag der Auswahl: Hauptzeile (Kurzform mit laufender Nummer) und Kategorie darunter.
    public struct Option: Sendable, Equatable, Identifiable {
        public let id: String
        public let title: String
        public let subtitle: String?
        public let isActive: Bool
    }

    /// Die Kennung der aktiven Fassung; `nil` nur bei leerer Liste.
    public let activeID: String?
    /// Die Auswahl in Anzeigereihenfolge: leer, solange es nicht mehr als eine Fassung gibt.
    public let options: [Option]

    /// Ob es etwas zu wählen gibt.
    public var offersChoice: Bool { options.count > 1 }

    public static func make(
        candidates: [TitleVersionCandidate], entryID: String, selectedID: String? = nil,
        isOffline: Bool = false, downloadedIDs: Set<String> = [], preferredLanguages: [String] = [],
        locale: Locale = .current
    ) -> TitleVersionPlan {
        guard !candidates.isEmpty else { return TitleVersionPlan(activeID: nil, options: []) }
        // Anzeige: die angetippte Fassung zuerst, die übrigen nach ihrer Playlist-Position (bei gleicher
        // Position bleibt die Eingabereihenfolge). Die Positionen selbst bleiben unverändert: Die
        // Vorauswahl entscheidet bei Gleichstand nach der echten Playlist-Position, nicht nach der Anzeige.
        let rest = candidates.enumerated().filter { $0.element.id != entryID }
            .sorted { ($0.element.playlistPosition, $0.offset) < ($1.element.playlistPosition, $1.offset) }
            .map(\.element)
        let ordered = candidates.filter { $0.id == entryID } + rest
        let languages = TitleVersionPreference.deviceLanguageCodes(from: preferredLanguages)
        let preselected = TitleVersionPreference.preselected(
            from: ordered, entryID: entryID, downloadedIDs: downloadedIDs, isOffline: isOffline,
            preferredLanguages: languages
        )
        let active: String
        if let selectedID, ordered.contains(where: { $0.id == selectedID }) {
            active = selectedID
        } else {
            active = preselected ?? entryID
        }
        let options = VersionLabel.labels(for: ordered, locale: locale).map {
            Option(id: $0.id, title: $0.displayTitle, subtitle: $0.subtitle, isActive: $0.id == active)
        }
        return TitleVersionPlan(activeID: active, options: options.count > 1 ? options : [])
    }
}
