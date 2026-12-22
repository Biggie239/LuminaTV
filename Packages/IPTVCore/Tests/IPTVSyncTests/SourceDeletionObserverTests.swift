import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-907 PR 5b: Der lokale Löschweg meldet `willDelete` **vor** dem ersten Löschschritt und
/// `didEnd` mit dem Ausgang — die Grundlage dafür, dass eine abhängige Stelle (der Abschnitts-Dienst) die Quelle
/// vor dem Lösch-Commit schließt.
@Suite struct SourceDeletionObserverTests {
    /// Zeichnet die Ereignisse in ihrer Reihenfolge auf und liest bei `willDelete` den Bestand aus eigenem Kontext.
    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [SourceDeletionObserver.Event] = []
        private(set) var sourceStillPresentAtWillDelete: Bool?
        private(set) var childrenStillPresentAtWillDelete: Int?
        let container: ModelContainer

        init(container: ModelContainer) { self.container = container }

        var events: [SourceDeletionObserver.Event] { lock.withLock { stored } }

        var observer: SourceDeletionObserver {
            SourceDeletionObserver { [self] event in
                if case .willDelete(let id) = event {
                    let context = ModelContext(container)
                    let sourceCount = (try? context.fetchCount(FetchDescriptor<Source>(predicate: #Predicate { $0.id == id }))) ?? -1
                    let childCount = (try? context.fetchCount(
                        FetchDescriptor<HiddenGroup>(predicate: #Predicate { $0.sourceID == id })
                    )) ?? -1
                    lock.withLock {
                        sourceStillPresentAtWillDelete = sourceCount > 0
                        childrenStillPresentAtWillDelete = childCount
                    }
                }
                lock.withLock { stored.append(event) }
            }
        }
    }

    private struct Seeded {
        let container: ModelContainer
        let repo: SourceRepository
        let id: UUID
    }

    private func seeded() async throws -> Seeded {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let repo = SourceRepository(modelContainer: container)
        let id = try await repo.add(kind: .xtream, displayName: "Weg", credentialRef: UUID())
        let context = ModelContext(container)
        for index in 0..<3 { context.insert(HiddenGroup(sourceID: id, kind: .live, groupTitle: "G\(index)")) }
        try context.save()
        return Seeded(container: container, repo: repo, id: id)
    }

    @Test func aSuccessfulDeletionReportsWillDeleteBeforeTheFirstStepAndThenSuccess() async throws {
        let seed = try await seeded()
        let (container, repo, id) = (seed.container, seed.repo, seed.id)
        let recorder = Recorder(container: container)

        let result = try await repo.delete(id: id, observer: recorder.observer)

        guard case .removed = result else {
            Issue.record("erwartet: removed, war \(result)")
            return
        }
        #expect(recorder.events == [.willDelete(id), .didEnd(id, succeeded: true)])
        #expect(recorder.sourceStillPresentAtWillDelete == true, "die Meldung kommt vor dem Löschen der Quelle")
        #expect(recorder.childrenStillPresentAtWillDelete == 3, "und vor dem ersten Löschschritt der Kindzeilen")
        #expect(try await repo.count() == 0)
    }

    @Test func aFailedDeletionReportsTheFailureAndKeepsTheSource() async throws {
        let seed = try await seeded()
        let (container, repo, id) = (seed.container, seed.repo, seed.id)
        let recorder = Recorder(container: container)
        // Ein laufender Reset weist das Speichern ab: Das Löschen wirft.
        let quiesce = ActivityQuiesce()
        let thrown = await ActivityQuiesce.$current.withValue(quiesce) { () async -> Bool in
            quiesce.engage()
            defer { quiesce.release() }
            do {
                _ = try await repo.delete(id: id, observer: recorder.observer)
                return false
            } catch {
                return true
            }
        }
        #expect(thrown)
        #expect(recorder.events == [.willDelete(id), .didEnd(id, succeeded: false)])
        #expect(try await repo.count() == 1, "die Quelle besteht")
    }

    @Test func aMissingSourceReportsNothing() async throws {
        let seed = try await seeded()
        let (container, repo) = (seed.container, seed.repo)
        let recorder = Recorder(container: container)
        let result = try await repo.delete(id: UUID(), observer: recorder.observer)
        #expect(result == .alreadyMissing)
        #expect(recorder.events.isEmpty)
    }

    @Test func aRefusedDeletionReportsNothing() async throws {
        let seed = try await seeded()
        let (container, repo, id) = (seed.container, seed.repo, seed.id)
        let recorder = Recorder(container: container)
        let result = try await repo.delete(id: id, proceed: { false }, observer: recorder.observer)
        #expect(result == .refused(rowPresent: true))
        #expect(recorder.events.isEmpty, "ohne Freigabe wird nichts geschlossen")
        #expect(try await repo.count() == 1)
    }
}
