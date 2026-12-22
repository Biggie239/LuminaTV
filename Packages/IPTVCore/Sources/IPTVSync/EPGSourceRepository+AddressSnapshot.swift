import Foundation
import SwiftData
import IPTVModels

extension EPGSourceRepository {
    /// **Welche Adressen dieses Gerät hat** (B-905 PR 6a, Plan §24.3/§24.15 A-7) — nur Rohfakten, damit die Liste
    /// „TV-Programm“ „Adresse fehlt auf diesem Gerät“ belegen kann. **Die Adresse verlässt diese Funktion nie:** Der
    /// Schnappschuss trägt Fassungskennungen und je Altfeld ein Ja oder Nein.
    ///
    /// Gelesen wird über einen frischen Kontext. Ein Schlüsselbund, der sich nicht lesen lässt, ist **nie „fehlt“**:
    /// Die Quelle landet in `unreadableEntries`, das Altfeld bekommt keinen Eintrag — beides heißt „unbekannt“.
    /// Das Altfeld liest `peek` (nebenwirkungsfrei, `EPGLegacyAdoption.legacyAddress`); der Befund trägt die
    /// Zugangsdatenreferenz, zu der gelesen wurde (A-7).
    ///
    /// Nur Lesen: kein Tor, keine Änderungszeile, kein Konto wird angelegt oder gelöscht.
    public func addressSnapshot(credentials: any CredentialStoring) throws -> EPGSourceAddressSnapshot {
        let context = ModelContext(modelContainer)
        let sources = try context.fetch(FetchDescriptor<Source>())
        let rows = try context.fetch(FetchDescriptor<EPGSourceChange>()).map { EPGChangeRow($0) }
        let grouped = Dictionary(grouping: sources, by: \.id)
        let settings = EPGSettings.fold(rows, livePlaylistIDs: Set(grouped.keys))

        var snapshot = EPGSourceAddressSnapshot()
        for entry in settings.liveEntries {
            do {
                snapshot.localVersions[entry.entryID] = Set(try addressStore.versions(entryID: entry.entryID))
            } catch {
                snapshot.unreadableEntries.insert(entry.entryID)
                logQuietFailure(error, "epg-address-snapshot-versions")
            }
        }
        for (playlist, duplicates) in grouped {
            guard let row = SourceRepository.authoritativeRow(in: duplicates), row.kind == .m3uURL,
                  row.epgOverrideSetAt != nil, !settings.adoptedPlaylistIDs.contains(playlist) else { continue }
            do {
                let address = try EPGLegacyAdoption.legacyAddress(credentialRef: row.credentialRef, credentials: credentials)
                snapshot.legacy[playlist] = .init(credentialRef: row.credentialRef, isPresent: address != nil)
            } catch {
                logQuietFailure(error, "epg-address-snapshot-legacy")
            }
        }
        return snapshot
    }
}
