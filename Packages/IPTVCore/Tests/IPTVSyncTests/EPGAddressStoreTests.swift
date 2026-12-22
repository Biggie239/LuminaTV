import Foundation
import Testing
@testable import IPTVSync

/// B-905 PR 1: Namensschema, Aufzählung, Präfix-Löschung (Plan §3.3) und Adressprüfung (§8 Nr. 1, 2).
@Suite struct EPGAddressStoreTests {
    private func make(appleTV: Bool = false) -> (EPGAddressStore, MemoryEPGAddressAccounts) {
        let backend = MemoryEPGAddressAccounts()
        return (EPGAddressStore(backend: backend, allowsLocalOverwrite: appleTV), backend)
    }

    @Test func accountNameFollowsTheScheme() {
        let entry = UUID(), version = UUID()
        #expect(EPGAddressAccount.version(entryID: entry, version: version)
            == "epg.\(entry.uuidString).\(version.uuidString)")
        let parsed = EPGAddressAccount.parseVersion(EPGAddressAccount.version(entryID: entry, version: version))
        #expect(parsed?.entryID == entry && parsed?.version == version)
        #expect(EPGAddressAccount.parseVersion("epg.kaputt") == nil)
        #expect(EPGAddressAccount.parseVersion(EPGAddressAccount.pending(entryID: entry, version: version)) == nil)
        #expect(EPGAddressAccount.parsePending(EPGAddressAccount.version(entryID: entry, version: version)) == nil)
    }

    @Test func saveAlwaysCreatesANewVersionAndNeverOverwrites() throws {
        let (store, _) = make()
        let entry = UUID()
        let first = try store.save(entryID: entry, address: "http://a.test/1")
        let second = try store.save(entryID: entry, address: "http://a.test/2")
        #expect(first != second)
        #expect(try store.load(entryID: entry, version: first) == "http://a.test/1")
        #expect(try store.versions(entryID: entry).count == 2)
        #expect(throws: EPGAddressStoreError.versionExists) {
            try store.save(entryID: entry, address: "http://a.test/3", version: first)
        }
        #expect(try store.load(entryID: entry, version: first) == "http://a.test/1")
    }

    @Test func creatingOnAnExistingAccountFailsAndLeavesTheContentUntouched() throws {
        let (store, backend) = make()
        let entry = UUID(), version = UUID()
        try store.save(entryID: entry, address: "http://a.test/original", version: version)
        let before = backend.snapshot()
        #expect(throws: EPGAddressStoreError.versionExists) {
            try store.save(entryID: entry, address: "http://a.test/anders", version: version)
        }
        #expect(backend.snapshot() == before)
        #expect(try store.load(entryID: entry, version: version) == "http://a.test/original")
    }

    @Test func creatingDoesNotDependOnAReadBeforehand() throws {
        // Ein Lesefehler darf weder ein Überschreiben zulassen noch das Anlegen verhindern.
        let (store, backend) = make()
        let entry = UUID(), version = UUID()
        backend.setFailReads(true)
        try store.save(entryID: entry, address: "http://a.test/neu", version: version)
        #expect(throws: EPGAddressStoreError.versionExists) {
            try store.save(entryID: entry, address: "http://a.test/zweit", version: version)
        }
        backend.setFailReads(false)
        #expect(try store.load(entryID: entry, version: version) == "http://a.test/neu")
    }

    @Test func deleteAllLeavesOtherSourcesAndForeignAccounts() throws {
        let (store, backend) = make()
        let gone = UUID(), kept = UUID()
        let foreign = UUID().uuidString
        backend.inject(account: foreign, data: Data("secret".utf8))
        backend.inject(account: "tmdb-key", data: Data("k".utf8))
        let keptVersion = try store.save(entryID: kept, address: "http://k.test/x")
        try store.save(entryID: gone, address: "http://g.test/1")
        try store.save(entryID: gone, address: "http://g.test/2")
        try store.markPending(entryID: gone, version: UUID())
        try store.deleteAll(entryID: gone)
        #expect(try store.versions(entryID: gone).isEmpty)
        #expect(try store.versions(entryID: kept) == [keptVersion])
        #expect(try backend.read(account: foreign) == Data("secret".utf8))
        #expect(try backend.read(account: "tmdb-key") == Data("k".utf8))
        // Der Vermerk einer Quelle gehört nicht zur Präfix-Löschung der Fassungen.
        #expect(try store.pendingWrites().count == 1)
    }

    @Test func purgeRemovesOnlyTheNamedSourcesInOneEnumeration() throws {
        let (store, backend) = make()
        let deleted = UUID(), alive = UUID(), unknown = UUID()
        try store.save(entryID: deleted, address: "http://d.test/1")
        try store.save(entryID: deleted, address: "http://d.test/2")
        try store.save(entryID: alive, address: "http://a.test/1")
        try store.save(entryID: unknown, address: "http://u.test/1")
        backend.inject(account: "frei", data: Data())
        #expect(try store.purgeVersions(ofEntries: [deleted]) == 2)
        #expect(try store.versions(entryID: deleted).isEmpty)
        #expect(try store.versions(entryID: alive).count == 1)
        #expect(try store.versions(entryID: unknown).count == 1)
        #expect(try store.purgeVersions(ofEntries: []) == 0)
    }

    @Test func overwritingALocalVersionIsOnlyForAppleTV() throws {
        let (phone, phoneBackend) = make()
        let (tv, tvBackend) = make(appleTV: true)
        let entry = UUID()
        let version = try phone.save(entryID: entry, address: "http://a.test/1")
        #expect(throws: EPGAddressStoreError.localOverwriteNotAllowed) {
            try phone.saveLocal(entryID: entry, version: version, address: "http://a.test/2")
        }
        #expect(try phone.load(entryID: entry, version: version) == "http://a.test/1")
        try tv.saveLocal(entryID: entry, version: version, address: "http://a.test/2")
        #expect(try tv.load(entryID: entry, version: version) == "http://a.test/2")
        // Lokal geschrieben: nichts davon würde den Schlüsselbund verlassen.
        #expect(tvBackend.syncableAccounts().isEmpty)
        #expect(phoneBackend.syncableAccounts().count == 1)
    }

    @Test(arguments: [
        ("http://example.test/guide.xml", true),
        ("https://example.test/guide.xml", true),
        ("  https://example.test/g.xml  ", true),
        ("https://user:pass@example.test/g.xml", true),
        ("https://example.test/g.xml?token=abc&u=1", true),
        ("https://example.test/user/pass/g.xml", true),
        ("HTTPS://EXAMPLE.TEST/x", true),
        ("file:///etc/hosts", false),
        ("ftp://example.test/x.xml", false),
        ("data:text/plain,hi", false),
        ("javascript:alert(1)", false),
        ("//example.test/x.xml", false),
        ("/pfad/x.xml", false),
        ("guide.xml", false),
        ("http://", false),
        ("https:///x.xml", false),
        ("", false),
        ("   ", false)
    ])
    func feedAddressTable(_ raw: String, _ valid: Bool) {
        #expect((EPGFeedAddress.validated(raw) != nil) == valid)
        // Der Import nutzt dieselbe Prüfung.
        #expect((M3UEPGAddressResolution.validHTTPURL(raw) != nil) == valid)
    }

    @Test func nilIsNotAValidAddress() {
        #expect(EPGFeedAddress.validated(nil) == nil)
    }
}
