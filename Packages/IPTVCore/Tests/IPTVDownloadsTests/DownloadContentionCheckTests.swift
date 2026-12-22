import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// `DownloadContentionCheck` (B-859): das Alphabet ist geschlossen, jede Zeile der Tabelle am
/// Kopf der Datei hat hier ihren Fall.
///
/// **Namensliste dieser Datei** (Zusage, gegen die die Testanzahl gehalten wird):
/// 1. `connectionLostAfterBytesIsContendedAndResumableOnlyWithABlock`
/// 2. `connectionLostWithoutBytesFollowsTheOldPaths`
/// 3. `aRefusalAfterBytesIsContendedAndNeverResumable`
/// 4. `aRefusalWithoutBytesStaysTheFirstAnswerOfTheProvider`
/// 5. `onlyTheRefusalReasonsOfTheProviderCountAsContention`
/// 6. `ourOwnCancellationIsASuspensionRegardlessOfBytes`
/// 7. `aForeignCancellationIsNeverContention`
/// 8. `anyOtherErrorIsNeverContention`
/// 9. `theStallTimeoutsDependOnTheNetworkClass`
/// 10. `theDiagnosticLabelsAreDistinctAndCarryNoFreeText`
@Suite struct DownloadContentionCheckTests {

    @Test func connectionLostAfterBytesIsContendedAndResumableOnlyWithABlock() {
        #expect(
            DownloadContentionCheck.verdict(
                highWaterBytes: 1, observation: .connectionLost(hasResumeData: true)
            ) == .contended(resumable: true)
        )
        #expect(
            DownloadContentionCheck.verdict(
                highWaterBytes: 5_000_000, observation: .connectionLost(hasResumeData: false)
            ) == .contended(resumable: false)
        )
    }

    @Test func connectionLostWithoutBytesFollowsTheOldPaths() {
        #expect(
            DownloadContentionCheck.verdict(
                highWaterBytes: 0, observation: .connectionLost(hasResumeData: true)
            ) == .notContended
        )
    }

    @Test func aRefusalAfterBytesIsContendedAndNeverResumable() {
        for reason in [DownloadFailureReason.transferFailed, .notMedia] {
            #expect(
                DownloadContentionCheck.verdict(
                    highWaterBytes: 42, observation: .responseRejected(reason)
                ) == .contended(resumable: false)
            )
        }
    }

    @Test func aRefusalWithoutBytesStaysTheFirstAnswerOfTheProvider() {
        // Nutzerentscheid 2026-11-02: Eine Absage auf die erste Anfrage bleibt „keine Mediendatei".
        for reason in DownloadFailureReason.allCases {
            #expect(
                DownloadContentionCheck.verdict(
                    highWaterBytes: 0, observation: .responseRejected(reason)
                ) == .notContended
            )
        }
    }

    @Test func onlyTheRefusalReasonsOfTheProviderCountAsContention() {
        let contended = DownloadFailureReason.allCases.filter {
            DownloadContentionCheck.verdict(
                highWaterBytes: 1, observation: .responseRejected($0)
            ) != .notContended
        }
        #expect(Set(contended) == [.transferFailed, .notMedia])
    }

    @Test func ourOwnCancellationIsASuspensionRegardlessOfBytes() {
        // Ohne Urteil bliebe die Zeile in `preempting` stehen: Niemand sonst meldet das Ende.
        for bytes in [Int64(0), 9_000] {
            #expect(
                DownloadContentionCheck.verdict(
                    highWaterBytes: bytes, observation: .cancelled(byUs: true, hasResumeData: true)
                ) == .suspended(resumable: true)
            )
            #expect(
                DownloadContentionCheck.verdict(
                    highWaterBytes: bytes, observation: .cancelled(byUs: true, hasResumeData: false)
                ) == .suspended(resumable: false)
            )
        }
    }

    @Test func aForeignCancellationIsNeverContention() {
        #expect(
            DownloadContentionCheck.verdict(
                highWaterBytes: 9_000, observation: .cancelled(byUs: false, hasResumeData: true)
            ) == .notContended
        )
    }

    @Test func anyOtherErrorIsNeverContention() {
        for bytes in [Int64(0), 9_000] {
            #expect(
                DownloadContentionCheck.verdict(highWaterBytes: bytes, observation: .otherError)
                    == .notContended
            )
        }
    }

    @Test func theStallTimeoutsDependOnTheNetworkClass() {
        // Abwägung, keine Messung (Nutzerentscheid 2026-11-02).
        #expect(DownloadPolicy.contentionStallTimeout(on: .unrestricted) == 20)
        #expect(DownloadPolicy.contentionStallTimeout(on: .expensive) == 60)
        #expect(DownloadPolicy.contentionStallTimeout(on: .offline) == nil)
    }

    /// B-920: Die Zeilen `dl-contention-end` werden nach diesen Kennzeichen gefiltert. Jeder Fall
    /// muss sich unterscheiden lassen, und keiner darf mehr als Aufzählungswerte tragen.
    @Test func theDiagnosticLabelsAreDistinctAndCarryNoFreeText() {
        var observations: [DownloadContentionCheck.Observation] = [.otherError]
        for flag in [false, true] {
            observations.append(.connectionLost(hasResumeData: flag))
            for byUs in [false, true] {
                observations.append(.cancelled(byUs: byUs, hasResumeData: flag))
            }
        }
        observations += DownloadFailureReason.allCases.map { .responseRejected($0) }
        let labels = observations.map(\.diagnosticLabel)
        #expect(Set(labels).count == labels.count)
        #expect(labels.contains("connectionLost:resume=false"))
        let verdicts: [DownloadContentionCheck.Verdict] = [
            .notContended, .contended(resumable: false), .contended(resumable: true),
            .suspended(resumable: false), .suspended(resumable: true)
        ]
        let verdictLabels = verdicts.map(\.diagnosticLabel)
        #expect(Set(verdictLabels).count == verdicts.count)
        #expect(verdictLabels.contains("contended:resume=false"))
    }
}
