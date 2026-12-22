import Foundation
import SwiftData
import IPTVPlayback
import IPTVSync
/// Geteilter Schreib-Pfad für Wiedergabefortschritt (B-201/202, B-213-Snapshot-Felder) — aus
/// `PlayerScreen.writeProgress` extrahiert: `PiPPlaybackHolder` muss
/// denselben Pfad nutzen, sobald PiP ohne sichtbaren `PlayerScreen` weiterläuft, sonst friert der
/// Fortschritt beim Detach ein. Eine Kopie hätte riskiert, dass die B-213-Snapshot-Logik
/// (`displayTitle`/`episodeSeriesTitle`/`containerExtension`, nur für Episoden gefüllt) zwischen
/// beiden Aufrufern auseinanderläuft.
public enum WatchProgressWriter {
    /// Persistiert einen Fortschritts-Schnappschuss über `WatchProgressRepository`. Fehler bleiben
    /// still (analog Favoriten-Schreiben in `SourceChannelListView`) — Fortschritt ist Komfort,
    /// kein Kernfeature; ein Schreibfehler bedeutet nur, dass „Weiterschauen" diesen Titel nicht
    /// zeigt oder an alter Position, kein Retry-UI nötig. `time == nil` überspringt das Schreiben
    /// ganz — das heißt „kein Fortschrittsbeleg" (`PlaybackEngine.progressEvidenceTime`): noch
    /// nichts geladen, oder ein Sprung ist noch nicht bestätigt. Der gespeicherte Stand bleibt.
    public static func write(
        time: PlaybackTime?, container: ModelContainer, item: PlayableItem, sourceID: UUID,
        rounds: FilmRoundHolder? = nil
    ) async {
        guard let time else { return }
        // B-908 P5a: die aktuelle Film-Runde dieses Besitzers, am Schreiben gelesen; ohne Runde (Gate zu) der alte Weg.
        let round = item.kind == .vod ? rounds?.currentRound : nil
        do {
            // Titel-/Artwork-/Extension-Snapshot (B-213): NUR für
            // Episoden gefüllt (`item.seriesTitle` ist nur bei `PlayableItem(episode:)` gesetzt UND
            // bei der Resume-Rekonstruktion in `HomeScreen.playEpisode`, die `seriesTitle` aus dem
            // sichtbaren `WatchProgress`-Snapshot zurückspeist) — der Home-Join gegen
            // `CachedChannel` findet für Episoden-Fortschritt keinen Treffer (Episoden sind nicht
            // gecacht), das Weiterschauen-Rail liest dann diesen Snapshot statt die Zeile
            // auszulassen. `containerExtension` sichert den Direct-Resume-Tap gegen den
            // `"mp4"`-Resolver-Default ab. Das deckt auch den Fall ab, dass dieser Aufruf eine
            // NEUE Zeile anlegt (aktives Profil resumt eine bisher nur geteilt gespeicherte
            // Episode) — die Repository-MERGE-Semantik (siehe dortige Doku) schützt nur bereits
            // BESTEHENDE Zeilen vor `nil`, eine frische Zeile hat keine Altwerte zum Schützen.
            try await WatchProgressRepository.make(modelContainer: container).record(
                streamID: item.streamID, sourceID: sourceID, kind: item.kind,
                position: time.position, duration: time.duration,
                displayTitle: item.seriesTitle != nil ? item.title : nil,
                episodeSeriesTitle: item.seriesTitle,
                containerExtension: item.seriesTitle != nil ? item.containerExtension : nil,
                // B-908 P5a: die Behauptung des beim Auslöser festgehaltenen Items; ohne Kennung (immer bei
                // geschlossenem Build-Gate) `nil`, und das Repository läuft wörtlich wie vorher.
                title: ProgressTitleClaim(item: item), round: round
            )
        } catch {
            // Fortschritt ist Komfort, kein Kernfeature — siehe Doku oben. Trotzdem eine Spur
            // (B-768): sonst ist ein wiederkehrender Schreibfehler von einem einmaligen nicht zu
            // unterscheiden.
            logQuietFailure(error, "WatchProgressWriter.write")
        }
    }

    /// **Der eine Abschluss-Schreiber** („gesehen“, B-604) für Serienfolgen (B-908 P5a, Plan §29.2, F-4): Das Buch der
    /// gebundenen Folge und das Ende einer abgedockten Bild-in-Bild-Sitzung rufen nur noch diesen, damit die Feldliste und
    /// die Behauptung des festgehaltenen Items nicht mehr je Aufrufer auseinanderlaufen. Seit B-931 ist jede Serienfolge
    /// gebunden; das ungebundene Ende ohne Behauptung entfiel. Fehler bleiben still wie beim Fortschritt.
    public static func markFinished(item: PlayableItem, sourceID: UUID, container: ModelContainer) async {
        do {
            try await WatchProgressRepository.make(modelContainer: container).markFinished(
                streamID: item.streamID, sourceID: sourceID, kind: .series,
                displayTitle: item.title,
                episodeSeriesTitle: item.seriesTitle,
                containerExtension: item.containerExtension,
                title: ProgressTitleClaim(item: item)
            )
        } catch {
            logQuietFailure(error, "WatchProgressWriter.markFinished")
        }
    }
}
