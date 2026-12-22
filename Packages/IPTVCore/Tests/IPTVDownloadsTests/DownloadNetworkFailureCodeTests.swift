import Testing
import Foundation
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die geteilte Netzfehler-Liste beider Download-Wege (B-700).
///
/// **Warum diese Datei existiert.** Die Frage „lohnt sich für diesen Systemfehler ein späterer
/// Versuch?" stand zweimal im Code, und die beiden Aufzählungen waren auseinandergelaufen: Dem
/// Auflöse-Weg fehlte `.internationalRoamingOff`. Aufgefallen ist das niemandem, weil es für den
/// Auflöse-Weg **gar keinen Test gab** — die eine geprüfte Liste war die vollständige.
///
/// Diese Tests prüfen deshalb nicht nur Werte, sondern die **Übereinstimmung beider Wege**.
///
/// **Die Grenze dieser Zusage, ehrlich benannt**: Rot gibt
/// es für jeden Code, der unten in `sharedCodes` steht. Trüge jemand einen **neuen** Netzcode
/// direkt in den lokalen Switch von `DownloadTransferAssessment.failureReason` ein, statt in den
/// geteilten Klassifizierer, liefen die Listen wieder auseinander und diese Datei bliebe grün —
/// sie kennt den neuen Code ja nicht. Dagegen schützt keine Zusicherung, sondern nur der Ort:
/// Der lokale Switch enthält ausschließlich Codes, die es beim Ablegen einer Datei gibt.
@Suite struct DownloadNetworkFailureCodeTests {

    /// Die geteilte Liste als Spezifikation — bewusst hier ausgeschrieben und nicht aus dem
    /// Produktivcode geholt: Ein Test, der seine Erwartung von der geprüften Stelle bezieht,
    /// prüft nichts.
    private static let sharedCodes: [(URLError.Code, DownloadFailureReason)] = [
        (.notConnectedToInternet, .networkUnavailable),
        (.networkConnectionLost, .networkUnavailable),
        (.cannotFindHost, .networkUnavailable),
        (.cannotConnectToHost, .networkUnavailable),
        (.dnsLookupFailed, .networkUnavailable),
        (.dataNotAllowed, .networkUnavailable),
        (.internationalRoamingOff, .networkUnavailable),
        (.timedOut, .timedOut)
    ]

    @Test func bothPathsAgreeOnEverySharedNetworkCode() {
        for (code, expected) in Self.sharedCodes {
            #expect(DownloadNetworkFailureClassification.reason(for: code) == expected)
            #expect(DownloadTransferAssessment.failureReason(for: URLError(code)) == expected)
            #expect(DownloadCoordinator.failureReason(for: ResolveError.network(code)) == expected)
        }
    }

    /// Der eigentliche Befund von B-700, als Regressionstest festgenagelt.
    @Test func roamingOffNamesTheReasonInsteadOfBlamingTheTransfer() {
        #expect(DownloadCoordinator.failureReason(for: ResolveError.network(.internationalRoamingOff))
                == .networkUnavailable)
    }

    /// **Die Asymmetrie ist Absicht, kein zweiter B-700.** Die beiden Datei-Codes entstehen erst
    /// beim Ablegen einer empfangenen Datei; `.cancelled` ist keine Netzaussage. An der Auflösung
    /// fallen alle drei auf den allgemeinen Grund — genau wie vor B-700, also kein Rückschritt.
    /// Dass `.cancelled` den Auflöse-Weg theoretisch erreichen kann, ist hier mitgeprüft.
    @Test func transferOnlyCodesStayOutOfTheSharedList() {
        let transferOnly: [(URLError.Code, DownloadFailureReason)] = [
            (.cancelled, .transferInterrupted),
            (.cannotCreateFile, .storageUnavailable),
            (.cannotWriteToFile, .storageUnavailable)
        ]
        for (code, transferReason) in transferOnly {
            #expect(DownloadNetworkFailureClassification.reason(for: code) == nil)
            #expect(DownloadTransferAssessment.failureReason(for: URLError(code)) == transferReason)
            #expect(DownloadCoordinator.failureReason(for: ResolveError.network(code))
                    == .transferFailed)
        }
    }

    /// Unwissen ist keine Netzaussage: Ein unbekannter Code und ein fehlender Code führen auf
    /// beiden Wegen zum allgemeinen Grund.
    @Test func anUnknownOrMissingCodeFallsBackOnBothPaths() {
        #expect(DownloadNetworkFailureClassification.reason(for: .badServerResponse) == nil)
        #expect(DownloadNetworkFailureClassification.reason(for: nil) == nil)

        #expect(DownloadTransferAssessment.failureReason(for: URLError(.badServerResponse))
                == .transferFailed)
        #expect(DownloadCoordinator.failureReason(for: ResolveError.network(.badServerResponse))
                == .transferFailed)
        #expect(DownloadCoordinator.failureReason(for: ResolveError.network(nil)) == .transferFailed)
    }

    /// Die nicht-netzbezogenen `ResolveError`-Fälle bleiben unberührt — die Umstellung darf den
    /// endgültigen Grund „Quelle nicht verfügbar" nicht in einen wiederholbaren verwandeln.
    @Test func nonNetworkResolveErrorsKeepTheirFinalReason() {
        for error in [ResolveError.missingCredential, .invalidSource, .unsupportedKind,
                      .channelNotFound] {
            #expect(DownloadCoordinator.failureReason(for: error) == .sourceUnavailable)
        }
        struct Foreign: Error {}
        #expect(DownloadCoordinator.failureReason(for: Foreign()) == .transferFailed)
    }

    /// ADR 0002 auch auf diesem Weg: Der geteilte Klassifizierer sieht ausschließlich einen Code.
    /// Es gibt keinen Parameter, über den eine Adresse samt Zugangsdaten hereinkommen könnte —
    /// und das Ergebnis ist ein geschlossener Enum-Fall.
    @Test func theSharedClassifierNeverSeesAnAddress() {
        let reason = DownloadNetworkFailureClassification.reason(for: .timedOut)
        #expect(reason == .timedOut)
        #expect(reason?.rawValue.contains("http") == false)
    }
}
