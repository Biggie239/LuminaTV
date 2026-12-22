import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// B-679: Die Protokollspur des Download-Wegs. Die Emission selbst ist nicht assertierbar — `os_log`
/// schreibt in den Systemspeicher, nicht in eine prüfbare Senke. **Prüfbar ist die eine Stelle, an
/// der ein Wert in die Zeile gelangt:** `DownloadStartAbort.token`. Genau dort könnte ein späterer
/// Umbau einen rohen Transportfehler durchreichen und damit ADR 0002 brechen.
@Suite struct DownloadDiagnosticsTests {

    /// Jeder Grund trägt eine feste, wiedererkennbare Kennung. Ohne diese Zusage wäre die Spur am
    /// Gerät nicht filterbar — und ein umbenannter Fall fiele niemandem auf.
    @Test func everyAbortHasItsOwnStableToken() {
        let aborts: [DownloadStartAbort] = [
            .sourceMissing, .sourceUnreadable, .networkChanged, .beginRefused
        ]
        #expect(aborts.map(\.token) == [
            "sourceMissing", "sourceUnreadable", "networkChanged", "beginRefused"
        ])
        #expect(Set(aborts.map(\.token)).count == aborts.count)
    }

    /// Der abgewiesene Startvermerk trägt **nur Beobachtetes**: Abweisungsart und den Zustand, den
    /// dieselbe Transaktion vorgefunden hat.
    ///
    /// Die Lehre aus einer früheren Fassung: Zuvor stand hier `cancelledDuringStart` — eine geratene
    /// Ursache. Der Fall `from=finishing` beweist, warum das falsch war: Dort lief der Transfer und
    /// wurde sogar fertig, während der Vermerk unterwegs war. Als Nutzerabbruch protokolliert,
    /// hätte er jede Ursachensuche in die Irre geführt.
    @Test func recordRejectionCarriesOnlyWhatTheTransactionSaw() {
        #expect(
            DownloadStartAbort.recordRejected(rejection: .notApplicable, from: .finishing).token
                == "recordRejected:notApplicable:finishing"
        )
        #expect(
            DownloadStartAbort.recordRejected(rejection: .staleAttempt, from: .preparing).token
                == "recordRejected:staleAttempt:preparing"
        )
    }

    /// Eine verschwundene Zeile hat keinen Vorzustand — und die Kennung erfindet auch keinen.
    @Test func aVanishedRowIsNamedGoneInsteadOfGuessed() {
        #expect(
            DownloadStartAbort.recordRejected(rejection: nil, from: nil).token
                == "recordRejected:none:gone"
        )
    }

    /// Der Auflösungsfehler geht **ausschließlich** als `rawValue` seines typisierten Grundes in die
    /// Zeile. Das ist die ADR-0002-kritische Zeile dieser Datei: `URLError` trägt die gescheiterte
    /// Adresse samt Zugangsdaten in `userInfo`, und eine Interpolation des rohen Fehlers wäre von
    /// außen nicht als Verstoß zu erkennen.
    @Test func resolveFailureCarriesOnlyTheTypedReason() {
        for reason in DownloadFailureReason.allCases {
            #expect(DownloadStartAbort.failed(reason).token == "failed:" + reason.rawValue)
        }
    }

    /// Die Kennungen bleiben im ASCII-Wortschatz ohne Trennzeichen der Zeile selbst. Ein Token mit
    /// Leerzeichen oder Gleichheitszeichen würde die Feldstruktur zerreißen und die Spur am Gerät
    /// unlesbar machen.
    @Test func tokensNeverBreakTheFieldStructure() {
        let rejected: [DownloadStartAbort] = DownloadStatus.allCases.flatMap { status in
            [DownloadStartAbort.recordRejected(rejection: .staleAttempt, from: status),
             DownloadStartAbort.recordRejected(rejection: .notApplicable, from: status)]
        } + [.recordRejected(rejection: nil, from: nil)]
        let all: [DownloadStartAbort] = [
            .sourceMissing, .sourceUnreadable, .networkChanged, .beginRefused
        ] + DownloadFailureReason.allCases.map { .failed($0) } + rejected
        for abort in all {
            let token = abort.token
            let isPlainASCII = token.allSatisfy(\.isASCII)
            #expect(!token.isEmpty)
            #expect(!token.contains(" "))
            #expect(!token.contains("="))
            #expect(isPlainASCII)
        }
    }
}
