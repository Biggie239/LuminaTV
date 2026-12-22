import Foundation
import os

/// **Die eine Grenze, an der Ablegen und Zurücksetzen sich einigen** (B-744).
///
/// **Warum es diesen Typ gibt.** Die Epoche allein genügt nicht. Wer sie unter einer Sperre
/// abfragt und die Datei danach ablegt, hat ein Prüf-dann-handle-Rennen: Zwischen Antwort und
/// Ablage kann das Zurücksetzen die Epoche erhöhen **und** die Ablage räumen — und der bereits
/// freigegebene Rückruf schreibt die Playlist anschließend zurück. Genau derselbe Schaden wie
/// vorher, nur durch ein kleineres Fenster.
///
/// Deshalb wird hier nicht *gefragt*, sondern *beauftragt*: `stageIfCurrent` entscheidet und legt
/// unter **derselben** Sperre ab, und `finishReset` räumt unter derselben Sperre. Die Invariante
/// hängt damit an der Schnittstelle statt an der Reihenfolge zweier Aufrufe.
///
/// **Warum das Dateisystem unter der Sperre liegt.** Beide Operationen sind kurz — ein Verschieben
/// und ein Löschen — und die Zustellung läuft ohnehin über eine serielle Reihe. Die Alternative,
/// zwei Sperren, brächte eine Reihenfolgefrage zurück, die genau der Fehler ist, den dieser Typ
/// beseitigt. Der Tausch ist bewusst.
///
/// **Warum im Paket und nicht im Adapter.** Der Adapter hat kein Test-Ziel. Ein Rennen, das
/// niemand nachstellen kann, ist ein Versprechen, kein Beleg — hier lässt sich die Verschränkung
/// in kontrollierter Reihenfolge fahren.
public final class PlaylistStagingCoordinator: Sendable {
    private struct Stand {
        var epoche = 0
        var ablageGeneration = 0
    }

    private let staging: any PlaylistStaging
    private let stand = OSAllocatedUnfairLock(initialState: Stand())

    public init(staging: any PlaylistStaging) {
        self.staging = staging
    }

    /// Die Epoche, die ein neu gestarteter Auftrag mitbekommt.
    public var currentEpoch: Int {
        stand.withLock { $0.epoche }
    }

    /// **Steigt bei jedem erfolgreichen Ablegen**.
    ///
    /// Die Ablage wechselt ihren Zustand auf der Delegate-Reihe der Hintergrund-Sitzung — also zu
    /// einem Zeitpunkt, den keine Ansicht kennt. Wer die Wiederaufnahme nur an die Quellenliste
    /// hängt, verpasst genau die Reihenfolge „Quellen längst geladen, Datei kommt danach": Die
    /// Quellen-IDs ändern sich dabei nicht, und niemand sieht mehr nach. Dieser Zähler macht den
    /// Wechsel beobachtbar.
    ///
    /// Monoton und ohne Rücksetzweg: Ein Beobachter muss nur erkennen, DASS sich etwas geändert
    /// hat, nicht was.
    public var stageGeneration: Int {
        stand.withLock { $0.ablageGeneration }
    }

    /// Was aus einem Ablege-Versuch geworden ist.
    public enum StageOutcome: Sendable, Equatable {
        case staged
        /// Der Auftrag gehört nicht mehr zum geltenden Bestand — es wurde **nichts** abgelegt.
        case discarded
        /// Die Ablage hat den Dienst verweigert (praktisch immer voller Speicher).
        case failed
    }

    /// Legt ab — **aber nur**, wenn der Auftrag noch zum geltenden Bestand gehört.
    ///
    /// Entscheidung und Ablage liegen in einer einzigen Sperre. Ein gleichzeitig laufendes
    /// Zurücksetzen kommt entweder vorher zum Zug (dann sieht dieser Aufruf die neue Epoche und
    /// legt nichts ab) oder nachher (dann räumt es die eben abgelegte Datei mit weg). Ein
    /// Zwischenzustand, in dem beides halb passiert ist, existiert nicht.
    ///
    /// - Parameter taskEpoch: `nil` für einen Auftrag ohne lebenden Aufrufer (Kaltstart).
    public func stageIfCurrent(
        from temporaryURL: URL, sourceID: UUID, playlistDigest: String, taskEpoch: Int?
    ) -> StageOutcome {
        stand.withLock { stand in
            guard PlaylistResetGate.mayStage(taskEpoch: taskEpoch, resetEpoch: stand.epoche) else {
                return .discarded
            }
            do {
                try staging.stage(from: temporaryURL, sourceID: sourceID, playlistDigest: playlistDigest)
                // Nur der Erfolg zählt: Ein verworfener oder gescheiterter Versuch hat die Ablage
                // nicht verändert und darf keinen Beobachter wecken.
                stand.ablageGeneration += 1
                return .staged
            } catch {
                return .failed
            }
        }
    }

    /// Beginnt ein Zurücksetzen: Die Epoche springt, **bevor** irgendetwas anderes geschieht.
    ///
    /// Ab hier legt kein Auftrag von vorher mehr ab — auch keiner, dessen Erfolgsrückruf schon in
    /// der Zustellreihe steht. Getrennt von `finishReset`, weil zwischen beiden die Systemaufträge
    /// abgebrochen werden und das ein Wartepunkt ist.
    public func beginReset() {
        stand.withLock { $0.epoche += 1 }
    }

    /// Schließt das Zurücksetzen ab und räumt die Ablage — unter derselben Sperre wie das Ablegen.
    ///
    /// `false`, wenn das Räumen scheiterte; der Aufrufer protokolliert das und macht weiter, denn
    /// ein nicht löschbarer Rest ist kein Grund, ein Zurücksetzen abzubrechen.
    @discardableResult
    public func finishReset() -> Bool {
        stand.withLock { _ in
            do {
                try staging.removeAll()
                return true
            } catch {
                return false
            }
        }
    }

    /// Die gültige Datei dieser Quelle — oder `nil`.
    public func usableFile(sourceID: UUID, playlistDigest: String, now: Date) -> URL? {
        stand.withLock { _ in
            staging.usableFileURL(sourceID: sourceID, playlistDigest: playlistDigest, now: now)
        }
    }

    /// Entfernt die abgelegte Datei einer Quelle. Fehler sind hier folgenlos.
    public func discard(sourceID: UUID) {
        stand.withLock { _ in try? staging.remove(sourceID: sourceID) }
    }

    /// Räumt, was zeitlich nicht mehr gilt. Fehler sind hier folgenlos.
    public func sweepExpired(now: Date) {
        stand.withLock { _ in try? staging.sweepExpired(now: now) }
    }

    /// Räumt zusätzlich, was keiner lebenden Quelle mehr gehört.
    ///
    /// Braucht die Liste der Quellen und kann deshalb nur von einer Stelle kommen, die SwiftData
    /// sieht — der Übertragungsdienst selbst kennt sie nicht.
    public func sweep(keeping sourceIDs: Set<UUID>, now: Date) {
        stand.withLock { _ in try? staging.sweep(keeping: sourceIDs, now: now) }
    }

    /// Die Quellen, für die eine Wiederaufnahme überhaupt in Frage kommt.
    public func stagedSourceIDs(now: Date) -> Set<UUID> {
        stand.withLock { _ in staging.stagedSourceIDs(now: now) }
    }
}
