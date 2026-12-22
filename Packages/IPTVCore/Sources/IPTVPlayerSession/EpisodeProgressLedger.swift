import Foundation
import SwiftData
import IPTVModels
import IPTVPlayback
import IPTVSync

/// Fortschrittsbuch einer Serienfolge für **einen** Versuch (B-907 PR 3, Plan „Schreibordnung ‚gesehen‘“).
///
/// Alle Fortschrittsschreiber einer gebundenen Folge laufen über dieses Buch. Es stellt zwei Dinge sicher:
/// 1. **Reihenfolge:** Jede Operation wartet auf die vorige (Kette der Sitzung), auch wenn die Aufrufer nicht warten.
/// 2. **Siegel:** Nach `finish()` verwirft `record(_:)` jeden späteren Stand — ein später Fortschrittswert kann
///    das „gesehen“ so nicht zurücknehmen. `reactivate()` (Replay) löst das Siegel wieder.
///
/// Siegel und Einreihen geschehen **synchron** auf dem Hauptakteur; erst die eigentliche Schreibarbeit läuft
/// asynchron in der Kette. Das Repository bleibt unverändert.
///
/// **Eine Kette je Sitzung:** Die Reihenfolge liefert `EpisodeProgressChain`, die alle Bücher
/// einer Sitzung teilen. Ein Neustart derselben Folge schreibt so erst, wenn alles Ausstehende des alten Versuchs
/// (etwa sein „gesehen“) geschrieben ist — ohne dass die Sitzung darauf wartet.
@MainActor
final class EpisodeProgressLedger {
    let item: PlayableItem
    let sourceID: UUID?
    private let container: ModelContainer
    /// `true` ab `finish()` bis `reactivate()`: Stände werden verworfen.
    private(set) var isSealed = false
    private let chain: EpisodeProgressChain

    init(item: PlayableItem, sourceID: UUID?, container: ModelContainer, chain: EpisodeProgressChain) {
        self.item = item
        self.sourceID = sourceID
        self.container = container
        self.chain = chain
    }

    /// Nimmt einen Fortschrittsstand ins Buch. Verworfen wird er nach dem Siegel, ohne Zeit (kein
    /// Fortschrittsbeleg, siehe `WatchProgressWriter.write`) und ohne Quelle.
    func record(_ time: PlaybackTime?) {
        guard !isSealed, let time, let sourceID else { return }
        let item = item
        let container = container
        let decision = ResumeDecision(
            positionSeconds: time.position, durationSeconds: time.duration ?? 0, finished: false
        )
        chain.enqueueWrite(for: EpisodeKey(item), leaving: decision) {
            await WatchProgressWriter.write(time: time, container: container, item: item, sourceID: sourceID)
        }
    }

    /// Schließt die Folge ab („gesehen“). Idempotent: Das Siegel wird synchron gesetzt, ein zweiter Aufruf
    /// reiht nichts ein.
    func finish() {
        guard !isSealed else { return }
        isSealed = true
        guard let sourceID else { return }
        let item = item
        let container = container
        // „Gesehen“ heißt ausdrücklich von vorn — auch solange das Schreiben noch aussteht.
        chain.enqueueWrite(for: EpisodeKey(item), leaving: .noResume) {
            await Self.markFinished(item, sourceID: sourceID, container: container)
        }
    }

    /// Replay nach dem Ende: löst das Siegel synchron und hebt den Abschluss-Marker auf.
    func reactivate() {
        isSealed = false
        guard let sourceID else { return }
        let streamID = item.streamID
        let container = container
        chain.enqueue {
            let repository = WatchProgressRepository.make(modelContainer: container)
            try? await repository.reactivate(streamID: streamID, sourceID: sourceID, kind: .series)
        }
    }

    /// Nur für Tests: wartet, bis alles bisher Eingereihte der Kette geschrieben ist.
    func flush() async {
        await chain.flush()
    }

    /// Der Abschluss-Schreiber („gesehen“) — einzige Stelle für diese Felder; `finish()` ruft ihn auf.
    static func markFinished(_ item: PlayableItem, sourceID: UUID, container: ModelContainer) async {
        await WatchProgressWriter.markFinished(item: item, sourceID: sourceID, container: container)
    }
}
