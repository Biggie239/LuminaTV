import Foundation
import Testing
@testable import IPTVSync

/// Semantik des Cursor-Speichers (B-743, §4.2) — dieselbe Suite gegen Speicher und Datei.
///
/// **Warum dieselbe Suite zweimal läuft:** Der Cursor ist die gefährlichste Stelle des Entwurfs.
/// Ein Speicher, der „nicht vorhanden" und „nicht lesbar" vermengt, führt entweder zum
/// Endlos-Reset oder zum stillen Überschreiben des echten Stands. Beide Implementierungen müssen
/// deshalb dieselben drei Ausgänge liefern; eine geteilte Prüffolge ist der einzige Weg, das zu
/// belegen, ohne die Erwartungen zweimal zu schreiben.
///
/// Der Schlüsselbund-Speicher fehlt hier bewusst: Das Paket greift nicht auf den Schlüsselbund zu
/// (B-705). Er läuft durch dieselbe Prüffolge in `Apple/HostedTests`.
@Suite struct ResetSignalCursorStoreTests {
    private let basis = Date(timeIntervalSince1970: 500_000)

    private func temporaereDatei() -> URL {
        URL.temporaryDirectory
            .appending(path: "b743-cursor-\(UUID().uuidString)", directoryHint: .isDirectory)
            .appending(path: FileResetSignalCursorStore.fileName)
    }

    // --- Speicher-Implementierung ---

    @Test func memoryStoreStartsEmpty() {
        #expect(MemoryResetSignalCursorStore().load() == nil)
    }

    @Test func memoryStoreRoundTrips() {
        let store = MemoryResetSignalCursorStore()
        store.save(ResetSignalCursor(executedNumber: 4, baselineDate: basis))
        #expect(store.load()?.executedNumber == 4)
        #expect(store.load()?.baselineDate == basis)
    }

    // --- Datei-Implementierung ---

    /// **Fehlt heißt frisch, nicht Fehler.** Ein Gerät ohne Cursor führt nichts aus.
    @Test func fileStoreReportsMissingAsNil() throws {
        let store = FileResetSignalCursorStore(fileURL: temporaereDatei(), installID: "A")
        #expect(try store.load() == nil)
    }

    /// Zwei Instanzen auf derselben Datei — der Beleg, dass wirklich die Platte gelesen wird und
    /// nicht ein Zustand im Arbeitsspeicher.
    @Test func fileStorePersistsAcrossInstances() throws {
        let url = temporaereDatei()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        try FileResetSignalCursorStore(fileURL: url, installID: "A")
            .save(ResetSignalCursor(executedNumber: 11, baselineDate: basis))

        let zweite = FileResetSignalCursorStore(fileURL: url, installID: "A")
        #expect(try zweite.load()?.executedNumber == 11)
        #expect(try zweite.load()?.baselineDate == basis)
    }

    /// **Fremde Installation gilt als frisch.** Ein aus einem Backup auf ein anderes Gerät
    /// gewandeter Cursor gehört diesem Gerät nicht — und ein frisches Gerät holt nichts nach.
    /// Genau so kippt der gefährliche Fehlermodus in den harmlosen.
    @Test func fileStoreIgnoresAForeignInstallation() throws {
        let url = temporaereDatei()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        try FileResetSignalCursorStore(fileURL: url, installID: "A")
            .save(ResetSignalCursor(executedNumber: 11, baselineDate: basis))

        #expect(try FileResetSignalCursorStore(fileURL: url, installID: "B").load() == nil)
    }

    /// **Unlesbar wirft, statt `nil` zu liefern.** Beides zu vermengen wäre der Weg in den
    /// Endlos-Zyklus: Ein unlesbarer Stand sähe aus wie „frisch", das Gerät schriebe beim
    /// nächsten Onboarding eine neue Basislinie, und der echte Stand wäre still überschrieben.
    @Test func fileStoreThrowsOnUnreadableContent() throws {
        let url = temporaereDatei()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try Data("kein JSON".utf8).write(to: url)

        #expect(throws: (any Error).self) {
            try FileResetSignalCursorStore(fileURL: url, installID: "A").load()
        }
    }

    /// Der Speicher stempelt beim Schreiben die eigene Installations-Kennung auf — der Aufrufer
    /// muss sie nicht mitgeben und kann sie deshalb auch nicht falsch mitgeben.
    @Test func fileStoreStampsTheInstallID() throws {
        let url = temporaereDatei()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        try FileResetSignalCursorStore(fileURL: url, installID: "A")
            .save(ResetSignalCursor(executedNumber: 2, baselineDate: basis, installID: "falsch"))

        let roh = try JSONDecoder().decode(ResetSignalCursor.self, from: Data(contentsOf: url))
        #expect(roh.installID == "A")
    }

    /// Marker und Cursor liegen im selben Verzeichnis, aber in **verschiedenen** Dateien.
    /// Wären es dieselben, überschriebe eines das andere.
    @Test func cursorAndMarkerUseDifferentFiles() {
        #expect(FileResetSignalCursorStore.fileName != FileAppResetStateStore.fileName)
    }

    /// tvOS: derselbe Schlüsselbund-Service, aber ein **eigener** Account (§4.2).
    @Test func cursorAndMarkerUseDifferentKeychainAccounts() {
        #expect(
            KeychainResetSignalCursorStore.productionAccount
                != KeychainAppResetStateStore.productionAccount
        )
        #expect(
            KeychainResetSignalCursorStore.productionService
                == KeychainAppResetStateStore.productionService
        )
    }

    /// Der Reset-Service, in dem Marker und Cursor liegen, darf nicht der Credentials-Service
    /// sein — den leert der Reset service-weit in jedem Lauf.
    @Test func theResetServiceIsNotTheCredentialsService() {
        #expect(
            KeychainResetSignalCursorStore.productionService
                != KeychainServiceWideDeletion.productionService
        )
    }
}
