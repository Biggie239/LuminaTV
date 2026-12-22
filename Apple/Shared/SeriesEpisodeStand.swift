import SwiftData
import SwiftUI
import IPTVModels
import IPTVSync

// Die gemeinsamen Seitenteile der Folgenstand-Überlagerung (B-908 P5d-3a, Plan §29.29.2 C): Leser-Naht, Auftrag,
// Identität, Überlagerung, Zustand, Task-Schlüssel und Prüfnaht. **Noch ohne Verbraucher** — die M3U-Seite (P5d-3b)
// und die Xtream-Seite (P5d-4) verdrahten sie. Dieser Teil ändert nichts, was sichtbar oder bedienbar ist.

/// Die Naht des Folgenstand-Lesers einer Serienseite. Im Betrieb liest er auf einem Hintergrund-Kontext, nie auf dem
/// Hauptakteur (Muster `DetailVersionReading`); gehostete Tests tauschen ihn über `EpisodeStandRecorder.reader`.
enum EpisodeStandReaders {
    /// Container, Einstieg, Verzeichnis-Titelschlüssel (nur M3U), die Kennungen der **eigenen** Folgen (für `withheld`),
    /// Sperrstand und Nutzerschalter.
    typealias Read = @Sendable (
        ModelContainer, TitleEntryRef, String?, [String], ContentLockSnapshot, Bool
    ) async throws -> TitleEpisodeStandReading

    static let live: Read = { container, entry, directoryTitleKey, ownEpisodeStreamIDs, locks, enabled in
        let repository = await ChannelCacheRepository.makeBackground(modelContainer: container)
        return try await repository.titleEpisodeStands(
            entry: entry, directoryTitleKey: directoryTitleKey, ownEpisodeStreamIDs: ownEpisodeStreamIDs,
            locks: locks, userEnabled: enabled
        )
    }
}

/// **Der Auftrag einer Standlesung**, beim Auslöser erfasst (F4): Ladelauf der Folgenliste, bei einem Auslöser im
/// Ladelauf die Fortschrittsanforderung, und ob der Auslöser der Task der Seite ist. Ein Auftrag, der nicht mehr gilt,
/// mutiert nichts.
struct EpisodeStandOrder: Equatable, Sendable {
    let loadRun: Int
    let request: Int?
    let fromTask: Bool
}

/// **Die Identität einer Überlagerung**: Stempel, Standlauf des Fachs und Besuch der Hülle. Nur unter gleicher Identität
/// wird die Überlagerung gezeigt oder ein Angebot der Startwahl angenommen.
struct EpisodeStandIdentity: Equatable, Sendable {
    let stamp: TitleEpisodeStamp
    let standRun: Int
    let visit: Int
}

/// **Die Überlagerung**: die abgebildeten Stände samt dem daraus gerechneten Ergebnis, einmal je Schreibstelle gebaut.
struct EpisodeStandOverlay: Equatable {
    let identity: EpisodeStandIdentity
    let snapshots: [String: WatchProgressSnapshot]
    let result: SeriesEpisodeProgressResolver.Result
}

/// **Der Zustand der Seite für den Folgenstand** — eine Zeile im Rumpf der Seite (Typlängen-Grenze): das Fach, die
/// Überlagerung und das festgehaltene Knopfziel (Vorauswahl oder Übernahme).
struct EpisodeStandState {
    var slot = TitleEpisodeSlot()
    var overlay: EpisodeStandOverlay?
    var pin: SeriesEpisodeProgressResolver.Pin?
}

/// **Was den Lese-Task der Seite auslöst**: ein anderer Wert startet einen neuen Lauf. `listReady` trennt den Task vom
/// Ladelauf (der Ladelauf arbeitet vor `listReady`, der Task danach).
struct EpisodeStandTaskKey: Equatable, Sendable {
    let stamp: TitleEpisodeStamp
    let gateOpen: Bool
    let listReady: Bool
}

/// **Die Prüfnaht des Folgenstands einer Serienseite** (nur Tests und der DEBUG-Prüfstand; in der App `nil`): tauscht den
/// Leser, hält den Lauf an drei Stellen an (vor `begin`, nach dem Leser, vor dem zweiten Aufruf), zählt Lesungen,
/// `begin`, `finish` und Überlagerungs-Bauten und hält die gezeigten Werte samt ihren Ansagen als Bilder fest.
///
/// **Ohne Wirkung, wenn keine Seite sie hält:** Kein Produktionscode setzt sie; sie ändert nichts am Ablauf, solange
/// kein Halter gesetzt und kein Leser getauscht ist.
@MainActor
final class EpisodeStandRecorder {
    /// Die Stellen, an denen ein Test den Lauf anhalten kann.
    enum Hold: CaseIterable, Sendable {
        case beforeBegin
        case afterReader
        case beforeRetry
    }

    /// Ein Bild der gezeigten Werte: Stände je Folge, die Ansage jeder Zeile und die des Knopfes samt seinem Ziel.
    struct Shown: Equatable {
        let snapshots: [String: WatchProgressSnapshot]
        let rowAnnouncements: [String: String]
        let buttonTarget: String?
        let buttonAnnouncement: String?
    }

    /// Ersetzt den Leser der Hülle (nur Tests).
    var reader: EpisodeStandReaders.Read?

    private let gates = Dictionary(uniqueKeysWithValues: Hold.allCases.map { ($0, DetailTaskGate()) })

    private(set) var reads = 0
    private(set) var begins = 0
    private(set) var finishes = 0
    /// Ergebnis jedes `finish` in der Reihenfolge der Aufrufe: angenommen oder abgelehnt.
    private(set) var finishOutcomes: [Bool] = []
    private(set) var overlayBuilds = 0
    /// Quittung: Ein Lauf der Standlesung ist zu Ende (auch verworfen oder abgebrochen).
    private(set) var runEnds = 0
    private(set) var images: [Shown] = []

    /// Der Halter einer Stelle. Ein Test setzt `holds`, wartet auf `heldCount` und gibt mit `release()` frei.
    func gate(_ hold: Hold) -> DetailTaskGate { gates[hold] ?? DetailTaskGate() }

    /// Die Seite ruft sie an jeder Stelle; ohne gesetzten Halter kehrt sie sofort zurück.
    func pass(_ hold: Hold) async { await gate(hold).pass() }

    /// Der Leser dieser Prüfnaht, sonst der übergebene.
    func resolve(_ live: @escaping EpisodeStandReaders.Read) -> EpisodeStandReaders.Read { reader ?? live }

    func noteRead() { reads += 1 }
    func noteBegin() { begins += 1 }
    func noteFinish(accepted: Bool) {
        finishes += 1
        finishOutcomes.append(accepted)
    }
    func noteOverlayBuild() { overlayBuilds += 1 }
    func noteRunEnd() { runEnds += 1 }

    /// Hält ein Bild fest, wenn es sich vom letzten unterscheidet.
    func observeShown(_ shown: Shown) {
        if images.last == shown { return }
        images.append(shown)
    }
}
