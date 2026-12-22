import Foundation

/// Der gesamte Inhalt der Bühnen-Datei — B-747 PR 2.
///
/// Bewusst ein versionierter Umschlag: Die Erweiterung ist ein eigener Prozess, der nach einem
/// App-Update kurzzeitig noch die alte Fassung sein kann. Eine unbekannte Version führt nach
/// Invariante N3 zu „kein Inhalt", nie zu einem Deutungsversuch.
public struct TopShelfStageFile: Sendable, Equatable {
    /// Wird beim Lesen exakt verglichen. Neue Felder erfordern eine neue Nummer.
    public static let currentVersion = 2

    /// Entscheid Nr. 9 (reversibel): Nach zwei Wochen ohne neue Datei verfällt die Bühne.
    /// Ohne das zeigte ein monatelang ungenutztes Gerät steinalte Kacheln.
    public static let entryLifetime: TimeInterval = 14 * 24 * 60 * 60

    /// Entscheid: 10 Weiterschauen + 8 Entdecken.
    public static let maxContinueEntries = 10
    public static let maxDiscoverEntries = 8

    public let version: Int
    public let generatedAt: Date
    public let entries: [TopShelfStageEntry]

    /// Ab wann diese Datei als veraltet gilt (B-759).
    ///
    /// **Das ist eine INTERNE Grenze, keine Ansage an den Nutzer.** Bis zum 2026-09-01 wanderte
    /// derselbe Zeitpunkt als `expirationDate` an jede Kachel — und tvOS schrieb daraufhin „noch
    /// 14 Tage" sichtbar unter jedes Poster. Das Feld ist für Leihinhalte gedacht, die wirklich
    /// ablaufen; unsere tun das nicht. Die Grenze wird jetzt beim **Lesen** durchgesetzt, wo sie
    /// niemand sieht.
    ///
    /// Bewusst abgeleitet und nicht je Eintrag gespeichert: Alle Einträge einer Datei entstehen im
    /// selben Lauf, eine zweite Spalte trüge dieselbe Zahl n-mal und könnte auseinanderlaufen.
    public var staleAfter: Date { generatedAt.addingTimeInterval(Self.entryLifetime) }

    /// Zu alt, um noch gezeigt zu werden. Eine Datei aus der Zukunft gilt als frisch: Eine
    /// verstellte Uhr ist kein Grund, eine Bühne zu leeren, die gerade erst geschrieben wurde.
    public func isStale(now: Date) -> Bool { now > staleAfter }

    /// Nimmt die Einträge in der übergebenen Reihenfolge und macht sie bühnenfertig:
    /// Dubletten raus (dasselbe Sprungziel taucht nie zweimal auf, auch nicht über beide
    /// Abschnitte hinweg — Weiterschauen gewinnt, weil es weiter oben steht), danach je
    /// Abschnitt gedeckelt. Der Deckel steht hier und nicht beim Aufrufer, damit ihn kein
    /// zweiter Schreibweg umgehen kann.
    public init(generatedAt: Date, entries: [TopShelfStageEntry]) {
        self.version = Self.currentVersion
        // Auf ganze Sekunden abgeschnitten: Die Datei kodiert ISO-8601 OHNE Sekundenbruchteile.
        // Ohne das Abschneiden waere ein frisch gebauter Wert nicht gleich dem wieder gelesenen —
        // eine stille Falle fuer jeden spaeteren Vergleich und fuer jeden Test, der einen
        // Roundtrip prueft. Fuer eine Verfallsfrist von 14 Tagen ist die Sekunde fein genug.
        self.generatedAt = Date(
            timeIntervalSince1970: generatedAt.timeIntervalSince1970.rounded(.down)
        )

        var gesehen: Set<TopShelfDeepLink> = []
        var weiterschauen: [TopShelfStageEntry] = []
        var entdecken: [TopShelfStageEntry] = []
        for eintrag in entries {
            guard gesehen.insert(eintrag.link).inserted else { continue }
            switch eintrag.section {
            case .continueWatching:
                guard weiterschauen.count < Self.maxContinueEntries else { continue }
                weiterschauen.append(eintrag)
            case .discover:
                guard entdecken.count < Self.maxDiscoverEntries else { continue }
                entdecken.append(eintrag)
            }
        }
        self.entries = weiterschauen + entdecken
    }

    /// Die leere Bühne (Invariante N4): Quelle weg, App zurückgesetzt, nichts angefangen.
    /// Bewusst eine geschriebene leere Datei statt einer gelöschten — ein Altbestand, den
    /// niemand mehr aufräumt, ist der schlechtere Zustand.
    public static func empty(generatedAt: Date) -> TopShelfStageFile {
        TopShelfStageFile(generatedAt: generatedAt, entries: [])
    }

    public var isEmpty: Bool { entries.isEmpty }

    public func entries(in section: TopShelfStageEntry.Section) -> [TopShelfStageEntry] {
        entries.filter { $0.section == section }
    }
}

// MARK: - Codable

extension TopShelfStageFile: Codable {
    private enum CodingKeys: String, CodingKey {
        case version, generatedAt, entries
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .version)
        guard version == Self.currentVersion else {
            throw DecodingError.dataCorruptedError(
                forKey: .version, in: container,
                debugDescription: "Unbekannte Fassung \(version)."
            )
        }
        // Über den prüfenden Initializer, nicht über direkte Zuweisung: Eine von Hand
        // aufgeblähte Datei bekommt beim Lesen dieselben Deckel wie beim Schreiben.
        self.init(
            generatedAt: try container.decode(Date.self, forKey: .generatedAt),
            entries: try container.decode([TopShelfStageEntry].self, forKey: .entries)
        )
    }
}
