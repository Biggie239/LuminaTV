import SwiftUI
import IPTVModels
import IPTVSync

// MARK: - Text-Bausteine

extension ImportStage {
    /// Für direkte `Text(...)`-Anzeige der Zeile. Dieselbe `.channels`-Stufe heißt je nach
    /// Quelltyp anders: Xtream trennt Live/VOD/Serien strukturell, M3U liefert eine flache
    /// Kanal-Liste — „Live" wäre dort irreführend.
    func title(kind: SourceKind?) -> LocalizedStringKey {
        switch self {
        case .channels: kind == .xtream ? "Live" : "Kanäle"
        case .vod: "Filme"
        case .series: "Serien"
        case .epg: "Programmführer (EPG)"
        }
    }

    /// Kurzname im Stufenraster des Import-Vollbilds (B-970): Der Programmführer heißt dort
    /// „TV-Programm“ wie in den Einstellungen, damit zwei Kapseln nebeneinander passen.
    func gridTitle(kind: SourceKind?) -> String {
        switch self {
        case .epg: String(localized: "TV-Programm")
        case .channels, .vod, .series: titleText(kind: kind)
        }
    }

    /// Dieselbe Beschriftung als aufgelöster `String` — für Interpolation in VoiceOver-Labels.
    func titleText(kind: SourceKind?) -> String {
        switch self {
        case .channels:
            if kind == .xtream {
                String(localized: "Live")
            } else {
                String(localized: "Kanäle")
            }
        case .vod: String(localized: "Filme")
        case .series: String(localized: "Serien")
        case .epg: String(localized: "Programmführer (EPG)")
        }
    }
}

/// `affectedAreasText` wird auch vom Import-Controller für die Warteschlangen-Bilanz verwendet.
extension ImportSummary {
    var countsSummary: String {
        if programmeCount > 0 {
            return "\(CountedText.channels(channelCount)) · \(CountedText.programmes(programmeCount))"
        }
        return CountedText.channels(channelCount)
    }

    /// Reine, bereits lokalisierte Bereichsnamen-Liste für nicht geladene Stufen.
    var affectedAreasText: String? {
        guard !partialFailures.isEmpty else { return nil }
        var affectedAreas: [String] = []
        if partialFailures.contains(.vod) { affectedAreas.append(String(localized: "Filme (VOD)")) }
        if partialFailures.contains(.series) { affectedAreas.append(String(localized: "Serien")) }
        if partialFailures.contains(.epg) { affectedAreas.append(String(localized: "Programmführer (EPG)")) }
        return affectedAreas.formatted(.list(type: .and))
    }

    /// Aufzählender Hinweistext für nicht geladene Bereiche im Abschluss-Overlay.
    var partialFailureSummary: String? {
        guard let joinedAreas = affectedAreasText else { return nil }
        return String(localized: "\(String(joinedAreas)) konnten nicht geladen werden.")
    }
}
