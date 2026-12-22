import Foundation
import Testing
@testable import IPTVSync

/// `AppResetError` wird im Reset-Marker persistiert (`AppResetPersistedState.lastFailure`) — ein
/// handgeschriebener Decoder ist deshalb Pflicht, sobald sich die Feldliste eines Case ändert
/// (B-738: `stepFailed` bekam `domain`/`code`, `markerWriteFailed` ist neu dazugekommen). Ohne
/// diese Tests bemerkt niemand, wenn ein VOR dieser Version geschriebener Marker plötzlich als
/// unlesbar gilt.
@Suite struct AppResetErrorCodableTests {
    private func roundtrip(_ error: AppResetError) throws -> AppResetError {
        let data = try JSONEncoder().encode(error)
        return try JSONDecoder().decode(AppResetError.self, from: data)
    }

    @Test func roundtripsEveryCase() throws {
        let cases: [AppResetError] = [
            .keinFortschritt(verbleibend: 3),
            .seitenlimit(verbleibend: 7),
            .keychainFailed(-25_300),
            .stepFailed(step: .deleteFiles, domain: NSCocoaErrorDomain, code: 4),
            .stepFailed(step: .deleteSynced, domain: nil, code: 0),
            .markerClearFailed,
            .unreadableMarkerAbandoned,
            .unreadableMarker,
            .markerWriteFailed(domain: NSPOSIXErrorDomain, code: 28),
            .markerWriteFailed(domain: nil, code: 0)
        ]
        for original in cases {
            #expect(try roundtrip(original) == original)
        }
    }

    /// Ein VOR B-738 geschriebener Marker kennt `stepFailed` nur mit `step` — kein `domain`, kein
    /// `code`. Das ist exakt die Draht-Form, die der frühere synthetisierte Codable erzeugt hätte
    /// (ein Schlüssel pro Case, verschachtelter Container mit den damaligen Feldnamen).
    @Test func decodesPreB738JSONForStepFailed() throws {
        let legacyJSON = Data(#"{"stepFailed":{"step":"deleteKeychain"}}"#.utf8)
        let decoded = try JSONDecoder().decode(AppResetError.self, from: legacyJSON)
        #expect(decoded == .stepFailed(step: .deleteKeychain, domain: nil, code: 0))
    }

    /// Alt-JSON der übrigen Fälle (unverändert seit vor B-738) muss ebenfalls weiter lesen.
    @Test func decodesPreB738JSONForUnchangedCases() throws {
        #expect(
            try JSONDecoder().decode(AppResetError.self, from: Data(#"{"markerClearFailed":{}}"#.utf8))
                == .markerClearFailed
        )
        #expect(
            try JSONDecoder().decode(AppResetError.self, from: Data(#"{"keinFortschritt":{"verbleibend":5}}"#.utf8))
                == .keinFortschritt(verbleibend: 5)
        )
        #expect(
            try JSONDecoder().decode(AppResetError.self, from: Data(#"{"keychainFailed":{"_0":-1}}"#.utf8))
                == .keychainFailed(-1)
        )
    }

    /// Ein Marker der Vorversion trägt kein `markerWriteFailed` — das Case ist neu. Das ist keine
    /// Rückwärtskompatibilitäts-Anforderung, nur eine Vorwärts-Zusage: Ein frisch geschriebener
    /// Marker mit diesem Case muss lesbar bleiben.
    @Test func decodesMarkerWriteFailedRoundtrip() throws {
        let error = AppResetError.markerWriteFailed(domain: "AVFoundationErrorDomain", code: -11_800)
        #expect(try roundtrip(error) == error)
    }
    /// **Die Allowlist gilt auch beim Einlesen**: Ein von Hand
    /// veränderter Zettel darf keinen fremden Bereichsnamen zurück in den Umlauf bringen —
    /// der geladene Stand wird an mehreren Stellen wieder gespeichert.
    @Test func decodingStripsAForeignDomainFromTheFile() throws {
        let roh = Data(#"{"stepFailed":{"step":"deleteFiles","domain":"com.fremd.Anbieter","code":7}}"#.utf8)
        let gelesen = try JSONDecoder().decode(AppResetError.self, from: roh)
        #expect(gelesen == .stepFailed(step: .deleteFiles, domain: nil, code: 7))
    }
}
