import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 6a, Plan §24.4 (U-10, U-11, U-12): die feste Rangfolge des Zeilenstatus, die Ansage nur bei Beginn und Ende
/// und die Hinweise der Anbieter-Zeile als Funktion der Tabelle.
@Suite struct EPGSourceRowStatusTests {
    private let stamp = epgT0.addingTimeInterval(500)

    private func row(
        _ kind: EPGSourceRow.Kind = .own, isOn: Bool = true, isEffective: Bool = true,
        address: EPGSourceAddressState = .local, refreshed: Bool = true, failure: EPGProgrammeFailureWord? = nil,
        target: EPGRefreshTarget? = nil
    ) -> EPGSourceRow {
        let id = UUID()
        let resolvedTarget: EPGRefreshTarget? = switch kind {
        case .own: target ?? (isEffective ? .external(entryID: id) : nil)
        case .provider, .legacy: target ?? .provider(playlist: id)
        }
        return EPGSourceRow(
            id: id, kind: kind, playlistID: kind == .own ? nil : id, name: "Zeile", position: 1, isOn: isOn,
            isEffective: isEffective, address: address, note: nil, target: resolvedTarget,
            lastRefreshAt: refreshed ? epgT0.addingTimeInterval(500) : nil, storedFailure: failure
        )
    }

    private func run(_ row: EPGSourceRow, _ phase: EPGRunPhase) -> EPGRunStatus {
        EPGRunStatus(runID: UUID(), target: row.target ?? .external(entryID: UUID()), phase: phase)
    }

    // MARK: - U-11 Rangfolge

    @Test func rowStatusFollowsTheFixedPrecedence() {
        // Rang 1 schlägt alles darunter: Adresse fehlt, unwirksam, Fehlerwort, gekürzt.
        let busy = row(isEffective: false, address: .missing, failure: .blocked, target: .external(entryID: UUID()))
        #expect(EPGSourceRowStatus.resolve(row: busy, run: run(busy, .waiting))?.phase == .waiting)
        #expect(EPGSourceRowStatus.resolve(row: busy, run: run(busy, .running(count: 12)))?.phase == .running(count: 12))
        #expect(EPGSourceRowStatus.resolve(row: busy, run: run(busy, .running(count: 12)))?.age == nil)
        // Rang 2 vor 3, 4, 5.
        let missing = row(isEffective: false, address: .missing, failure: .blocked)
        #expect(EPGSourceRowStatus.resolve(row: missing, run: nil) == .init(phase: .addressMissing, age: epgT0.addingTimeInterval(500)))
        // Rang 3 vor 4 und 5.
        let unused = row(isEffective: false, failure: .blocked)
        #expect(EPGSourceRowStatus.resolve(row: unused, run: nil)?.phase == .notUsed)
        // Rang 4 vor 5.
        let failed = row(failure: .tooLarge)
        #expect(EPGSourceRowStatus.resolve(row: failed, run: nil)?.phase == .failed(.tooLarge))
        #expect(EPGSourceRowStatus.resolve(row: failed, run: nil)?.age == epgT0.addingTimeInterval(500))
        // Rang 5 vor 6.
        let truncated = row(failure: .truncated)
        #expect(EPGSourceRowStatus.resolve(row: truncated, run: nil)?.phase == .truncated(count: 300_000))
        #expect(EPGSourceRowStatus.resolve(row: truncated, run: nil)?.age == epgT0.addingTimeInterval(500))
        // Rang 6: das Alter steht allein, nie doppelt.
        let updated = EPGSourceRowStatus.resolve(row: row(), run: nil)
        #expect(updated == .init(phase: .updated(epgT0.addingTimeInterval(500)), age: nil))
        #expect(EPGSourceRowStatus.resolve(row: row(refreshed: false), run: nil) == .init(phase: .notLoaded, age: nil))
    }

    @Test func everyStoredWordMapsToOneRankOrNone() {
        for word in EPGProgrammeFailureWord.allCases {
            let phase = EPGSourceRowStatus.resolve(row: row(failure: word), run: nil)?.phase
            switch word {
            case .truncated: #expect(phase == .truncated(count: 300_000))
            case .addressMissing:
                // Das Wort allein sagt nichts: Liegt die Adresse inzwischen da, gilt der Stand (Rang 6).
                #expect(phase == .updated(epgT0.addingTimeInterval(500)))
            default:
                #expect(Self.isFailed(phase), "\(word)")
            }
        }
    }

    private static func isFailed(_ phase: EPGSourceRowStatus.Phase?) -> Bool {
        if case .failed? = phase { return true }
        return false
    }

    @Test func anUnknownAddressNeverClaimsAMissingOne() {
        #expect(EPGSourceRowStatus.resolve(row: row(address: .unknown), run: nil)?.phase
            == .updated(epgT0.addingTimeInterval(500)))
        #expect(EPGSourceRowStatus.resolve(row: row(address: .unknown, refreshed: false), run: nil)?.phase == .notLoaded)
    }

    @Test func providerAndLegacyFailuresComeOnlyFromTheSessionBoard() {
        for kind in [EPGSourceRow.Kind.provider, .legacy] {
            let subject = row(kind, failure: .blocked)
            #expect(EPGSourceRowStatus.resolve(row: subject, run: nil)?.phase == .updated(epgT0.addingTimeInterval(500)),
                    "Ein gespeichertes Wort zählt hier nie (N-3)")
            #expect(EPGSourceRowStatus.resolve(row: subject, run: run(subject, .finished(.failed(.download))))?.phase
                == .failed(.providerFailed))
            #expect(EPGSourceRowStatus.resolve(row: subject, run: run(subject, .finished(.unavailable)))?.phase
                == .failed(.providerUnavailable))
            for quiet in [EPGRunResult.nothingToWrite, .superseded, .updated(count: 3, truncated: false)] {
                #expect(EPGSourceRowStatus.resolve(row: subject, run: run(subject, .finished(quiet)))?.phase
                    == .updated(epgT0.addingTimeInterval(500)), "\(quiet)")
            }
        }
        // Eine eigene Quelle liest ihr Wort aus dem Speicher; ein Fehler dieser Sitzung im Brett ändert nichts.
        let own = row(.own)
        #expect(EPGSourceRowStatus.resolve(row: own, run: run(own, .finished(.failed(.download))))?.phase
            == .updated(epgT0.addingTimeInterval(500)))
    }

    @Test func aRunOfAnotherTargetIsIgnored() {
        let subject = row()
        let foreign = EPGRunStatus(runID: UUID(), target: .external(entryID: UUID()), phase: .running(count: 4))
        #expect(EPGSourceRowStatus.resolve(row: subject, run: foreign)?.phase == .updated(epgT0.addingTimeInterval(500)))
    }

    /// Nutzerentscheid 2026-12-06: Eine ausgeschaltete Zeile zeigt keinen Ladestand — Anbieter, eigene Quelle und
    /// Altfeld gleich. Ausnahmen: ein laufender Abruf und eine bestätigt fehlende Adresse.
    @Test func anOffRowCarriesNoStatusUnlessARunIsInProgressOrTheAddressIsMissing() {
        for kind in [EPGSourceRow.Kind.provider, .own, .legacy] {
            let off = row(kind, isOn: false)
            #expect(EPGSourceRowStatus.resolve(row: off, run: nil) == nil, "\(kind)")
            #expect(EPGSourceRowStatus.resolve(row: off, run: run(off, .finished(.unavailable))) == nil, "\(kind)")
            #expect(EPGSourceRowStatus.resolve(row: off, run: run(off, .running(count: 0)))?.phase == .running(count: 0))
        }
        let missing = row(.own, isOn: false, address: .missing)
        #expect(EPGSourceRowStatus.resolve(row: missing, run: nil)?.phase == .addressMissing)
    }

    @Test func aLegacyRowNeverShowsNotUsed() {
        // G-2: Altfeld-Zeilen zählen nicht gegen die Grenze von fünf.
        let legacy = row(.legacy, isEffective: false)
        #expect(EPGSourceRowStatus.resolve(row: legacy, run: nil)?.phase == .updated(epgT0.addingTimeInterval(500)))
    }

    // MARK: - U-10 Ansage nur bei Beginn und Ende

    @Test func progressStepsAnnounceNothing() {
        func status(_ phase: EPGSourceRowStatus.Phase) -> EPGSourceRowStatus { .init(phase: phase, age: nil) }
        let steps = [0, 1_000, 5_000, 9_000].map { status(.running(count: $0)) }
        for (previous, next) in zip(steps, steps.dropFirst()) {
            #expect(EPGSourceRowStatus.announcement(from: previous, to: next) == nil)
        }
        #expect(EPGSourceRowStatus.announcement(from: status(.waiting), to: status(.waiting)) == nil)
        #expect(EPGSourceRowStatus.announcement(from: status(.updated(epgT0)), to: status(.updated(epgT0))) == nil)
        #expect(EPGSourceRowStatus.announcement(from: nil, to: nil) == nil)
        #expect(EPGSourceRowStatus.announcement(from: status(.waiting), to: steps[0]) == .started)
        #expect(EPGSourceRowStatus.announcement(from: nil, to: steps[0]) == .started)
        #expect(EPGSourceRowStatus.announcement(from: steps[3], to: status(.updated(epgT0))) == .ended)
        #expect(EPGSourceRowStatus.announcement(from: steps[3], to: status(.failed(.download))) == .ended)
        #expect(EPGSourceRowStatus.announcement(from: steps[3], to: nil) == .ended)
        // Warten allein (noch nicht gestartet) wird nicht angesagt.
        #expect(EPGSourceRowStatus.announcement(from: status(.notLoaded), to: status(.waiting)) == nil)
    }

    // MARK: - U-12 Hinweise folgen der Tabelle

    @Test func providerNotesFollowTheStoreTable() {
        typealias Policy = EPGStorePolicy
        let adoptions: [Policy.Adoption] = [
            .notAdopted, .deleted, .disabled, .enabled(effective: false, hasOwnMarker: false),
            .enabled(effective: true, hasOwnMarker: false), .enabled(effective: false, hasOwnMarker: true),
            .enabled(effective: true, hasOwnMarker: true)
        ]
        var seen = Set<String>()
        for provider in Policy.ProviderSwitch.allCases {
            for adoption in adoptions {
                for (marker, custom, local) in [(false, false, false), (true, true, false), (true, true, true), (true, false, true)] {
                    var facts = Policy.Facts(provider: provider, adoption: adoption, ownStoreHasMarker: marker, ownDataIsCustom: custom)
                    facts.replacementAddressIsLocal = local
                    let note = EPGSourceRowNote.derive(facts: facts, replacement: "E")
                    let isProxy = adoption == .enabled(effective: true, hasOwnMarker: false) && marker && custom
                    var expected: EPGSourceRowNote?
                    if isProxy && local {
                        expected = .waitsForReplacement(replacement: "E")
                    } else if provider == .unset && adoption == .enabled(effective: true, hasOwnMarker: false) {
                        expected = .keepsPreviousState(replacement: "E")
                    }
                    #expect(note == expected, "\(provider) \(adoption) marker=\(marker) custom=\(custom) local=\(local)")
                    if let note { seen.insert("\(note)") }
                }
            }
        }
        #expect(seen.count == 2, "Beide Hinweise kommen in der Tabelle vor")
    }
}
