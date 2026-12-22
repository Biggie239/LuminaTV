import Foundation
import SwiftData
import IPTVModels

/// **Neue Adressfassungen entstehen nur hier** (B-905, Plan §3.3, R3-2) — aus `EPGSourceRepository`
/// herausgelöst (Dateigröße), ohne Verhaltensänderung für den Fall einer Fassung.
extension EPGSourceRepository {
    /// **Der eine Weg, auf dem eine neue Adressfassung entsteht** (create, setAddress, Übernahme):
    /// Vermerk setzen → Fassung schreiben → Zeilen einfügen → Vermerk löschen. Scheitert das Einfügen,
    /// wird genau diese Fassung gelöscht; gelingt das nicht, bleibt der Vermerk für `recoverPendingWrites`.
    func insertWithNewAddressVersion(
        entryID: UUID,
        address: String,
        makeRows: (UUID) -> [EPGChangeRow]
    ) throws {
        try insertWithNewAddressVersions(entryID: entryID, addresses: [address]) { makeRows($0[0]) }
    }

    /// **Dieselbe Mechanik für mehrere Fassungen in einem Speichervorgang** (B-905 PR 4): Die Übernahme
    /// mit „Adresse ändern" als erster Handlung braucht zwei — den Ausgangswert aus der Nutzlast
    /// (Zähler 0) und die Eingabe (Zähler 1). Jede Fassung bekommt ihren eigenen Vermerk. Scheitert
    /// irgendein Schritt, werden **genau die Fassungen dieses Aufrufs** gelöscht, nie eine fremde;
    /// gelingt das Löschen einer nicht, bleibt ihr Vermerk für `recoverPendingWrites`. `addresses` darf
    /// leer sein (dann nur Zeilen, etwa Übernahme mit Löschen).
    func insertWithNewAddressVersions(
        entryID: UUID,
        addresses: [String],
        makeRows: ([UUID]) -> [EPGChangeRow]
    ) throws {
        let versions = addresses.map { _ in UUID() }
        // Prozessweit gemeldet (Plan §23.2 Lücke 1): Auch eine andere Instanz fasst diese Fassungen nicht an.
        EPGInFlightVersions.insert(versions)
        defer { EPGInFlightVersions.remove(versions) }
        var written: [UUID] = []
        for (version, address) in zip(versions, addresses) {
            do {
                try addressStore.markPending(entryID: entryID, version: version)
            } catch {
                rollBack(entryID: entryID, versions: written)
                throw error
            }
            do {
                try addressStore.save(entryID: entryID, address: address, version: version)
                written.append(version)
            } catch {
                // Den Vermerk nur löschen, wenn feststeht, dass es **unsere** Fassung nicht (mehr) gibt:
                // Ein Reset-Abbruch, dessen Entfernen scheiterte, hinterlässt sie womöglich. Eine schon
                // vorhandene Fassung gleicher Kennung ist nicht unsere — dann kein Löschen, nur der Vermerk.
                if error as? EPGAddressStoreError == .versionExists
                    || addressStore.versionState(entryID: entryID, version: version) == .absent {
                    clearPendingQuietly(entryID: entryID, version: version)
                }
                rollBack(entryID: entryID, versions: written)
                throw error
            }
        }
        do {
            try beforeRowInsert?()
            try insert(makeRows(versions))
        } catch {
            rollBack(entryID: entryID, versions: written)
            throw error
        }
        for version in versions { clearPendingQuietly(entryID: entryID, version: version) }
    }

    /// Löscht genau diese Fassungen samt Vermerk; ein Fehlschlag lässt den Vermerk stehen.
    private func rollBack(entryID: UUID, versions: [UUID]) {
        for version in versions {
            do {
                try addressStore.delete(entryID: entryID, version: version)
                clearPendingQuietly(entryID: entryID, version: version)
            } catch {
                logQuietFailure(error, "epg-address-rollback")
            }
        }
    }
}
