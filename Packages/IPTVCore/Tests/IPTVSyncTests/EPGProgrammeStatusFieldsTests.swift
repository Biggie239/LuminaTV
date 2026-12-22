import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 2, Plan §3.4: die Statusfelder an `CachedSourceMeta` — Feld-Roundtrip, feste Wortliste,
/// unbekannter Rohwert ergibt `nil`, Anmelden und Fehlerwort unter dem Tor.
@Suite struct EPGProgrammeStatusFieldsTests {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func theWordListIsExactlyThePlanned() {
        #expect(Set(EPGProgrammeFailureWord.allCases.map(\.rawValue)) == [
            "download", "blocked", "tooLarge", "unpack", "notXMLTV", "insecureRedirect", "write",
            "addressMissing", "truncated"
        ])
    }

    @Test func anUnknownRawValueReadsAsNilAndNeverCrashes() {
        #expect(EPGProgrammeFailureWord(storedRaw: "gibtEsNicht") == nil)
        #expect(EPGProgrammeFailureWord(storedRaw: "") == nil)
        #expect(EPGProgrammeFailureWord(storedRaw: nil) == nil)
        let meta = CachedSourceMeta(sourceID: UUID(), lastRefreshedAt: t0)
        meta.lastProgrammeFailureRaw = "wortAusEinerSpaeterenFassung"
        #expect(meta.programmeFailureWord == nil)
    }

    @Test func everyWordSurvivesAStoreRoundtrip() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        for word in EPGProgrammeFailureWord.allCases {
            let id = UUID()
            let attempt = UUID()
            let context = ModelContext(container)
            let meta = CachedSourceMeta(sourceID: id, lastRefreshedAt: t0)
            meta.lastProgrammeAttemptAt = t0
            meta.lastProgrammeAttemptID = attempt
            meta.programmeFailureWord = word
            context.insert(meta)
            try context.save()

            let read = try #require(ModelContext(container).fetch(
                FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == id })
            ).first)
            #expect(read.lastProgrammeAttemptAt == t0)
            #expect(read.lastProgrammeAttemptID == attempt)
            #expect(read.programmeFailureWord == word)
            #expect(read.lastProgrammeFailureRaw == word.rawValue)
        }
    }

    @Test func existingMetaRowsStartWithoutAStatus() {
        let meta = CachedSourceMeta(sourceID: UUID(), lastRefreshedAt: t0)
        #expect(meta.lastProgrammeAttemptAt == nil)
        #expect(meta.lastProgrammeAttemptID == nil)
        #expect(meta.lastProgrammeFailureRaw == nil)
    }

    @Test func registeringAnAttemptWritesTimeAndAFreshID() async throws {
        let fx = try await ExternalEPGFixture()
        let first = try #require(try await fx.cache.beginProgrammeAttempt(sourceID: fx.entryID, at: t0, admit: { true }))
        let second = try #require(try await fx.cache.beginProgrammeAttempt(sourceID: fx.entryID, at: t0.addingTimeInterval(60), admit: { true }))
        #expect(first != second)
        let status = try await fx.status(sourceID: fx.entryID)
        #expect(status.attemptID == second)
        #expect(status.attemptAt == t0.addingTimeInterval(60))
    }

    @Test func aDeniedAttemptWritesNothing() async throws {
        let fx = try await ExternalEPGFixture()
        let attempt = try await fx.cache.beginProgrammeAttempt(sourceID: fx.entryID, at: t0, admit: { false })
        #expect(attempt == nil)
        #expect(try await fx.status(sourceID: fx.entryID) == EPGProgrammeAttemptStatus())
        #expect(try fx.meta(sourceID: fx.entryID) == nil)
    }

    @Test func aFailureWordIsOnlyWrittenAfterTheCheckPasses() async throws {
        let fx = try await ExternalEPGFixture()
        #expect(try await fx.cache.recordProgrammeFailure(sourceID: fx.entryID, word: .download, admit: { false }) == false)
        #expect(try await fx.status(sourceID: fx.entryID).failureWord == nil)
        #expect(try await fx.cache.recordProgrammeFailure(sourceID: fx.entryID, word: .blocked, admit: { true }))
        #expect(try await fx.status(sourceID: fx.entryID).failureWord == .blocked)
    }

    @Test func statusWritesForADeletedSourceThrowAndWriteNothing() async throws {
        let fx = try await ExternalEPGFixture()
        try await fx.device.repository.delete(entryID: fx.entryID)
        await #expect {
            _ = try await fx.cache.beginProgrammeAttempt(sourceID: fx.entryID, at: t0, admit: { true })
        } throws: { isSourceRemoved($0) }
        await #expect {
            _ = try await fx.cache.recordProgrammeFailure(sourceID: fx.entryID, word: .write, admit: { true })
        } throws: { isSourceRemoved($0) }
        #expect(try fx.meta(sourceID: fx.entryID) == nil)
    }

    @Test func aDuplicateMetaRowKeepsTheStatusOfTheRowThatCarriesIt() async throws {
        let fx = try await ExternalEPGFixture()
        let id = fx.entryID
        let context = ModelContext(fx.container)
        let newer = CachedSourceMeta(sourceID: id, lastRefreshedAt: t0.addingTimeInterval(100))
        let older = CachedSourceMeta(sourceID: id, lastRefreshedAt: t0)
        older.lastProgrammeFailureRaw = "unpack"
        older.lastProgrammeAttemptID = UUID()
        context.insert(newer)
        context.insert(older)
        try context.save()

        // Ein konsolidierender Schreiber (Herkunft). Das Anmelden konsolidiert bewusst
        // nicht mehr (Statusschreiber ändern die Markerauswahl nicht).
        try await fx.cache.setEPGOrigin(nil, sourceID: id)

        let rows = try ModelContext(fx.container).fetch(
            FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == id })
        )
        #expect(rows.count == 1)
        #expect(rows.first?.programmeFailureWord == .unpack)
    }
}
