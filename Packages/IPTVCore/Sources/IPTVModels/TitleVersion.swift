import Foundation

/// **Qualitätsstufe einer Fassung** (B-908, Plan 5.1) — aus Titel oder Kategoriename gelesen.
/// Die Reihenfolge ist die Rangfolge der Vorauswahl: 4K vor Full HD vor HD vor SD vor unbekannt.
public enum VersionQuality: Int, Comparable, Sendable, CaseIterable {
    case unknown, sd, hd, fullHD, uhd

    public static func < (lhs: VersionQuality, rhs: VersionQuality) -> Bool { lhs.rawValue < rhs.rawValue }

    /// Kanonischer Kurztext der Kurzform; `unknown` hat keinen.
    public var shortText: String? {
        switch self {
        case .unknown: nil
        case .sd: "SD"
        case .hd: "HD"
        case .fullHD: "Full HD"
        case .uhd: "4K"
        }
    }

    /// Die beste Qualität und ein HDR-Hinweis aus beliebig vielen Texten (Titel, Kategorie).
    /// Gelesen werden nur Wörter aus der Tag-Liste von `TitleSanitizer.qualityTags`; „Full HD"
    /// als zwei Wörter zählt als Full HD, nicht als HD.
    public static func detect(in texts: [String]) -> (quality: VersionQuality, isHDR: Bool) {
        var best = VersionQuality.unknown
        var isHDR = false
        for text in texts {
            let words = text.uppercased()
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
                .map(String.init)
            for (index, word) in words.enumerated() {
                switch word {
                case "4K", "UHD", "2160P": best = max(best, .uhd)
                case "FHD", "1080P": best = max(best, .fullHD)
                case "HD":
                    let isFull = index > 0 && words[index - 1] == "FULL"
                    best = max(best, isFull ? .fullHD : .hd)
                case "720P": best = max(best, .hd)
                case "SD", "480P": best = max(best, .sd)
                case "HDR", "HDR10": isHDR = true
                default: break
                }
            }
        }
        return (best, isHDR)
    }
}

/// **Eine Fassung eines Titels als Eingabe** für `VersionLabel` und `TitleVersionPreference`.
///
/// Der Sprachcode kommt **vom Aufrufer** (Korrektur K12): `CategoryLanguageTagger` liegt in
/// `IPTVMetadata`, das von `IPTVModels` abhängt. Der Aufrufer bestimmt ihn erst aus dem
/// führenden Tag des Eintrags, dann aus der Kategorie, und übergibt den kanonischen Code
/// (`DE`, `EN`, …). Gesperrte Fassungen reicht der Aufrufer gar nicht erst herein: Ihre Namen
/// werden nie gebildet.
public struct TitleVersionCandidate: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let categoryName: String?
    public let languageCode: String?
    /// Stelle in der Playlist; kleiner heißt früher.
    public let playlistPosition: Int

    public init(id: String, name: String, categoryName: String? = nil, languageCode: String? = nil, playlistPosition: Int) {
        self.id = id
        self.name = name
        self.categoryName = categoryName
        self.languageCode = languageCode
        self.playlistPosition = playlistPosition
    }

    var quality: (quality: VersionQuality, isHDR: Bool) {
        VersionQuality.detect(in: [name, categoryName ?? ""])
    }
}

/// **Kurzform einer Fassung** (B-908, Plan 5.3), reiner Wertetyp ohne Oberfläche.
///
/// - Hauptzeile „Sprache · Qualität“, fehlende Teile entfallen (Sprache lokalisiert über `Locale`,
///   Qualität kanonisch: „4K“, „Full HD“, „HD“, „SD“, bei HDR mit Zusatz „HDR“).
/// - Untertitel ist der Kategoriename.
/// - Ist nichts ableitbar, ist der Kategoriename die Hauptzeile (dann ohne Untertitel); ohne
///   Kategorie der Rohname.
/// - Gleiche Hauptzeile bei gleicher Kategorie bekommt eine laufende Nummer (`ordinal`, ab 1,
///   in Eingabereihenfolge).
public struct VersionLabel: Sendable, Equatable {
    public let id: String
    public let title: String
    public let subtitle: String?
    /// Laufende Nummer, nur bei gleicher Hauptzeile und Kategorie.
    public let ordinal: Int?

    /// Hauptzeile samt laufender Nummer („Deutsch · 4K 2“).
    public var displayTitle: String { ordinal.map { "\(title) \($0)" } ?? title }

    /// Ein Etikett je Fassung, in Eingabereihenfolge.
    public static func labels(for candidates: [TitleVersionCandidate], locale: Locale = .current) -> [VersionLabel] {
        let drafts = candidates.map { draft(for: $0, locale: locale) }
        var totals: [DraftKey: Int] = [:]
        for draft in drafts { totals[draft.key, default: 0] += 1 }
        var seen: [DraftKey: Int] = [:]
        return drafts.map { draft in
            var ordinal: Int?
            if totals[draft.key, default: 0] > 1 {
                seen[draft.key, default: 0] += 1
                ordinal = seen[draft.key]
            }
            return VersionLabel(id: draft.id, title: draft.title, subtitle: draft.subtitle, ordinal: ordinal)
        }
    }

    private struct DraftKey: Hashable {
        let title: String
        let subtitle: String?
    }

    private struct Draft {
        let id: String
        let title: String
        let subtitle: String?
        var key: DraftKey { DraftKey(title: title, subtitle: subtitle) }
    }

    private static func draft(for candidate: TitleVersionCandidate, locale: Locale) -> Draft {
        let category = candidate.categoryName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let categoryName = (category?.isEmpty ?? true) ? nil : category
        var parts: [String] = []
        if let language = languageName(candidate.languageCode, locale: locale) { parts.append(language) }
        let detected = candidate.quality
        var qualityText = detected.quality.shortText
        if detected.isHDR { qualityText = qualityText.map { "\($0) HDR" } ?? "HDR" }
        if let qualityText { parts.append(qualityText) }

        if parts.isEmpty {
            return Draft(id: candidate.id, title: categoryName ?? candidate.name, subtitle: nil)
        }
        return Draft(id: candidate.id, title: parts.joined(separator: " · "), subtitle: categoryName)
    }

    private static func languageName(_ code: String?, locale: Locale) -> String? {
        guard let code = code?.trimmingCharacters(in: .whitespaces), !code.isEmpty else { return nil }
        return locale.localizedString(forLanguageCode: code.lowercased())?.localizedCapitalized ?? code.uppercased()
    }
}

/// **Vorauswahl einer Fassung** (B-908, Plan 5.1 mit E2 und E6), reine Funktion.
///
/// Reihenfolge, die erste zutreffende Stufe entscheidet:
/// 0. die Einstiegsfassung, wenn der Titel aus einer einzelnen Kategorie geöffnet wurde (E2);
/// 1. die gemerkte Fassung, wenn sie in der Liste steht;
/// 2. offline: eine heruntergeladene Fassung (E6) — mehrere bleiben im Rennen;
/// 3. die erste bevorzugte Gerätesprache, zu der es eine Fassung gibt;
/// 4. die beste Qualität;
/// 5. die früheste Playlist-Position.
public enum TitleVersionPreference {
    /// Die Kennung der vorausgewählten Fassung; `nil` nur bei leerer Liste.
    public static func preselected(
        from candidates: [TitleVersionCandidate],
        entryID: String? = nil,
        rememberedID: String? = nil,
        downloadedIDs: Set<String> = [],
        isOffline: Bool = false,
        preferredLanguages: [String] = []
    ) -> String? {
        guard !candidates.isEmpty else { return nil }
        // Offline zuerst auf abspielbare (heruntergeladene) Fassungen einschränken (E6); erst
        // in diesem Pool gelten Einstiegsfassung und gemerkte Fassung. Sonst verdrängte eine
        // gemerkte Streaming-Fassung offline die geladene.
        var pool = candidates
        if isOffline {
            let downloaded = pool.filter { downloadedIDs.contains($0.id) }
            if !downloaded.isEmpty { pool = downloaded }
        }
        if let entryID, pool.contains(where: { $0.id == entryID }) { return entryID }
        if let rememberedID, pool.contains(where: { $0.id == rememberedID }) { return rememberedID }

        for language in preferredLanguages {
            let matches = pool.filter { $0.languageCode?.caseInsensitiveCompare(language) == .orderedSame }
            if !matches.isEmpty {
                pool = matches
                break
            }
        }
        let bestQuality = pool.map { $0.quality.quality }.max() ?? .unknown
        pool = pool.filter { $0.quality.quality == bestQuality }
        return pool.min { $0.playlistPosition < $1.playlistPosition }?.id
    }

    /// Kanonische Sprachcodes (`DE`, `EN`) aus Gerätesprachen wie `de-DE` oder `en_US`,
    /// in der Reihenfolge des Geräts, ohne Doppelte.
    public static func deviceLanguageCodes(from identifiers: [String]) -> [String] {
        var seen = Set<String>()
        return identifiers.compactMap { identifier in
            let code = identifier.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map { $0.uppercased() }
            guard let code, !code.isEmpty, seen.insert(code).inserted else { return nil }
            return code
        }
    }
}
