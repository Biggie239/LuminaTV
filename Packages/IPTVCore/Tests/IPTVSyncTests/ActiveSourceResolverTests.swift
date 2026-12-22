import Testing
import Foundation
import IPTVModels
@testable import IPTVSync

/// Tests für die reine Aktiv-Quell-Auswahl (B-440). Deckt die drei Fälle aus dem Plan ab:
/// gespeicherte Wahl gültig → bleibt; gespeicherte Wahl gelöscht → älteste Quelle; keine Quellen → nil.
@Suite struct ActiveSourceResolverTests {
    private func makeSource(id: UUID = UUID(), createdAt: Date) -> SourceSnapshot {
        SourceSnapshot(
            id: id, kind: .m3uURL, displayName: "Q", credentialRef: nil, createdAt: createdAt
        )
    }

    @Test func keepsStoredWhenItStillExists() {
        let older = makeSource(createdAt: Date(timeIntervalSince1970: 100))
        let newer = makeSource(createdAt: Date(timeIntervalSince1970: 200))
        #expect(ActiveSourceResolver.resolve(storedID: newer.id, among: [older, newer]) == newer.id)
    }

    @Test func fallsBackToOldestWhenStoredIsGone() {
        let older = makeSource(createdAt: Date(timeIntervalSince1970: 100))
        let newer = makeSource(createdAt: Date(timeIntervalSince1970: 200))
        // gespeicherte Wahl existiert nicht mehr → älteste (kleinstes createdAt) gewinnt.
        #expect(ActiveSourceResolver.resolve(storedID: UUID(), among: [newer, older]) == older.id)
    }

    @Test func picksOldestWhenNoStoredChoice() {
        let older = makeSource(createdAt: Date(timeIntervalSince1970: 100))
        let newer = makeSource(createdAt: Date(timeIntervalSince1970: 200))
        #expect(ActiveSourceResolver.resolve(storedID: nil, among: [newer, older]) == older.id)
    }

    @Test func returnsNilWhenNoSources() {
        #expect(ActiveSourceResolver.resolve(storedID: UUID(), among: []) == nil)
        #expect(ActiveSourceResolver.resolve(storedID: nil, among: []) == nil)
    }

    @Test func breaksCreatedAtTiesDeterministicallyByID() {
        let now = Date(timeIntervalSince1970: 500)
        let lowerID = UUID(uuidString: "00000000-0000-0000-0000-000000000001") ?? UUID()
        let higherID = UUID(uuidString: "00000000-0000-0000-0000-000000000002") ?? UUID()
        let sourceLower = makeSource(id: lowerID, createdAt: now)
        let sourceHigher = makeSource(id: higherID, createdAt: now)
        // Gleiches createdAt → kleinere uuidString gewinnt, unabhängig von der Eingabe-Reihenfolge.
        #expect(ActiveSourceResolver.resolve(storedID: nil, among: [sourceHigher, sourceLower]) == lowerID)
        #expect(ActiveSourceResolver.resolve(storedID: nil, among: [sourceLower, sourceHigher]) == lowerID)
    }
}
