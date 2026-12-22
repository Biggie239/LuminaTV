import Foundation
import IPTVModels
import OSLog
import Synchronization

public protocol DownloadRetryTraceStoring: Sendable {
    func load() throws -> DownloadRetryTraceArchive
    func save(_ archive: DownloadRetryTraceArchive) throws
}

/// Kleine JSON-Ablage für die letzten drei Wiederholungsversuche. Der Ordner wird vom Backup
/// ausgeschlossen; ein App-Reset entfernt ihn zusammen mit der Download-Wurzel.
public struct FileDownloadRetryTraceStore: DownloadRetryTraceStoring, Sendable {
    public static let directoryName = "RetryDiagnostics"
    public static let fileName = "retry-traces.json"

    public let fileURL: URL
    private var fileManager: FileManager { .default }

    public init(fileURL: URL) {
        self.fileURL = fileURL
    }

    public static func fileURL(in downloadsRoot: URL) -> URL {
        downloadsRoot
            .appending(path: directoryName, directoryHint: .isDirectory)
            .appending(path: fileName)
    }

    public func load() throws -> DownloadRetryTraceArchive {
        let path = fileURL.path(percentEncoded: false)
        guard fileManager.fileExists(atPath: path) else { return DownloadRetryTraceArchive() }
        let data = try Data(contentsOf: fileURL)
        let archive = try JSONDecoder().decode(DownloadRetryTraceArchive.self, from: data)
        guard archive.version == DownloadRetryTraceArchive.currentVersion else {
            return DownloadRetryTraceArchive()
        }
        return archive
    }

    public func save(_ archive: DownloadRetryTraceArchive) throws {
        let directory = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try excludeFromBackup(directory)
        let data = try JSONEncoder().encode(archive)
        try data.write(to: fileURL, options: .atomic)
    }

    private func excludeFromBackup(_ directory: URL) throws {
        let current = try? directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        guard current?.isExcludedFromBackup != true else { return }
        var mutable = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try mutable.setResourceValues(values)
    }
}

public final class MemoryDownloadRetryTraceStore: DownloadRetryTraceStoring, Sendable {
    private let archive = Mutex(DownloadRetryTraceArchive())

    public init() {}

    public func load() -> DownloadRetryTraceArchive {
        archive.withLock { $0 }
    }

    public func save(_ value: DownloadRetryTraceArchive) {
        archive.withLock { $0 = value }
    }
}

/// Serialisiert die kurze Spur und behandelt die Ablage ausdrücklich als Best-effort-Diagnose:
/// Ein Schreibfehler darf einen echten Download weder ablehnen noch verzögern.
public actor DownloadRetryDiagnostics {
    private let store: any DownloadRetryTraceStoring
    private let now: @Sendable () -> Date
    private var archive: DownloadRetryTraceArchive
    private var activeTraceIDsByRow: [UUID: UUID]
    private var hasReplayedPersistedTraces = false

    public init(
        store: any DownloadRetryTraceStoring,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.now = now
        let loaded = (try? store.load()) ?? DownloadRetryTraceArchive()
        archive = loaded
        var activeTraceIDs: [UUID: UUID] = [:]
        for trace in loaded.traces where Self.isOpen(trace.events.last?.kind) {
            activeTraceIDs[trace.rowID] = trace.traceID
        }
        activeTraceIDsByRow = activeTraceIDs
    }

    @discardableResult
    public func begin(
        rowID: UUID,
        status: DownloadStatus,
        failureReason: DownloadFailureReason?,
        traceID: UUID = UUID()
    ) -> UUID {
        archive.begin(
            traceID: traceID,
            rowID: rowID,
            status: status,
            failureReason: failureReason,
            startedAt: now()
        )
        activeTraceIDsByRow[rowID] = traceID
        persist()
        if let event = archive.traces.last(where: { $0.traceID == traceID })?.events.first {
            log(event: event, rowID: rowID, replayed: false)
        }
        return traceID
    }

    public func activate(traceID: UUID, rowID: UUID) {
        guard archive.traces.contains(where: {
            $0.traceID == traceID && $0.rowID == rowID
        }) else { return }
        activeTraceIDsByRow[rowID] = traceID
    }

    public func record(
        traceID: UUID,
        kind: DownloadRetryTraceEventKind,
        elapsedMilliseconds: Int? = nil,
        attemptID: UUID? = nil,
        status: DownloadStatus? = nil,
        failureReason: DownloadFailureReason? = nil
    ) {
        guard let trace = archive.traces.first(where: { $0.traceID == traceID }) else { return }
        let elapsed = elapsedMilliseconds ?? max(
            0, Int(now().timeIntervalSince(trace.startedAt) * 1_000)
        )
        archive.record(DownloadRetryTraceEvent(
            traceID: traceID,
            kind: kind,
            elapsedMilliseconds: elapsed,
            attemptID: attemptID,
            status: status,
            failureReason: failureReason
        ))
        persist()
        if let updatedTrace = archive.traces.first(where: { $0.traceID == traceID }),
           let event = updatedTrace.events.first(where: { candidate in
               candidate.kind == kind && candidate.attemptID == attemptID
           }) {
            log(event: event, rowID: updatedTrace.rowID, replayed: false)
            if Self.isOpen(kind) == false {
                activeTraceIDsByRow[updatedTrace.rowID] = nil
            }
        }
    }

    func recordApplied(_ event: DownloadEvent, result: DownloadApplyResult, rowID: UUID) {
        guard result.accepted, let traceID = activeTraceIDsByRow[rowID],
              let snapshot = result.snapshot else { return }
        let attemptID: UUID? = if case let .claimed(claimed) = event {
            claimed
        } else {
            event.attemptID ?? snapshot.currentAttemptID
        }
        let kind: DownloadRetryTraceEventKind?
        switch event {
        case .userRequestedRetry:
            kind = .retryAccepted
        case .claimed:
            kind = .attemptClaimed
        case .taskStarted:
            kind = .attemptStarted
        default:
            switch snapshot.status {
            case .completed, .failed, .cancelled, .interrupted, .suspended:
                kind = .attemptEnded
            case .queued, .preparing, .downloading, .finishing, .preempting,
                 .cancelling, .removing:
                kind = nil
            }
        }
        guard let kind else { return }
        record(
            traceID: traceID,
            kind: kind,
            attemptID: attemptID,
            status: snapshot.status,
            failureReason: snapshot.failureReason
        )
    }

    func recordClaimed(_ snapshot: DownloadSnapshot) {
        guard let traceID = activeTraceIDsByRow[snapshot.id],
              let attemptID = snapshot.currentAttemptID else { return }
        record(
            traceID: traceID,
            kind: .attemptClaimed,
            attemptID: attemptID,
            status: snapshot.status,
            failureReason: snapshot.failureReason
        )
    }

    public func snapshot() -> DownloadRetryTraceArchive {
        archive
    }

    private static func isOpen(_ kind: DownloadRetryTraceEventKind?) -> Bool {
        switch kind {
        case .buttonTapped, .promptPrepared, .promptConfirmed,
             .coordinatorReturned(.done), .retryAccepted, .attemptClaimed,
             .attemptStarted:
            true
        case .none, .seedUnavailable, .promptDismissed,
             .coordinatorReturned(.notApplicable),
             .coordinatorReturned(.rejectedPlaybackActive), .attemptEnded:
            false
        }
    }

    /// Schreibt die kleine gerätelokale Historie beim Pipeline-Start in denselben Downloads-Kanal.
    /// Einmal je Actor genügt; sonst würde jeder Pipeline-Neuanlauf dieselben Belege vervielfachen.
    public func replayPersistedTraces() {
        guard !hasReplayedPersistedTraces else { return }
        hasReplayedPersistedTraces = true
        for trace in archive.traces {
            for event in trace.events {
                log(event: event, rowID: trace.rowID, replayed: true)
            }
        }
    }

    private func persist() {
        try? store.save(archive)
    }

    private func log(event: DownloadRetryTraceEvent, rowID: UUID, replayed: Bool) {
        let attemptID = event.attemptID?.uuidString ?? "none"
        let status = event.status?.rawValue ?? "none"
        let reason = event.failureReason?.rawValue ?? "none"
        downloadDiagnosticsLogger.info(
            """
            dl-retryTrace trace=\(event.traceID.uuidString, privacy: .public) \
            row=\(rowID.uuidString, privacy: .public) \
            phase=\(event.kind.diagnosticToken, privacy: .public) \
            elapsedMs=\(event.elapsedMilliseconds, privacy: .public) \
            attempt=\(attemptID, privacy: .public) \
            status=\(status, privacy: .public) \
            reason=\(reason, privacy: .public) \
            replayed=\(replayed, privacy: .public)
            """
        )
    }
}
