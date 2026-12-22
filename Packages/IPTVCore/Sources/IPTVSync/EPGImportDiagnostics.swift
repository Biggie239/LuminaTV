import Foundation
import OSLog
import SwiftData
import IPTVModels
import IPTVParsing

/// B-599-Diagnose: eigener Kanal, damit sich der komplette EPG-Weg — Feed, Import, Abgleich und
/// Abfrage — am Gerät mit einem einzigen Filter verfolgen lässt.
///
/// **ADR 0002 durchgängig:** In keiner dieser Zeilen steht eine Adresse, ein Sendungstitel oder
/// eine Senderkennung im Klartext. Es gibt ausschließlich Anzahlen, Wahrheitswerte, gekürzte
/// Hashes und Zeitangaben als **Abstand zu jetzt in Stunden** — für die Frage, ob das Zeitfenster
/// des Feeds überhaupt um die Gegenwart liegt, ist der Abstand ohnehin aussagekräftiger als eine
/// absolute Zeit.
let epgDiagnosticsLogger = Log.epg

/// Sammelt während des EPG-Imports die Kennzahlen, an denen sich B-599 entscheiden lässt.
///
/// Bewusst eine eigene Klasse statt zusätzlicher Felder im Streaming-Zustand: Sie hält die
/// Zählerpflege aus der ohnehin langen Import-Schleife heraus und macht die Messung als
/// eigenständigen Belang sichtbar.
final class EPGImportDiagnostics {
    private(set) var skippedCount = 0
    private(set) var stopMissingCount = 0
    private(set) var emptyChannelIDCount = 0
    private(set) var expiredCount = 0
    private(set) var minStart: Date?
    private(set) var maxStart: Date?
    private(set) var maxStop: Date?
    /// Hashes statt Zeichenketten: Für Anzahl und Schnittmenge genügen sie, und es landet nichts
    /// Rückrechenbares im Log.
    private(set) var channelIDHashes: Set<Int> = []
    /// Gesetzt, sobald der Deckel greift. **Ohne dieses Flag wäre der Deckel gefährlicher als das
    /// unbegrenzte Wachstum:** Eine abgeschnittene Messung sähe im Protokoll aus wie eine
    /// vollständige, und `matched` würde als exakte Zahl gelesen statt als Untergrenze.
    private(set) var channelIDSetTruncated = false

    /// Deckel für die Kennungs-Menge. Reale Feeds haben höchstens niedrige fünfstellige
    /// Senderzahlen; jenseits davon **ist** der Feed pathologisch — und dann ist das Flag selbst
    /// der Befund („der Feed vergibt eine eigene Kennung je Sendung"). Der Deckel verwandelt
    /// unbegrenztes Wachstum also in ein ausdrückliches Signal, statt Aussagekraft zu verlieren.
    static let channelIDHashLimit = 50_000

    /// Eine gelesene Sendung verbuchen.
    ///
    /// Beide Zähler prüfen bewusst den **geparsten** Wert, nicht das fertige Datenobjekt: Die
    /// Abbildung setzt bei fehlender Endzeit den Platzhalter „Ende = Anfang“ und ersetzt eine
    /// leere Kennung durch einen Leerstring. Danach wäre eine echte Null-Minuten-Sendung nicht
    /// mehr von einer fehlenden Endzeit zu unterscheiden — und genau diese Unterscheidung ist
    /// der Kern der Untersuchung.
    func record(_ parsed: ParsedProgramme) {
        if parsed.stop == nil { stopMissingCount += 1 }
        if let canonical = EPGChannelID.normalized(parsed.channelTvgID) {
            let hash = canonical.hashValue
            // Zuerst die Mitgliedschaft prüfen: Bei genau erreichtem Deckel liefe sonst
            // JEDE weitere Sendung einer BEREITS erfassten Kennung in den Else-Zweig und setzte
            // die Abschneide-Markierung — obwohl nichts verworfen wurde. Die Markierung wäre dann
            // fast immer gesetzt und `matched` fälschlich nur noch als Untergrenze lesbar; der
            // Deckel hätte die Messung verdorben statt sie zu schützen.
            if channelIDHashes.contains(hash) {
                // bereits erfasst — kein Wachstum, keine Abschneidung
            } else if channelIDHashes.count < Self.channelIDHashLimit {
                channelIDHashes.insert(hash)
            } else {
                channelIDSetTruncated = true
            }
        } else {
            emptyChannelIDCount += 1
        }
        minStart = min(minStart ?? parsed.start, parsed.start)
        maxStart = max(maxStart ?? parsed.start, parsed.start)
        if let stop = parsed.stop { maxStop = max(maxStop ?? stop, stop) }
    }

    /// Eine Sendung, die der Parser mangels verwertbarer Startzeit verworfen hat.
    func recordSkipped() {
        skippedCount += 1
    }

    /// Bereits beendete Sendung, die der aktuelle Now/Next-Cache nicht mehr benötigt.
    func recordExpired() {
        expiredCount += 1
    }
}

/// Größe und Packungs-Kennung des geladenen Feeds (M1).
///
/// `1f 8b` ist die Gzip-Kennung. Steht sie am Anfang, ist die Datei gepackt und der Parser kann
/// sie nicht lesen — bisher war das von einem inhaltlich leeren Feed nicht zu unterscheiden. Eine
/// auffällig kleine Datei deutet auf eine Fehlerseite statt eines Exports.
/// `unpacked` (B-600): Nach dem Entpacken wird eine ZWEITE Zeile geschrieben, damit im Log beides
/// steht — was angekommen ist und was daraus wurde. Die erste Zeile muss unverändert die **rohe**
/// Ankunftsform melden, sonst verliert die Diagnose ihren Zweck.
/// `feedIndex` (B-600 PR 3): Bei mehreren Adressen im Playlist-Kopf entsteht je Feed eine Zeile —
/// der Index ordnet sie der Position in der Kandidatenliste zu (nur die Zahl, nie die Adresse).
func logEPGFeedShape(at fileURL: URL, sourceID: UUID, feedIndex: Int, unpacked: Bool = false) {
    let size = try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int
    epgDiagnosticsLogger.info(
        """
        epg-feed sourceID=\(sourceID, privacy: .public) \
        feed=\(feedIndex, privacy: .public) \
        bytes=\((size ?? nil) ?? -1, privacy: .public) \
        gzip=\(EPGFeedUnpacker.isGzip(at: fileURL), privacy: .public) \
        unpacked=\(unpacked, privacy: .public)
        """
    )
}

extension ChannelCacheRepository {
    /// Seitengröße des Abgleich-Durchlaufs — dieselbe Größenordnung wie die übrigen gedeckelten
    /// Durchläufe des Repositories.
    static var diagnosticsPageSize: Int { 2_000 }

    /// **Gesamt**-Deckel des Abgleichs. Seitenweise zu lesen begrenzt nur die Spitze je
    /// Seite, nicht die Gesamtarbeit: Ein sechsstelliger Senderbestand ergäbe Dutzende Seiten mit
    /// wachsendem Versatz — nach **jedem** Import, allein für eine Messung. Die Frage, die dieser
    /// Abgleich beantwortet („trägt überhaupt ein nennenswerter Teil der Sender eine Kennung?"),
    /// ist aus einer Stichprobe genauso gut zu beantworten wie aus dem Gesamtbestand.
    static var diagnosticsChannelScanLimit: Int { 20_000 }

    /// Was der EPG-Import tatsächlich geschrieben hat (M3) und ob es zu den Sendern der Quelle
    /// passt (M4).
    ///
    /// M4 ist der entscheidende Abgleich: Trägt **kein** Sender eine Programm-Kennung, fragt die
    /// Oberfläche nie an — ganz gleich, wie viele Sendungen gespeichert wurden. Dieser Fall ließ
    /// sich bisher nicht von einer fehlgeschlagenen Zuordnung trennen, obwohl beide völlig
    /// unterschiedliche Ursachen haben.
    /// `duplicatesSkipped`/`dedupTruncated` (B-600 PR 3): Bilanz des Kanal-Dedups über mehrere
    /// Feeds — wie viele Sendungen bereits belegter Kennungen verworfen wurden, und ob der
    /// Dedup-Deckel griff (dann sind Duplikate möglich, nie Datenverlust). Defaults lassen den
    /// **Der Deckel der Namenszuordnung hat gegriffen** (B-707).
    ///
    /// Ohne diese Zeile sähe eine unvollständige Zuordnung aus wie eine vollständige — und die
    /// Folge wäre „manche Sender bekommen kein Programm", also genau das Symptom, das B-707
    /// beheben soll. Dasselbe Muster wie beim Kennungs-Dedup daneben.
    func logEPGChannelNameOverflow(sourceID: UUID, tracked: Int) {
        epgDiagnosticsLogger.error(
            """
            epg-channel-names-truncated sourceID=\(sourceID, privacy: .public) \
            tracked=\(tracked, privacy: .public)
            """
        )
    }

    /// Ein-Feed-Fall unverändert.
    func logEPGImportShape(
        sourceID: UUID, written: Int, diagnostics: EPGImportDiagnostics,
        duplicatesSkipped: Int = 0, dedupTruncated: Bool = false
    ) {
        let now = Date()
        func hours(_ date: Date?) -> Int { date.map { Int($0.timeIntervalSince(now) / 3600) } ?? Int.min }

        epgDiagnosticsLogger.info(
            """
            epg-import sourceID=\(sourceID, privacy: .public) \
            written=\(written, privacy: .public) \
            skippedNoStart=\(diagnostics.skippedCount, privacy: .public) \
            stopMissing=\(diagnostics.stopMissingCount, privacy: .public) \
            emptyChannelID=\(diagnostics.emptyChannelIDCount, privacy: .public) \
            expired=\(diagnostics.expiredCount, privacy: .public) \
            distinctChannelIDs=\(diagnostics.channelIDHashes.count, privacy: .public) \
            minStartH=\(hours(diagnostics.minStart), privacy: .public) \
            maxStartH=\(hours(diagnostics.maxStart), privacy: .public) \
            maxStopH=\(hours(diagnostics.maxStop), privacy: .public) \
            idSetTruncated=\(diagnostics.channelIDSetTruncated, privacy: .public) \
            dupSkipped=\(duplicatesSkipped, privacy: .public) \
            dedupTruncated=\(dedupTruncated, privacy: .public)
            """
        )

        logEPGChannelMatch(sourceID: sourceID, diagnostics: diagnostics)
    }

    /// Der sichtbare Live-Marker als `Result` statt als `try?` (B-612).
    ///
    /// **Der Umweg ist nötig, nicht schmückend:** Seit Swift 5 flacht `try?` verschachtelte
    /// Optionals ab. `guard let x = try? activeGeneration(...)` könnte deshalb einen echten
    /// `nil`-Marker — also den ganz normalen Altbestand — nicht von einem Datenbankfehler
    /// unterscheiden und bräche die Diagnose für jeden Nutzer ab, der noch nie einen Umschwenk
    /// erlebt hat. `Result` hält die beiden Fälle auseinander.
    private func visibleLiveGeneration(sourceID: UUID) -> Result<UUID?, Error> {
        Result { try ChannelFetch.activeGeneration(sourceID: sourceID, kind: .live, in: modelContext) }
    }

    /// Abgleich zwischen den Sendern der Quelle und den importierten Kennungen (M4) — gedeckelt
    /// und seitenweise, weil er direkt nach dem Import läuft.
    private func logEPGChannelMatch(sourceID: UUID, diagnostics: EPGImportDiagnostics) {
        // Gedeckelt und seitenweise (harte Regel 7): Ein Sender-Bestand kann sechsstellig
        // sein. Ein Fetch über alles würde ausgerechnet direkt nach dem Import — also im ohnehin
        // speicherkritischsten Moment — sämtliche Zeilen materialisieren. `propertiesToFetch`
        // begrenzt nur die Spalten, nicht die Anzahl. Muster wie `normalizeLegacyProgrammeIDs`.
        var total = 0
        var withIDCount = 0
        var matched = 0
        var offset = 0
        var scanTruncated = false
        // B-612: Die Diagnose zählt den SICHTBAREN Senderbestand. Ohne Filter mischte ein
        // parallel laufender Kanal-Import seine Staging-Zeilen in `liveChannels`/`withTvgID` —
        // und ein verfälschter Messwert führt zur falschen Ursache.
        //
        // Ein Fehlschlag beim Marker-Lesen wird ebenso behandelt wie ein Fehlschlag beim Seiten-
        // Lesen (Zweig darunter): abbrechen und `failed=true` melden.
        //
        // Bewusst ohne Nachprüfung über den Scan: Wechselt der Marker mittendrin, sind die Zahlen
        // genähert. Das ist für eine Diagnose tragbar und steht neben `scanTruncated` im
        // Protokoll — im Gegensatz zu einer erfundenen Null.
        guard case .success(let generation) = visibleLiveGeneration(sourceID: sourceID) else {
            epgDiagnosticsLogger.error("epg-match sourceID=\(sourceID, privacy: .public) failed=true")
            return
        }
        while true {
            // Index-Sortierung und Spalten-Deckel stehen mit ihrer Begründung in `ChannelFetch+Scans`.
            let descriptor = ChannelFetch.liveTvgIDScan(
                sourceID: sourceID, generation: generation,
                limit: Self.diagnosticsPageSize, offset: offset
            )
            // Ein Fehlschlag darf NICHT still als Ergebnis durchgehen: `liveChannels=0` ist das
            // wichtigste Signal dieser Diagnose („kein Sender trägt eine Kennung"). Ein maskierter
            // Fehler sähe genauso aus und würde zur falschen Ursache führen.
            guard let page = try? modelContext.fetch(descriptor) else {
                epgDiagnosticsLogger.error(
                    "epg-match sourceID=\(sourceID, privacy: .public) failed=true"
                )
                return
            }
            if page.isEmpty { break }
            total += page.count
            for channel in page {
                guard let canonical = EPGChannelID.normalized(channel.tvgID) else { continue }
                withIDCount += 1
                if diagnostics.channelIDHashes.contains(canonical.hashValue) { matched += 1 }
            }
            if page.count < Self.diagnosticsPageSize { break }
            offset += page.count
            if offset >= Self.diagnosticsChannelScanLimit {
                // Die Markierung wird NUR auf Nachweis gesetzt, nicht beim blossen Erreichen der
                // Grenze: Bei einem Bestand von exakt 20.000 Sendern bliebe sonst
                // nichts uebrig und die Stichprobe waere vollstaendig — trotzdem stuende
                // `scanTruncated=true` im Protokoll und die Zahlen gaelten faelschlich nur als
                // Untergrenze. Eine Grenze zu erreichen und etwas auszulassen sind zwei
                // verschiedene Dinge; hier entscheidet eine winzige, indexgedeckte Nachfrage.
                let probe = ChannelFetch.liveTvgIDScan(
                    sourceID: sourceID, generation: generation, limit: 1, offset: offset
                )
                scanTruncated = ((try? modelContext.fetch(probe))?.isEmpty == false)
                break
            }
        }

        epgDiagnosticsLogger.info(
            """
            epg-match sourceID=\(sourceID, privacy: .public) \
            liveChannels=\(total, privacy: .public) \
            withTvgID=\(withIDCount, privacy: .public) \
            matched=\(matched, privacy: .public) \
            idSetTruncated=\(diagnostics.channelIDSetTruncated, privacy: .public) \
            scanTruncated=\(scanTruncated, privacy: .public)
            """
        )
    }
}
