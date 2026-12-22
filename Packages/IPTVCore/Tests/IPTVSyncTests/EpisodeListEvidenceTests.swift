import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

/// B-908 P5d-1 (Plan §29.29.4, BL1 bis BL12): die Belegregel der Folgenliste als reine Funktion.
@Suite struct EpisodeListEvidenceTests {
    private typealias Evidence = EpisodeListEvidence

    private func verdict(_ vector: EvidenceVector, now: Date = Date()) -> Evidence.Verdict {
        let rows = vector.stored.map {
            Evidence.Row(fetchedAt: now.addingTimeInterval(-$0.age), payloadVersion: $0.version, payload: Data($0.json.utf8))
        }
        let stored = Evidence.stored(Evidence.newest(rows))
        return Evidence.verdict(stored, episodeStreamID: vector.streamID, episode: EvidenceVector.claimedEpisode)
    }

    private func vector(_ prefix: String) throws -> EvidenceVector {
        try #require(EvidenceVector.all.first { $0.id.hasPrefix(prefix) }, "Vektor \(prefix) fehlt")
    }

    /// Jeder Vektor der Tabelle liefert sein erwartetes Urteil (BL1 bis BL8, BL10 bis BL12 zusammen).
    @Test(arguments: EvidenceVector.all) func jederVektorDerTabelleLiefertSeinUrteil(_ vector: EvidenceVector) {
        #expect(verdict(vector) == vector.expected, "\(vector.id)")
    }

    @Test func bl1KeineListeIstAbwesend() throws {
        #expect(try verdict(vector("BL1 ")) == .absent)
        #expect(Evidence.stored(nil) == .none)
    }

    @Test func bl2UnlesbarOderFalscheVersionWiderspricht() throws {
        #expect(try verdict(vector("BL2a")) == .contradicts)
        #expect(try verdict(vector("BL2b")) == .contradicts)
        #expect(Evidence.stored(Evidence.Row(fetchedAt: Date(), payloadVersion: 1, payload: Data("{kaputt".utf8))) == .unreadable)
    }

    @Test func bl3FolgeFehltWiderspricht() throws {
        for prefix in ["BL3 ", "BL3b", "BL3c"] { #expect(try verdict(vector(prefix)) == .contradicts, "\(prefix)") }
    }

    @Test func bl4AndereNummernWidersprechen() throws {
        for prefix in ["BL4a", "BL4b", "BL4c"] { #expect(try verdict(vector(prefix)) == .contradicts, "\(prefix)") }
    }

    @Test func bl5DoppelteKennungWiderspricht() throws {
        for prefix in ["BL5a", "BL5b"] { #expect(try verdict(vector(prefix)) == .contradicts, "\(prefix)") }
    }

    @Test func bl6GleicheNummernBestaetigen() throws {
        #expect(try verdict(vector("BL6")) == .confirms)
    }

    @Test func bl7NichtNumerischeKennungWiderspricht() throws {
        #expect(try verdict(vector("BL7")) == .contradicts)
    }

    @Test func bl8StaffelAusDemBlockWennDieFolgeKeineTraegt() throws {
        #expect(try verdict(vector("BL8a")) == .confirms)
        #expect(try verdict(vector("BL8b")) == .confirms)
        // Gegenprobe: Der Block trägt nur dann, wenn die Folge keine Staffel hat.
        let other = TitleEpisode(season: 9, number: 3)
        let row = Evidence.Row(
            fetchedAt: Date(), payloadVersion: 1,
            payload: Data(#"{"seasons":[{"number":2,"episodes":[{"id":501,"episodeNum":3,"season":2}]}]}"#.utf8)
        )
        #expect(Evidence.verdict(Evidence.stored(row), episodeStreamID: "501", episode: other) == .contradicts)
    }

    @Test func bl9DiePolitikBestimmtWasZaehlt() {
        #expect(Evidence.allows(.absent, policy: .absentCounts))
        #expect(Evidence.allows(.confirms, policy: .absentCounts))
        #expect(!Evidence.allows(.contradicts, policy: .absentCounts))
        #expect(!Evidence.allows(.absent, policy: .confirmedOnly))
        #expect(Evidence.allows(.confirms, policy: .confirmedOnly))
        #expect(!Evidence.allows(.contradicts, policy: .confirmedOnly))
        #expect(Evidence.readPolicy == .absentCounts, "der Leser folgt der Schreiberpolitik (V2 a)")
    }

    @Test func bl10BeschaedigtesNebenfeldMachtDieNutzlastUnlesbar() throws {
        // Ein schlanker Decoder läse die Kennung und die Nummern und bestätigte; der Schreiber lehnt die Nutzlast als Ganzes ab.
        let damaged = try vector("BL2c")
        #expect(verdict(damaged) == .contradicts)
        let row = Evidence.Row(fetchedAt: Date(), payloadVersion: 1, payload: Data(damaged.stored[0].json.utf8))
        #expect(Evidence.stored(row) == .unreadable)
    }

    @Test func bl11KeineListeUndNichtNumerischeKennungIstAbwesend() throws {
        let vector = try vector("BL11")
        #expect(verdict(vector) == .absent, "die Prüfung der Kennung kommt erst nach der Prüfung auf eine Liste")
        #expect(Evidence.allows(verdict(vector), policy: .absentCounts))
    }

    @Test func bl12DieJuengsteZeileEntscheidet() throws {
        #expect(try verdict(vector("BL12a")) == .contradicts)
        #expect(try verdict(vector("BL12b")) == .confirms)
        #expect(try verdict(vector("BL12c")) == .contradicts)
        #expect(try verdict(vector("BL12d")) == .contradicts, "das Alter spielt keine Rolle")
    }

    @Test func nichtNumerischeKennungMitListeBrauchtKeinenIndexTreffer() {
        let stored = Evidence.stored(Evidence.Row(
            fetchedAt: Date(), payloadVersion: 1,
            payload: Data(#"{"seasons":[{"number":2,"episodes":[{"id":501,"episodeNum":3,"season":2}]}]}"#.utf8)
        ))
        #expect(Evidence.verdict(stored, episodeStreamID: "", episode: EvidenceVector.claimedEpisode) == .contradicts)
        #expect(Evidence.verdict(stored, episodeStreamID: "5 01", episode: EvidenceVector.claimedEpisode) == .contradicts)
    }
}
