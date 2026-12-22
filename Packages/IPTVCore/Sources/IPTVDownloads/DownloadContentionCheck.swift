import Foundation
import IPTVModels

/// Das Urteil „Der Zugang wird gerade anderswo genutzt" (B-859) — **als reine Rechnung im Paket**,
/// nach dem Muster von `DownloadTransferAssessment`: Der URLSession-Adapter hat kein Test-Target,
/// also steht alles Entscheidbare hier, und im Adapter bleibt nur das Übersetzen von Rückrufen.
///
/// **Die Ausgangslage (gemessen):** Der Anbieter duldet je Zugang praktisch eine Verbindung. Eine
/// zweite bringt die erste zum Stillstand, sie endet später mit -1005, weitere Anfragen bekommen
/// eine Absage von rund 162 Byte. Der Hintergrunddienst wiederholt einen Transfer nach -1005
/// selbst, bekommt die Absage und meldet „erfolgreich" — die App sieht dann nur noch eine
/// abgelehnte Antwort, und der Teilstand ist beim Dienst bereits weg.
///
/// **Der Beleg ist „es kamen schon Bytes".** Ohne vorherige Bytes ist eine Absage die erste Antwort
/// des Anbieters — das bleibt „keine Mediendatei" (Nutzerentscheid 2026-11-02) und läuft über die
/// bisherigen Wege. Erst nach Bytes ist die Kappung ein Zeichen, dass jemand anderes den Zugang
/// genommen hat.
///
/// **Das Alphabet ist geschlossen** (Lehre aus `DownloadFailureRequeueMarker`: Aufzählen statt
/// Nachreichen). Es gibt keine weitere Eingabe als diese vier Beobachtungen mal „Bytes ja/nein":
///
/// | Bytes | Beobachtung | Urteil |
/// | --- | --- | --- |
/// | > 0 | -1005 | `contended`, fortsetzbar genau mit Fortsetzungsblock |
/// | > 0 | Antwort abgelehnt (kein 2xx, keine Mediendatei) | `contended`, nicht fortsetzbar |
/// | > 0 | andere Ablehnung (Manifest, Speicher) | `notContended` |
/// | > 0 | andere Fehler | `notContended` |
/// | beliebig | `.cancelled` mit eigener Vormerkung | `suspended`, fortsetzbar genau mit Block |
/// | beliebig | `.cancelled` ohne Vormerkung | `notContended` |
/// | 0 | alles übrige | `notContended` |
public enum DownloadContentionCheck {

    /// Was der Adapter am Auftragsende beobachtet hat — ohne je einen Fehler oder eine Adresse
    /// weiterzureichen (ADR 0002): nur geschlossene Fälle.
    public enum Observation: Sendable, Equatable {
        /// Fehlercode -1005 (`networkConnectionLost`). `hasResumeData`: Der Fehler trug einen
        /// Fortsetzungsblock.
        case connectionLost(hasResumeData: Bool)
        /// `didFinishDownloadingTo` wurde abgelehnt; `reason` ist das Urteil von
        /// `DownloadTransferAssessment.verdict`.
        case responseRejected(DownloadFailureReason)
        /// `.cancelled`. `byUs`: Der Abbruch war von uns als Zurückstellung vorgemerkt.
        case cancelled(byUs: Bool, hasResumeData: Bool)
        /// Jeder andere Fehlercode.
        case otherError
    }

    public enum Verdict: Sendable, Equatable {
        /// Die bisherigen Wege gelten unverändert.
        case notContended
        /// Der Anbieter hat den Transfer nach vorhandenen Bytes gekappt oder abgelehnt.
        case contended(resumable: Bool)
        /// Wir haben den Auftrag selbst zurückgestellt.
        case suspended(resumable: Bool)
    }

    /// `highWaterBytes` ist der größte `totalBytesWritten`-Stand, den der Adapter für diesen
    /// Versuch je gesehen hat — ein Höchststand, weil der Stand eines gekappten Auftrags am Ende
    /// nicht mehr gelesen werden kann.
    public static func verdict(highWaterBytes: Int64, observation: Observation) -> Verdict {
        switch observation {
        case let .cancelled(byUs, hasResumeData):
            // Unabhängig von den Bytes: Die Vormerkung ist der Beleg, und ohne ein Urteil bliebe
            // die Zeile in `preempting` stehen — niemand sonst meldet das Ende dieses Abbruchs.
            return byUs ? .suspended(resumable: hasResumeData) : .notContended
        case let .connectionLost(hasResumeData):
            return highWaterBytes > 0 ? .contended(resumable: hasResumeData) : .notContended
        case let .responseRejected(reason):
            guard highWaterBytes > 0 else { return .notContended }
            switch reason {
            case .transferFailed, .notMedia:
                // Nicht-2xx oder eine Antwort ohne Medium — die ~162-Byte-Absage.
                return .contended(resumable: false)
            case .networkUnavailable, .timedOut, .storageUnavailable, .transferInterrupted,
                 .unsupportedFormat, .sourceUnavailable, .fileMissing:
                return .notContended
            }
        case .otherError:
            return .notContended
        }
    }
}
