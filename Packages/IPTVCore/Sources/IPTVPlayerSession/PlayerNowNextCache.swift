import Foundation
import Observation
import SwiftData
import IPTVEPG
import IPTVModels
import IPTVSync

/// Schlanker, Player-lokaler Now/Next-Cache. Er lädt ausschließlich den gerade gezappten Kanal
/// und prüft dessen Ablaufzeit vor einem weiteren Zugriff.
///
/// **`@Observable` ist hier nicht schmückend, sondern die tragende Eigenschaft**:
/// `PlayerZapController.currentNowNext` liest über `entry(for:)`, und die Overlays
/// lesen `currentNowNext`. Ohne Beobachtbarkeit ist das Füllen des Caches für SwiftUI unsichtbar
/// — die EPG-Zeile unter dem Sendernamen bliebe leer, bis zufällig eine andere beobachtete
/// Eigenschaft einen Neuaufbau auslöst. Der Vorgänger `NowNextViewStore` war aus demselben Grund
/// beobachtbar; beim Umzug ins Paket ging das verloren.
///
/// **Ein beobachtetes Dictionary genügt hier, anders als beim Vorgänger.** `NowNextViewStore`
/// legte jeden Eintrag zusätzlich in eine eigene `@Observable`-Box, weil in der Senderliste ein
/// Schreibvorgang für EINEN Sender sonst alle sichtbaren Zeilen invalidierte (gemessen: 95–950
/// Neuaufbauten pro Sekunde beim Scrollen). Im Player gibt es genau einen sichtbaren Kanal; das
/// Problem existiert hier nicht.
///
/// **Obergrenze:** Der Cache räumt bewusst nicht auf. Er lebt nur so lange wie diese eine
/// Player-Präsentation und wächst um höchstens einen Eintrag je gezapptem Sender — beim
/// Durchzappen einer sehr großen Quelle also monoton, aber begrenzt durch die Sitzungsdauer.
@MainActor
@Observable
final class PlayerNowNextCache {
    /// Eine Lesung samt Lesefassung (B-905 PR 5d): in der App `nowNextRead` des Hintergrund-Stores.
    typealias Read = @Sendable (LiveProgrammeLayout.ChannelLookup, UUID, Date) async throws
        -> (nowNext: NowNext, version: EPGReadVersion?)

    /// `epoch`: die Veröffentlichungsepoche beim Fragen (B-905 PR 5d). Bei geschlossenem Schalter
    /// immer 0 und damit immer gleich der aktuellen — der Eintrag verhält sich wie bisher.
    fileprivate struct Entry { let value: NowNext; let expiresAt: Date; let epoch: UInt64 }
    @ObservationIgnored private let read: Read
    @ObservationIgnored private let sourceID: UUID
    @ObservationIgnored private let consumerGuard: EPGConsumerGuard
    private var entries: [LiveProgrammeLayout.ChannelLookup: Entry] = [:]
    /// Koordinationszustand, kein Anzeigewert: Ein beobachtetes `inFlight` invalidierte die
    /// lesende View bei jedem Ladebeginn, ohne dass sich etwas Sichtbares geändert hätte.
    @ObservationIgnored private var inFlight: Set<LiveProgrammeLayout.ChannelLookup> = []
    /// **Die eine Fassungsordnung** (V3, V-23): Die gemerkte Lesefassung und ihre Ordnung nach Happens-before liegen im
    /// Baustein `EPGVersionOrder`; geschlossen ist jeder Token `nil` und ändert nichts.
    @ObservationIgnored private var versionOrder = EPGVersionOrder()
    /// So oft wird eine über ein Ereignis hinweg gelesene Antwort höchstens neu erfragt.
    private static let maxAsks = 3

    convenience init(
        container: ModelContainer, sourceID: UUID, consumerGuard: EPGConsumerGuard = .current
    ) {
        let storeTask = Task { await ProgrammeStore.makeBackground(modelContainer: container) }
        self.init(sourceID: sourceID, consumerGuard: consumerGuard) { lookup, sourceID, date in
            // B-890: **aus einer losgelösten Task** (Muster `NowNextBackgroundReader`, B-895). Der
            // Modell-Executor des Stores führt seine Arbeit auf dem Thread aus, der sie einreiht;
            // vom Hauptaktor aus liefe die SwiftData-Lesung — jetzt samt Beschreibung — auf dem
            // Hauptthread. Abbruch erbt die Task bewusst nicht (siehe unten: ein fertig gelesenes
            // Ergebnis ist nach Sender geschlüsselt und bleibt gültig).
            try await Task.detached(priority: .userInitiated) {
                let read = try await storeTask.value.nowNextRead(
                    lookup: lookup, sourceID: sourceID, at: date, includingDescription: true
                )
                return (nowNext: read.nowNext, version: read.version)
            }.value
        }
    }

    init(sourceID: UUID, consumerGuard: EPGConsumerGuard = .current, read: @escaping Read) {
        self.sourceID = sourceID
        self.consumerGuard = consumerGuard
        self.read = read
    }

    /// Der Eintrag eines Senders; einer aus einer älteren Veröffentlichungsepoche gilt auch hier nicht
    /// mehr (B-905 PR 5d, B8: ein Cachetreffer wird beim Lesen geprüft, nicht nur beim Laden).
    func entry(for lookup: LiveProgrammeLayout.ChannelLookup) -> NowNext? {
        guard let entry = entries[lookup], entry.epoch == consumerGuard.epoch else { return nil }
        return entry.value
    }

    /// Der Stand beim Fragen beziehungsweise beim Rücklauf.
    private func stamp() -> EPGAskStamp {
        EPGAskStamp(published: consumerGuard.epoch, order: versionOrder.count)
    }

    /// **Die eine Annahme** des Players (S1). Der Player pausiert nicht und hat keinen eigenen Stand (`local`, `owner`).
    private func admission(_ asked: EPGAskStamp) -> EPGStandVerdict {
        EPGStandVerdict.judge(
            asked: asked, now: stamp(), isCancelled: consumerGuard.isEnforced && Task.isCancelled, isActive: true
        )
    }

    /// V3 und V-23: `false` heißt unvergleichbar (verwerfen, neu fragen); eine nachweislich neuere Fassung räumt die übrigen.
    private func acceptVersion(_ token: EPGReadVersion?, askedAt order: UInt64) -> Bool {
        switch versionOrder.judge(token, askedAt: order) {
        case .unordered: return false
        case .newer: entries.removeAll()
        case .first, .same: break
        }
        versionOrder.remember(token)
        return true
    }

    func loadIfNeeded(_ lookup: LiveProgrammeLayout.ChannelLookup, at date: Date) async {
        if let cached = entries[lookup], cached.expiresAt > date, cached.epoch == consumerGuard.epoch { return }
        guard inFlight.insert(lookup).inserted else { return }
        defer { inFlight.remove(lookup) }
        do {
            let sourceID = sourceID
            for _ in 0..<Self.maxAsks {
                let asked = stamp()
                let result = try await read(lookup, sourceID, date)
                // **Eine Annahme, dann alle Wirkungen** (Invariante S1): Offen verwirft ein abgebrochener Aufrufer alles,
                // auch einen Erfolg; ein Ereignis zwischen Frage und Rücklauf heißt neu fragen. Geschlossen ist das Urteil
                // immer `current` (kein Abbruchurteil, Epoche 0).
                switch admission(asked) {
                case .drop: return
                case .askAgain: continue
                case .current: break
                }
                // V3: Eine andere Lesefassung als die gemerkte macht alle übrigen Einträge ungültig — aber nur, wenn
                // diese Lesung nachweislich später las (V-23); sonst unvergleichbar: verwerfen, neu fragen.
                guard acceptVersion(consumerGuard.token(result.version), askedAt: asked.order) else { continue }
                let value = result.nowNext
                let expiration = value.now?.stop ?? value.next?.start ?? date.addingTimeInterval(60)
                entries[lookup] = Entry(value: value, expiresAt: expiration, epoch: asked.published)
                return
            }
        } catch is CancellationError {
            // Ein beendeter Player darf seinen begrenzten EPG-Abruf abbrechen.
        } catch {
            // B-599: derselbe Logkanal wie auf der Import- und Abfrageseite, damit sich der
            // komplette EPG-Weg am Gerät weiterhin mit einem einzigen Filter verfolgen lässt.
            Log.epgRead.error(
                "epg-read-failed type=\(String(describing: type(of: error)), privacy: .public)"
            )
        }
    }
}
