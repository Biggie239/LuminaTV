import Foundation
import SwiftData
import IPTVModels

/// **Besitzer eines EPG-Bestands** (B-905, Plan §3.4): eine vorhandene `Source` **oder** eine
/// lebende externe Quelle laut `EPGSettings.fold` (angelegt oder übernommen, nicht gelöscht).
///
/// Gilt für die EPG-Schreibwege und den Aufräumlauf. Katalog-Schreibwege und Nutzerdaten behalten
/// `requireSourceExists`: Eine externe Quelle hat nur Programmtabellen.
///
/// Gelesen werden nur die Zeilen dieser einen `entryID`. Das genügt: `fold` entscheidet je Quelle
/// für sich (`create`/`adopt` vorhanden, keine `delete`-Zeile), und „Löschung gewinnt immer"
/// bleibt erhalten, weil auch die `delete`-Zeile dieselbe `entryID` trägt.
func epgStoreOwnerExists(_ ownerID: UUID, in context: ModelContext) throws -> Bool {
    let playlistExists = try context.fetchCount(
        FetchDescriptor<Source>(predicate: #Predicate { $0.id == ownerID })
    ) > 0
    if playlistExists { return true }
    let rows = try context.fetch(
        FetchDescriptor<EPGSourceChange>(predicate: #Predicate { $0.entryID == ownerID })
    ).map(EPGChangeRow.init)
    guard !rows.isEmpty else { return false }
    guard let entry = EPGSettings.fold(rows).entry(ownerID) else { return false }
    return !entry.isDeleted
}

/// Wirft `ImportError.sourceRemoved`, wenn weder eine `Source` noch eine lebende externe Quelle
/// den Bestand besitzt (gleicher Fehler wie `requireSourceExists`, gleiche Bedeutung).
func requireEPGStoreOwner(_ ownerID: UUID, in context: ModelContext) throws {
    guard try epgStoreOwnerExists(ownerID, in: context) else { throw ImportError.sourceRemoved }
}

extension ChannelCacheRepository {
    /// EPG-Fassung von `requireSourceRow`: gilt für die Programm-Schreibwege und die Versuchs-
    /// und Statuswege externer Quellen. Muss wie jene unter dem Quellen-Tor laufen.
    func requireEPGOwnerRow(_ ownerID: UUID) throws {
        try requireEPGStoreOwner(ownerID, in: modelContext)
    }
}
