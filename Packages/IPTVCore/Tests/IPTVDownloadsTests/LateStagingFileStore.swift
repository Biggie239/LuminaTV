import Foundation
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

final class LateStagingSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var armedAttemptID: UUID?
    private var onStaged: (@Sendable () -> Void)?
    private var staged = false

    func arm(attemptID: UUID, onStaged: (@Sendable () -> Void)? = nil) {
        lock.withLock {
            armedAttemptID = attemptID
            self.onStaged = onStaged
        }
    }

    var didStage: Bool { lock.withLock { staged } }

    func takeArmed() -> UUID? {
        lock.withLock {
            defer { armedAttemptID = nil }
            return armedAttemptID
        }
    }

    func markStaged() {
        let callback = lock.withLock {
            staged = true
            defer { onStaged = nil }
            return onStaged
        }
        callback?()
    }
}

struct LateStagingFileStore: DownloadFileStoring {
    let base: any DownloadFileStoring
    let signal: LateStagingSignal
    let stagesInvalidMarkup: Bool

    init(
        base: any DownloadFileStoring,
        signal: LateStagingSignal,
        stagesInvalidMarkup: Bool = false
    ) {
        self.base = base
        self.signal = signal
        self.stagesInvalidMarkup = stagesInvalidMarkup
    }

    func stagedFileExists(attemptID: UUID) -> Bool {
        let exists = base.stagedFileExists(attemptID: attemptID)
        stageAfterProbe(attemptID)
        return exists
    }

    private func stageAfterProbe(_ attemptID: UUID) {
        guard signal.takeArmed() == attemptID,
              let incoming = try? Self.makeIncomingFile(invalidMarkup: stagesInvalidMarkup)
        else { return }
        try? base.stage(from: incoming, attemptID: attemptID)
        signal.markStaged()
    }

    private static func makeIncomingFile(invalidMarkup: Bool) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "late-\(UUID().uuidString)")
        let data = invalidMarkup
            ? Data("<!doctype html><html>Fehler</html>".utf8)
            : Data((0..<3_000).map { UInt8($0 % 251) })
        try data.write(to: url)
        return url
    }

    func stage(from temporaryURL: URL, attemptID: UUID) throws {
        try base.stage(from: temporaryURL, attemptID: attemptID)
    }

    func promote(
        attemptID: UUID,
        to relativeFilePath: String,
        expectedByteCount: Int64?
    ) throws -> Int64 {
        try base.promote(
            attemptID: attemptID,
            to: relativeFilePath,
            expectedByteCount: expectedByteCount
        )
    }

    func storedFileExists(relativeFilePath: String) -> Bool {
        base.storedFileExists(relativeFilePath: relativeFilePath)
    }

    func storedFileURL(relativeFilePath: String) -> URL? {
        base.storedFileURL(relativeFilePath: relativeFilePath)
    }

    func storedByteCount(relativeFilePath: String) -> Int64 {
        base.storedByteCount(relativeFilePath: relativeFilePath)
    }

    func removeStagedFile(attemptID: UUID) throws {
        try base.removeStagedFile(attemptID: attemptID)
    }

    func removeStoredFile(relativeFilePath: String) throws {
        try base.removeStoredFile(relativeFilePath: relativeFilePath)
    }

    func sweep(keepingStagedAttempts: Set<UUID>, storedFileNames: Set<String>) throws {
        try base.sweep(
            keepingStagedAttempts: keepingStagedAttempts,
            storedFileNames: storedFileNames
        )
    }
}
