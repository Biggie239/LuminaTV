import Foundation
import Testing
@testable import IPTVModels

/// B-653: Die Zusage dieses Typs ist eine Grenze, keine Rechnung: Er sagt
/// „dieses Gerät hatte keinen Weg ins Netz" — und ausdrücklich nicht „irgendetwas am Netz war
/// kaputt". Der Test hält beide Seiten dieser Grenze fest, weil ein zu enger Wert den
/// B-653-Ablauf zurückbringt und ein zu weiter der Anzeige eine falsche Aussage einträgt.
@Suite("NoConnectionClassification")
struct NoConnectionClassificationTests {

    /// Das Gerät hat keinen Weg ins Netz. `-1005` gehört dazu: Wird der Flugmodus WÄHREND einer
    /// laufenden Anfrage eingeschaltet, meldet iOS diesen Code statt `-1009` — genau der Ablauf
    /// aus dem ursprünglichen B-653-Befund.
    @Test("Kein Weg ins Netz")
    func keinWegInsNetz() {
        let codes: [URLError.Code] = [
            .notConnectedToInternet, .networkConnectionLost,
            .dataNotAllowed, .internationalRoamingOff
        ]
        for code in codes {
            #expect(NoConnectionClassification.indicatesNoConnection(code))
        }
    }

    /// Ein unerreichbarer oder langsamer Wirt ist keine Offline-Aussage — beides tritt bei bester
    /// Verbindung auf. Diese Fälle behalten deshalb die allgemeine Fehlerführung.
    @Test("Anbieterseitige Fehler sind kein Offline")
    func anbieterfehlerSindKeinOffline() {
        let codes: [URLError.Code] = [
            .cannotFindHost, .cannotConnectToHost, .timedOut,
            .badServerResponse, .cancelled
        ]
        for code in codes {
            #expect(!NoConnectionClassification.indicatesNoConnection(code))
        }
    }

    /// Unwissen ist keine Offline-Aussage: Ohne Code darf der gezielte Satz nicht erscheinen.
    @Test("Ohne Code keine Aussage")
    func ohneCodeKeineAussage() {
        #expect(!NoConnectionClassification.indicatesNoConnection(nil))
    }
}
