import Foundation
import IPTVModels

/// Deep Link von der tvOS-Bühne (Top Shelf) in die App — B-747 PR 1.
///
/// **Eine Wahrheit für drei Prozesse:** Die Erweiterung BAUT diese URL, die App PARST sie,
/// und beide linken dieses Modul. Bau und Parse leben deshalb im selben Typ mit gemeinsamen
/// Tests — auseinanderlaufende Schreibweisen (die Fehlerklasse aus B-747s Schlüsseldienst,
/// „beide Seiten korrekt, über Verschiedenes") sind damit konstruktionsbedingt ausgeschlossen.
///
/// **Sicherheitsrahmen (Plan §3):** Der Link trägt ausschließlich lokale Kennungen — nie einen
/// Host, nie einen Pfad, nie Zugangsdaten. `sourceID` ist eine lokal vergebene UUID, `streamID`
/// ist ohne Serveradresse und Schlüsselbund bedeutungslos. Aufgelöst wird ausschließlich gegen
/// den lokalen Katalog; was sich nicht auflöst, wird verworfen. Wiedergabe kann dieser Weg
/// nicht auslösen (Nutzerentscheid 2026-08-31).
public struct TopShelfDeepLink: Sendable, Hashable {
    /// Registriert nur in der tvOS-Info.plist (iOS bekommt bewusst kein Schema).
    public static let scheme = "luminatv"
    /// Ein einziges Ziel in PR 1: die Detailseite. Der Host benennt die Aktion,
    /// damit künftige Ziele (z. B. eine Abschnitts-Übersicht) additiv bleiben.
    public static let detailHost = "detail"
    /// Obergrenze je Query-Wert. `streamID`s der Testquellen sind kurze Zahlen-/Wortketten;
    /// 256 Zeichen tragen jede legitime Kennung und schneiden Unfug ab, bevor er in ein
    /// SwiftData-Predicate gerät.
    public static let maxValueLength = 256

    public let kind: ChannelKind
    public let sourceID: UUID
    public let streamID: String

    public init?(kind: ChannelKind, sourceID: UUID, streamID: String) {
        // Dieselben Grenzen wie beim Parsen: Ein Link, den der Bauweg erzeugt,
        // muss den Parseweg immer überleben — sonst driften die Prozesse.
        guard !streamID.isEmpty, streamID.count <= Self.maxValueLength else { return nil }
        self.kind = kind
        self.sourceID = sourceID
        self.streamID = streamID
    }

    /// `luminatv://detail?kind=vod&source=<UUID>&stream=<ID>`
    public var url: URL? {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = Self.detailHost
        components.queryItems = [
            URLQueryItem(name: "kind", value: kind.rawValue),
            URLQueryItem(name: "source", value: sourceID.uuidString),
            URLQueryItem(name: "stream", value: streamID),
        ]
        return components.url
    }

    /// Parst streng: bekanntes Schema, bekannter Host, genau die drei erwarteten Parameter,
    /// jeder einmal, keiner leer, keiner überlang. Alles Nichtaufgezählte ⇒ `nil`.
    /// Grenzen VOR der Wertdeutung — eine überlange Kennung soll gar nicht erst
    /// `UUID(uuidString:)` oder ein Predicate erreichen.
    public init?(url: URL) {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == Self.scheme,
              components.host == Self.detailHost,
              let queryItems = components.queryItems,
              queryItems.count == 3
        else { return nil }

        var values: [String: String] = [:]
        for item in queryItems {
            guard let value = item.value,
                  !value.isEmpty,
                  value.count <= Self.maxValueLength,
                  values.updateValue(value, forKey: item.name) == nil
            else { return nil }
        }

        guard let kindRaw = values["kind"],
              let kind = ChannelKind(rawValue: kindRaw),
              let sourceRaw = values["source"],
              let sourceID = UUID(uuidString: sourceRaw),
              let streamID = values["stream"]
        else { return nil }

        self.kind = kind
        self.sourceID = sourceID
        self.streamID = streamID
    }
}
