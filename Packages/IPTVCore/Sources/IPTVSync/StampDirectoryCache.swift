import Foundation
import IPTVModels
import Synchronization

/// **Genau ein gelesenes Serienverzeichnis im Speicher**: Der Abspiel-Stempel einer unbelegten M3U-Folge
/// versucht es bei jedem Fortschrittstakt erneut; ohne Zwischenspeicher läse jeder Takt das ganze Verzeichnis neu. Der Eintrag
/// gehört zur zuletzt genutzten Quelle (höchstens einer, der Speicher wächst nicht), liegt nur im Speicher und trägt Quelle,
/// Reset-Epoche (`ActivityQuiesce.epoch` vor der Lesung), die Generation und die Katalog-Revision des Verzeichnisses.
///
/// **Wiederverwendung nur bei frischem Stand:** `WatchProgressRepository.prepareStampDirectory` liest vor jeder Nutzung die aktive
/// Generation, den Verzeichnisstempel und die Katalog-Revision (`CatalogRevision`) neu; nur bei gleicher Generation, aktuellem Stempel,
/// gleicher gerader Revision (kein Schreiber im Katalog-Tor) und unveränderter Epoche gilt der
/// Eintrag, sonst wird neu gelesen und ersetzt. Ein nicht mehr aktueller Stempel verwirft den Eintrag (auch bei gelöschter
/// Quelle: ohne Meta-Zeile gibt es weder Generation noch Stempel). Ein Reset (`engage`) erhöht die Epoche und entwertet ihn.
/// Im Tor prüft der Nachweis Generation und Stempel unabhängig davon noch einmal.
///
/// **Keine Sperre gegen doppelte Lesung:** Zwei gleichzeitige Takte können beide lesen; jeder Eintrag trägt seinen eigenen Stand,
/// und der spätere ersetzt den früheren. Ein Eintrag mit falschem Stand wird nie genutzt.
final class StampDirectoryCache: Sendable {
    static let shared = StampDirectoryCache()
    /// Tests binden einen eigenen Zwischenspeicher, damit parallel laufende Suiten sich nicht gegenseitig verdrängen.
    @TaskLocal static var current: StampDirectoryCache = .shared

    private struct Entry {
        let sourceID: UUID
        let epoch: UInt64
        let directory: TitleProof.StampDirectory
    }

    private let box = Mutex<Entry?>(nil)

    func lookup(sourceID: UUID, generation: UUID?, epoch: UInt64, catalogRevision: UInt64) -> TitleProof.StampDirectory? {
        box.withLock { entry in
            guard let entry, entry.sourceID == sourceID, entry.epoch == epoch,
                  entry.directory.generation == generation, entry.directory.catalogRevision == catalogRevision else {
                return nil
            }
            return entry.directory
        }
    }

    /// `epoch` ist die Epoche **vor** der Lesung: Begann während der Lesung ein Reset, passt der Eintrag nie mehr.
    func store(_ directory: TitleProof.StampDirectory, sourceID: UUID, epoch: UInt64) {
        box.withLock { $0 = Entry(sourceID: sourceID, epoch: epoch, directory: directory) }
    }

    func invalidate(sourceID: UUID) {
        box.withLock { entry in
            if entry?.sourceID == sourceID { entry = nil }
        }
    }

    /// Nur Tests: Ob ein Eintrag der Quelle vorliegt.
    func holds(sourceID: UUID) -> Bool {
        box.withLock { $0?.sourceID == sourceID }
    }
}
