import Foundation
import SwiftData
import IPTVModels

/// **Sammler für die Senderlogos des Programmführer-Feeds** (B-904, Plan §2.3).
///
/// Schlüssel ist die **kanonische Kennung** (`EPGChannelID.normalized`). Die Regeln:
/// - **Der erste Feed mit sauberer Adresse gewinnt** je Kennung. Ein späterer Feed füllt nur
///   Lücken. Das bildet den Vorrang „Anbieter-EPG zuerst" ohne Umbau ab.
/// - **Eine unsaubere Adresse belegt nichts** (`CleanHTTPAddress`): Sie wird nicht gespeichert und
///   hindert auch keinen späteren Feed, eine saubere zu liefern.
/// - **Gedeckelt** bei `limit` verschiedenen Kennungen. Ein Überlauf ist kein Fehler, sondern
///   „weniger Logos", und er wird als **Zahl** protokolliert — nie mit Adresse oder Kennung.
///
/// **Keine abgeleitete Struktur, also kein zweiter Deckel.** Der Sammler besteht aus genau einem
/// Wörterbuch; sein Deckel ist der einzige (Lehre aus dem Namensdeckel, `Architecture.md`,
/// „Unabhängige Deckel auf zusammenhängenden Daten").
struct EPGIconCollector {
    /// Kanonische Kennung → saubere Adresse.
    private(set) var addresses: [String: String] = [:]
    /// Wie viele Meldungen wegen des Deckels nicht aufgenommen wurden. Eine Zahl, kein Inhalt.
    private(set) var droppedForLimit = 0
    let limit: Int

    init(limit: Int) {
        self.limit = limit
    }

    /// Nimmt ein Logo entgegen. `canonicalID` ist die bereits kanonisierte, nicht leere Kennung.
    mutating func note(canonicalID: String, address raw: String) {
        // Auch die Kennung ist auf dieselbe Bytezahl begrenzt: Sonst wäre der Sammler nur auf der
        // Adressseite gedeckelt (50.000 × 512 Bytes) und über beliebig lange Schlüssel doch offen.
        guard !canonicalID.isEmpty, canonicalID.utf8.count <= CleanHTTPAddress.maxUTF8Bytes,
              addresses[canonicalID] == nil,
              let clean = CleanHTTPAddress.sanitized(raw)
        else { return }
        guard addresses.count < limit else {
            droppedForLimit += 1
            return
        }
        addresses[canonicalID] = clean
    }
}

extension ChannelCacheRepository {
    /// Wie viele Senderlogos der Import höchstens aufnimmt — dieselbe Größenordnung wie der
    /// Namensdeckel (`epgChannelNameLimit`). Ein Sicherheitsnetz, kein Betriebsmittel.
    static let epgChannelIconLimit = 50_000

    /// Schreibt die gesammelten Logos unter der Staging-Generation — **im selben `write`-Block wie
    /// die Namen**, direkt hinter `insertChannelNameIndex`. Damit schaltet derselbe Marker Sendungen,
    /// Namen und Icons gemeinsam um; ein Fehler oder Abbruch räumt sie über dieselben Wege
    /// (Staging-Löschung, `rollback()`), und sichtbar wird nie etwas vor dem Marker.
    ///
    /// **Zwischengespeichert in Batches** wie die Namen (`Architecture.md` verlangt das für lokale
    /// Cache-Ersetzungen), und wie dort **ohne eigenen Abbruchpunkt**: Die Schleife läuft über eine
    /// bereits im Speicher liegende, gedeckelte Menge; der Abbruchpunkt der EPG-Stufe bleibt der
    /// Parser-Rückruf, und der Anker vor dem Marker fängt den Rest ab.
    func insertChannelIcons(
        _ icons: [String: String], sourceID: UUID, generation: UUID, batchSize: Int
    ) throws {
        var geschrieben = 0
        for (kennung, adresse) in icons {
            modelContext.insert(CachedEPGChannelIcon(
                channelTvgID: kennung, iconURL: adresse, sourceID: sourceID, generation: generation
            ))
            geschrieben += 1
            if geschrieben.isMultiple(of: batchSize) { try modelContext.saveUnlessResetting() }
        }
        // Der Rest-Batch — die Prüfung oben greift nur an exakten Grenzen.
        try modelContext.saveUnlessResetting()
    }

    /// Die Logos einer Quelle, restlos — für die Quellen-Löschung (Weg 6). Wohnt bei den übrigen
    /// EPG-Löschwegen, damit, wer dort einen Weg ergänzt, die anderen daneben sieht.
    func deleteEPGChannelIcons(sourceID: UUID) throws {
        try modelContext.delete(
            model: CachedEPGChannelIcon.self, where: #Predicate { $0.sourceID == sourceID }
        )
    }

    /// Der Deckel hat gegriffen. Nur Zahlen — die Kennungen und Adressen kommen aus einer fremden
    /// Datei und gehören nicht ins Protokoll (ADR 0002), und die lokale Quellenkennung wird zur
    /// Korrelation nicht ausgegeben.
    func logEPGChannelIconOverflow(tracked: Int, dropped: Int) {
        epgDiagnosticsLogger.error(
            """
            epg-channel-icons-truncated \
            tracked=\(tracked, privacy: .public) dropped=\(dropped, privacy: .public)
            """
        )
    }
}
