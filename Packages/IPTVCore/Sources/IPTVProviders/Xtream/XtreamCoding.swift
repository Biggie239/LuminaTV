import Foundation
import IPTVModels

/// Xtream-Panels liefern Zahlenwerte inkonsistent — mal als JSON-Zahl, mal als String
/// (z.B. `"stream_id": 101` in einem Panel, `"stream_id": "101"` in einem anderen).
/// Dieser Property Wrapper dekodiert beide Formen tolerant zu `Int`.
@propertyWrapper
public struct IntOrString: Codable, Sendable, Equatable {
    public var wrappedValue: Int

    public init(wrappedValue: Int) {
        self.wrappedValue = wrappedValue
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let intValue = try? container.decode(Int.self) {
            wrappedValue = intValue
            return
        }
        if let stringValue = try? container.decode(String.self) {
            if let intValue = Int(stringValue) { wrappedValue = intValue; return }
            // Dezimal-Strings (z.B. "101.0"); `Int(exactly:)` statt `Int(Double)` → kein Trap bei NaN/zu groß.
            if let doubleValue = Double(stringValue), let intValue = Int(exactly: doubleValue.rounded(.towardZero)) { wrappedValue = intValue; return }
        }
        if let doubleValue = try? container.decode(Double.self), let intValue = Int(exactly: doubleValue.rounded(.towardZero)) {
            wrappedValue = intValue
            return
        }
        throw DecodingError.typeMismatch(
            Int.self,
            DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Erwartete Int oder String-kodierten Int")
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

/// **Die TMDB-Nummer des Panels** (B-908, Regel 3.2.1) — nur für die `tmdb`-Felder.
///
/// Anders als `IntOrStringOptional` liest er verunstaltete Rohwerte wie `835767-` oder
/// `/793961` als Nummer und lehnt `0`, leere Werte und zwei getrennte Ziffernblöcke (`12/34`)
/// ab; die Regel steht in `TMDBNumber`. Zahlen kommen als `Int` oder `Double`; nur positive
/// Werte zählen.
@propertyWrapper
public struct TMDBNumberOrString: Codable, Sendable, Equatable {
    public var wrappedValue: Int?

    public init(wrappedValue: Int?) {
        self.wrappedValue = wrappedValue
    }

    public init(from decoder: Decoder) throws {
        // Eine Regel für alle Formen; dieselbe liest die B-908-Messung.
        wrappedValue = try TMDBNumberField(from: decoder).value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

/// Wie `IntOrString`, aber optional — für Felder, die ganz fehlen oder `null` sein können.
@propertyWrapper
public struct IntOrStringOptional: Codable, Sendable, Equatable {
    public var wrappedValue: Int?

    public init(wrappedValue: Int?) {
        self.wrappedValue = wrappedValue
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            wrappedValue = nil
            return
        }
        if let intValue = try? container.decode(Int.self) {
            wrappedValue = intValue
            return
        }
        if let stringValue = try? container.decode(String.self) {
            if let intValue = Int(stringValue) { wrappedValue = intValue; return }
            if let doubleValue = Double(stringValue) { wrappedValue = Int(exactly: doubleValue.rounded(.towardZero)); return }
            wrappedValue = nil
            return
        }
        if let doubleValue = try? container.decode(Double.self) {
            wrappedValue = Int(exactly: doubleValue.rounded(.towardZero))
            return
        }
        wrappedValue = nil
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

/// Für Felder wie `rating`, die je nach Panel als String (`"7.8"`) oder als Zahl (`6`)
/// kodiert sein können. Normalisiert beide Formen tolerant zu `String`, optional —
/// fehlt das Feld oder ist es unlesbar, wird `nil` geliefert statt zu werfen.
@propertyWrapper
public struct StringOrNumberOptional: Codable, Sendable, Equatable {
    public var wrappedValue: String?

    public init(wrappedValue: String?) {
        self.wrappedValue = wrappedValue
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            wrappedValue = nil
            return
        }
        if let stringValue = try? container.decode(String.self) {
            wrappedValue = stringValue
            return
        }
        if let intValue = try? container.decode(Int.self) {
            wrappedValue = String(intValue)
            return
        }
        if let doubleValue = try? container.decode(Double.self) {
            wrappedValue = String(doubleValue)
            return
        }
        wrappedValue = nil
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

/// B-889: `backdrop_path` kommt je nach Panel als Array von URL-Strings, als einzelner String,
/// als `null`, als leeres Array oder gar nicht. Dieser Wrapper normalisiert alles zu `[String]`
/// und **wirft nie**: Fremdelemente (null, Zahlen, Objekte) werden übersprungen, ein
/// Fremdtyp als Feldwert (Objekt, Zahl, Bool) ergibt `[]`. Encode immer als Array.
@propertyWrapper
public struct StringListOrString: Codable, Sendable, Equatable {
    public var wrappedValue: [String]

    public init(wrappedValue: [String]) {
        self.wrappedValue = wrappedValue
    }

    /// Verbraucht ein beliebiges Element eines Arrays, ohne es zu lesen.
    private struct Skipped: Decodable {
        init(from decoder: Decoder) throws {}
    }

    public init(from decoder: Decoder) throws {
        guard let container = try? decoder.singleValueContainer(), !container.decodeNil() else {
            wrappedValue = []
            return
        }
        if let single = try? container.decode(String.self) {
            wrappedValue = [single]
            return
        }
        guard var list = try? decoder.unkeyedContainer() else {
            wrappedValue = []
            return
        }
        var result: [String] = []
        while !list.isAtEnd {
            if let value = try? list.decode(String.self) {
                result.append(value)
            } else if (try? list.decodeNil()) == true {
                continue
            } else if (try? list.decode(Skipped.self)) == nil {
                break
            }
        }
        wrappedValue = result
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue)
    }
}

/// B-889: Auswahl der ersten brauchbaren Querbild-Adresse aus `backdrop_path`.
public enum XtreamBackdrop {
    /// Erste Adresse in Anbieter-Reihenfolge, die getrimmt nicht leer ist, das Schema http/https
    /// (Groß-/Kleinschreibung egal) und einen Host hat. Alles andere (ftp:, file:, relative Pfade,
    /// Adressen ohne Host) wird verworfen.
    public static func firstUsableURL(in candidates: [String]) -> String? {
        for raw in candidates {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let components = URLComponents(string: trimmed),
                  let scheme = components.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  let host = components.host, !host.isEmpty
            else { continue }
            return trimmed
        }
        return nil
    }
}

// MARK: - Fehlende Keys → nil

/// Bei einem Property-Wrapper auf einem optionalen Feld (`@IntOrStringOptional var x: Int?`)
/// synthetisiert Swift `decode(Wrapper.self, forKey:)` — **nicht** `decodeIfPresent`. Fehlt der
/// Key ganz (bei Xtream-Panels häufig), würde das `keyNotFound` werfen und den ganzen Parse killen.
/// Diese Overloads fangen den fehlenden Key ab und liefern einen nil-Wrapper.
extension KeyedDecodingContainer {
    public func decode(_ type: IntOrStringOptional.Type, forKey key: Key) throws -> IntOrStringOptional {
        try decodeIfPresent(type, forKey: key) ?? IntOrStringOptional(wrappedValue: nil)
    }

    public func decode(_ type: TMDBNumberOrString.Type, forKey key: Key) throws -> TMDBNumberOrString {
        try decodeIfPresent(type, forKey: key) ?? TMDBNumberOrString(wrappedValue: nil)
    }

    public func decode(_ type: StringOrNumberOptional.Type, forKey key: Key) throws -> StringOrNumberOptional {
        try decodeIfPresent(type, forKey: key) ?? StringOrNumberOptional(wrappedValue: nil)
    }

    public func decode(_ type: StringListOrString.Type, forKey key: Key) throws -> StringListOrString {
        try decodeIfPresent(type, forKey: key) ?? StringListOrString(wrappedValue: [])
    }
}
