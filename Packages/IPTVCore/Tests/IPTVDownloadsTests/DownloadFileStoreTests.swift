import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Dateiablage am echten Dateisystem in einem Temp-Verzeichnis (B-624-Neuentwurf).
///
/// Im Vorgängerentwurf lag dieses Verhalten verstreut im Transferdienst und war damit für keinen
/// Test erreichbar — genau dort entstanden die Fehler (liegengebliebene Pakete,
/// verlorene Löschfehler, unerreichbare Dateien).
@Suite struct DownloadFileStoreTests {

    private func makeStore() throws -> (DownloadFileStore, URL) {
        let root = try makeTemporaryDirectory()
        return (DownloadFileStore(root: root), root)
    }

    private func makeTempFile(_ contents: Data, in root: URL) throws -> URL {
        let url = root.appending(path: "incoming-\(UUID().uuidString)")
        try contents.write(to: url)
        return url
    }

    private func media(_ byteCount: Int) -> Data {
        // Kein erkennbarer Textkopf — genau das, was ein Medium ausmacht.
        Data((0..<byteCount).map { UInt8($0 % 251) })
    }

    private func name(_ attemptID: UUID, _ containerExtension: String? = "mp4") -> String {
        DownloadFileName(attemptID: attemptID, containerExtension: containerExtension).value
    }

    // MARK: - Übernehmen und ablegen

    /// **B-652, der Fund vom Gerät.** Am iPhone liegt die Ablage unter „Application Support" — ein
    /// Pfad mit Leerzeichen. Alle bisherigen Tests liefen unter `NSTemporaryDirectory()`, wo kein
    /// einziges Zeichen kodiert werden muss; deshalb ist diese Klasse hier nie aufgefallen, obwohl
    /// die Ablage am Gerät **jeden** fertigen Download verlor.
    ///
    /// Der Test bildet genau diese Bedingung nach und sonst nichts.
    @Test func aStagedFileIsPromotedEvenWhenTheRootPathNeedsPercentEncoding() throws {
        let root = try makeTemporaryDirectory()
            .appending(path: "Application Support", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = DownloadFileStore(root: root)
        let attempt = UUID()
        try store.stage(from: try makeTempFile(media(2_000), in: root), attemptID: attempt)

        #expect(store.stagedFileExists(attemptID: attempt))
        let size = try store.promote(
            attemptID: attempt, to: name(attempt), expectedByteCount: 2_000
        )

        #expect(size == 2_000)
        #expect(store.storedFileExists(relativeFilePath: name(attempt)))
    }

    @Test func aStagedFileIsPromotedAndMeasuredFromDisk() throws {
        let (store, root) = try makeStore()
        let attempt = UUID()
        try store.stage(from: try makeTempFile(media(2_000), in: root), attemptID: attempt)
        #expect(store.stagedFileExists(attemptID: attempt))

        let size = try store.promote(
            attemptID: attempt, to: name(attempt), expectedByteCount: 2_000
        )

        #expect(size == 2_000)
        #expect(store.storedFileExists(relativeFilePath: name(attempt)))
        // Die Zwischenablage ist verbraucht, nicht kopiert.
        #expect(store.stagedFileExists(attemptID: attempt) == false)
    }

    @Test func promotingWithoutAnyFileFailsAsInterrupted() throws {
        let (store, _) = try makeStore()
        let attempt = UUID()
        #expect(throws: DownloadFileStoreError(reason: .transferInterrupted)) {
            _ = try store.promote(attemptID: attempt, to: name(attempt), expectedByteCount: nil)
        }
    }

    @Test func promotingAgainAfterASuccessfulMoveIsIdempotent() throws {
        // Absturz zwischen dem Verschieben und dem Vermerk: Beim nächsten Anlauf ist die
        // Zwischenablage weg und die Enddatei schon da. Das ist Erfolg, kein Abriss.
        let (store, root) = try makeStore()
        let attempt = UUID()
        try store.stage(from: try makeTempFile(media(2_000), in: root), attemptID: attempt)
        _ = try store.promote(attemptID: attempt, to: name(attempt), expectedByteCount: 2_000)

        let again = try store.promote(attemptID: attempt, to: name(attempt), expectedByteCount: 2_000)

        #expect(again == 2_000)
        #expect(store.storedFileExists(relativeFilePath: name(attempt)))
    }

    @Test func aFileNameThatEscapesTheDirectoryIsRefused() throws {
        // Zweite Verteidigungslinie hinter der Namensableitung.
        let (store, root) = try makeStore()
        let attempt = UUID()
        try store.stage(from: try makeTempFile(media(100), in: root), attemptID: attempt)

        #expect(throws: DownloadFileStoreError(reason: .storageUnavailable)) {
            _ = try store.promote(attemptID: attempt, to: "../entwischt.mp4", expectedByteCount: nil)
        }
    }

    // MARK: - Der Name gehört dem Versuch

    @Test func twoAttemptsNeverCompeteForTheSameDestination() throws {
        // Derselbe Anbieter-Dateiname für zwei verschiedene Filme ist Alltag. Früher hätte die
        // zweite Endablage die erste Datei überschrieben, und beide Zeilen zeigten danach auf
        // dieselben Bytes.
        let (store, root) = try makeStore()
        let first = UUID()
        let second = UUID()
        #expect(name(first) != name(second))

        try store.stage(from: try makeTempFile(media(1_000), in: root), attemptID: first)
        _ = try store.promote(attemptID: first, to: name(first), expectedByteCount: 1_000)
        try store.stage(from: try makeTempFile(media(2_000), in: root), attemptID: second)
        _ = try store.promote(attemptID: second, to: name(second), expectedByteCount: 2_000)

        // Die Datei des ersten ist unangetastet.
        #expect(store.storedByteCount(relativeFilePath: name(first)) == 1_000)
        #expect(store.storedByteCount(relativeFilePath: name(second)) == 2_000)
    }

    @Test func aDestinationBelongingToAnotherAttemptIsRefused() throws {
        // Der Kern der Zusage: Ein verspäteter Versuch kann die fertige Datei eines anderen
        // physisch nicht erreichen.
        let (store, root) = try makeStore()
        let owner = UUID()
        let latecomer = UUID()
        try store.stage(from: try makeTempFile(media(1_000), in: root), attemptID: owner)
        _ = try store.promote(attemptID: owner, to: name(owner), expectedByteCount: 1_000)
        try store.stage(from: try makeTempFile(media(2_000), in: root), attemptID: latecomer)

        #expect(throws: DownloadFileStoreError(reason: .storageUnavailable)) {
            _ = try store.promote(attemptID: latecomer, to: name(owner), expectedByteCount: 2_000)
        }
        #expect(store.storedByteCount(relativeFilePath: name(owner)) == 1_000)
    }

    @Test func theExtensionSurvivesButNothingElseDoes() throws {
        let attempt = UUID()
        // Die Endung entscheidet später, welche Engine den Film öffnet — sie bleibt erhalten.
        #expect(name(attempt, "MKV") == "\(attempt.uuidString).mkv")
        // Ein Punkt oder Schrägstrich darin wäre ein Weg aus der Ablage heraus.
        #expect(name(attempt, "../evil") == "\(attempt.uuidString).evil")
        #expect(name(attempt, nil) == attempt.uuidString)
        #expect(DownloadFileName.belongs(name(attempt), to: attempt))
        #expect(DownloadFileName.belongs(name(attempt), to: UUID()) == false)
        #expect(DownloadFileName.belongs("\(attempt.uuidString)/../x", to: attempt) == false)
    }

    @Test func anEmptyFileIsRejected() throws {
        let (store, root) = try makeStore()
        let attempt = UUID()
        try store.stage(from: try makeTempFile(Data(), in: root), attemptID: attempt)

        #expect(throws: DownloadFileStoreError(reason: .notMedia)) {
            _ = try store.promote(attemptID: attempt, to: name(attempt), expectedByteCount: nil)
        }
    }

    @Test func aSizeMismatchAgainstTheAnnouncementIsRejected() throws {
        let (store, root) = try makeStore()
        let attempt = UUID()
        try store.stage(from: try makeTempFile(media(500), in: root), attemptID: attempt)

        #expect(throws: DownloadFileStoreError(reason: .transferFailed)) {
            _ = try store.promote(attemptID: attempt, to: name(attempt), expectedByteCount: 2_000)
        }
    }

    @Test func withoutAnAnnouncementAnySizeAboveZeroPasses() throws {
        let (store, root) = try makeStore()
        let attempt = UUID()
        try store.stage(from: try makeTempFile(media(7), in: root), attemptID: attempt)

        let size = try store.promote(attemptID: attempt, to: name(attempt), expectedByteCount: nil)
        #expect(size == 7)
    }

    // MARK: - Entfernen

    @Test func removingWhatIsNotThereIsNotAFailure() throws {
        let (store, _) = try makeStore()
        // Der häufigste Grund für eine ungültige Zeile ist die fehlende Datei selbst — das als
        // Fehlschlag zu melden hieße, den Nutzer zum Aufräumen von nichts aufzufordern.
        try store.removeStagedFile(attemptID: UUID())
        try store.removeStoredFile(relativeFilePath: "gibtsnicht.mp4")
    }

    @Test func removingClearsTheFile() throws {
        let (store, root) = try makeStore()
        let attempt = UUID()
        try store.stage(from: try makeTempFile(media(100), in: root), attemptID: attempt)
        _ = try store.promote(attemptID: attempt, to: name(attempt), expectedByteCount: 100)

        try store.removeStoredFile(relativeFilePath: name(attempt))
        #expect(store.storedFileExists(relativeFilePath: name(attempt)) == false)
    }

    // MARK: - Backup-Ausschluss

    private func isExcludedFromBackup(_ url: URL) throws -> Bool {
        // Frische URL: Eine bereits benutzte merkt sich ihre gelesenen Werte, und der Test fragt
        // gerade danach, was auf der PLATTE steht.
        let fresh = URL(filePath: url.path())
        return try fresh.resourceValues(forKeys: [.isExcludedFromBackupKey])
            .isExcludedFromBackup ?? false
    }

    @Test func theDirectoriesAreExcludedFromBackup() throws {
        let (store, root) = try makeStore()
        try store.stage(from: try makeTempFile(media(100), in: root), attemptID: UUID())

        #expect(try isExcludedFromBackup(root.appending(path: "Staging", directoryHint: .isDirectory)))
        #expect(try isExcludedFromBackup(root.appending(path: "Files", directoryHint: .isDirectory)))
    }

    @Test func aLostBackupExclusionIsRestored() throws {
        // Der Zustand nach einem Abbruch zwischen Anlegen und Markieren — oder nach einem einmal
        // fehlgeschlagenen Setzen. Ohne erneute Prüfung liefe ab hier jeder Film ins Backup.
        let (store, root) = try makeStore()
        try store.stage(from: try makeTempFile(media(100), in: root), attemptID: UUID())

        var files = root.appending(path: "Files", directoryHint: .isDirectory)
        var cleared = URLResourceValues()
        cleared.isExcludedFromBackup = false
        try files.setResourceValues(cleared)
        #expect(try isExcludedFromBackup(files) == false)

        try store.stage(from: try makeTempFile(media(100), in: root), attemptID: UUID())

        #expect(try isExcludedFromBackup(files))
    }

    // MARK: - Kehraus

    @Test func theSweepKeepsOnlyWhatStillBelongsToARow() throws {
        // Die Heilung für jedes Absturzfenster zwischen einem Übergang und seiner Löschung —
        // und der Grund, warum dieser Entwurf keinen „Löschen fehlgeschlagen"-Zustand braucht.
        let (store, root) = try makeStore()
        let living = UUID()
        let orphan = UUID()
        try store.stage(from: try makeTempFile(media(100), in: root), attemptID: living)
        try store.stage(from: try makeTempFile(media(100), in: root), attemptID: orphan)

        let kept = UUID()
        try store.stage(from: try makeTempFile(media(100), in: root), attemptID: kept)
        _ = try store.promote(attemptID: kept, to: name(kept), expectedByteCount: 100)
        let dropped = UUID()
        try store.stage(from: try makeTempFile(media(100), in: root), attemptID: dropped)
        _ = try store.promote(attemptID: dropped, to: name(dropped), expectedByteCount: 100)

        try store.sweep(keepingStagedAttempts: [living], storedFileNames: [name(kept)])

        #expect(store.stagedFileExists(attemptID: living))
        #expect(store.stagedFileExists(attemptID: orphan) == false)
        #expect(store.storedFileExists(relativeFilePath: name(kept)))
        #expect(store.storedFileExists(relativeFilePath: name(dropped)) == false)
    }

    @Test func theSweepSurvivesAnEmptyStore() throws {
        let (store, _) = try makeStore()
        try store.sweep(keepingStagedAttempts: [], storedFileNames: [])
    }
}
