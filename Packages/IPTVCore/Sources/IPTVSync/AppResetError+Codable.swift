import Foundation
import IPTVModels

/// Handgeschriebenes `Codable` für `AppResetError` (B-738), ausgelagert aus `AppResetEngine.swift`
/// (Datei-Längen-Lint) — reine (De-)Serialisierung, keine Reset-Logik.
///
/// `stepFailed` trägt seit dieser Version zwei zusätzliche Felder (`domain`/`code`), und
/// `markerWriteFailed` ist ganz neu. Ein synthetisierter Decoder würde einen VOR dieser Version
/// geschriebenen Marker (`stepFailed` nur mit `step`) als unlesbar verwerfen — genau die Klasse
/// Fehler, die `AppResetPersistedState.init(from:)` schon einmal vermeidet. Die Draht-Form bleibt
/// exakt die des synthetisierten Vorgängers (ein Schlüssel pro Case, verschachtelter Container mit
/// den Feldnamen) — nur `stepFailed` liest `domain`/`code` per `decodeIfPresent` und fällt auf
/// `nil`/`0` zurück.
extension AppResetError {
    /// **Die Allowlist gilt auch beim Einlesen**. Geschrieben wird
    /// bereits sanitisiert, und die Anzeige filtert ohnehin ein zweites Mal — aber ein geladener
    /// Zettel wird zurückgeschrieben (`abandon()` und der Fehler-Catch speichern den geladenen
    /// Stand erneut). Ohne diesen Filter könnte ein von Hand veränderter Zettel einen fremden
    /// Bereichsnamen round-trippen, und die Zusage am Enum („trägt nie Fremdtext") gälte nur für
    /// den Schreibpfad statt strukturell.
    static func allowedDomain(_ domain: String?) -> String? {
        guard let domain, UserFacingErrorText.displayableDomains.contains(domain) else { return nil }
        return domain
    }
}

extension AppResetError: Codable {
    private enum CodingKeys: String, CodingKey {
        case keinFortschritt, seitenlimit, keychainFailed, stepFailed
        case markerClearFailed, unreadableMarkerAbandoned, unreadableMarker, markerWriteFailed
    }
    private enum VerbleibendKeys: String, CodingKey { case verbleibend }
    /// `keychainFailed`s einziger, unbenannter assoziierter Wert. Der Rohwert `"_0"` ist Pflicht —
    /// exakt der Feldname, den der frühere synthetisierte Codable für einen unbenannten Enum-
    /// Payload erzeugt (per `swift`-REPL geprüft). Der Fall-Name selbst (`unlabeledValue`)
    /// vermeidet nur den SwiftLint-`identifier_name`-Fund für einen mit Ziffer beginnenden Bezeichner.
    private enum UnlabeledKeys: String, CodingKey { case unlabeledValue = "_0" }
    private enum StepPayloadKeys: String, CodingKey { case step, domain, code }
    private enum DomainCodePayloadKeys: String, CodingKey { case domain, code }
    private struct EmptyPayload: Codable {}

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let key = container.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath, debugDescription: "AppResetError: kein Case-Schlüssel gefunden"
            ))
        }
        switch key {
        case .keinFortschritt:
            let nested = try container.nestedContainer(keyedBy: VerbleibendKeys.self, forKey: .keinFortschritt)
            self = .keinFortschritt(verbleibend: try nested.decode(Int.self, forKey: .verbleibend))
        case .seitenlimit:
            let nested = try container.nestedContainer(keyedBy: VerbleibendKeys.self, forKey: .seitenlimit)
            self = .seitenlimit(verbleibend: try nested.decode(Int.self, forKey: .verbleibend))
        case .keychainFailed:
            let nested = try container.nestedContainer(keyedBy: UnlabeledKeys.self, forKey: .keychainFailed)
            self = .keychainFailed(try nested.decode(Int32.self, forKey: .unlabeledValue))
        case .stepFailed:
            let nested = try container.nestedContainer(keyedBy: StepPayloadKeys.self, forKey: .stepFailed)
            let step = try nested.decode(AppResetStep.self, forKey: .step)
            let domain = try nested.decodeIfPresent(String.self, forKey: .domain)
            let code = try nested.decodeIfPresent(Int.self, forKey: .code) ?? 0
            self = .stepFailed(step: step, domain: AppResetError.allowedDomain(domain), code: code)
        case .markerClearFailed:
            self = .markerClearFailed
        case .unreadableMarkerAbandoned:
            self = .unreadableMarkerAbandoned
        case .unreadableMarker:
            self = .unreadableMarker
        case .markerWriteFailed:
            let nested = try container.nestedContainer(keyedBy: DomainCodePayloadKeys.self, forKey: .markerWriteFailed)
            let domain = try nested.decodeIfPresent(String.self, forKey: .domain)
            let code = try nested.decodeIfPresent(Int.self, forKey: .code) ?? 0
            self = .markerWriteFailed(domain: AppResetError.allowedDomain(domain), code: code)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .keinFortschritt(let verbleibend):
            var nested = container.nestedContainer(keyedBy: VerbleibendKeys.self, forKey: .keinFortschritt)
            try nested.encode(verbleibend, forKey: .verbleibend)
        case .seitenlimit(let verbleibend):
            var nested = container.nestedContainer(keyedBy: VerbleibendKeys.self, forKey: .seitenlimit)
            try nested.encode(verbleibend, forKey: .verbleibend)
        case .keychainFailed(let status):
            var nested = container.nestedContainer(keyedBy: UnlabeledKeys.self, forKey: .keychainFailed)
            try nested.encode(status, forKey: .unlabeledValue)
        case .stepFailed(let step, let domain, let code):
            var nested = container.nestedContainer(keyedBy: StepPayloadKeys.self, forKey: .stepFailed)
            try nested.encode(step, forKey: .step)
            try nested.encodeIfPresent(domain, forKey: .domain)
            try nested.encode(code, forKey: .code)
        case .markerClearFailed:
            try container.encode(EmptyPayload(), forKey: .markerClearFailed)
        case .unreadableMarkerAbandoned:
            try container.encode(EmptyPayload(), forKey: .unreadableMarkerAbandoned)
        case .unreadableMarker:
            try container.encode(EmptyPayload(), forKey: .unreadableMarker)
        case .markerWriteFailed(let domain, let code):
            var nested = container.nestedContainer(keyedBy: DomainCodePayloadKeys.self, forKey: .markerWriteFailed)
            try nested.encodeIfPresent(domain, forKey: .domain)
            try nested.encode(code, forKey: .code)
        }
    }
}
