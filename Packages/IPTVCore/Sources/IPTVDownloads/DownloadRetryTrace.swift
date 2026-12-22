import Foundation
import IPTVModels

/// Die geschlossene Diagnose eines einzelnen, ausdrücklich angeforderten Wiederholungsversuchs.
///
/// Freie Zeichenketten sind absichtlich unmöglich: Titel, Stream-Kennungen, Adressen und rohe
/// Fehler dürfen diesen gerätelokalen Beleg nie erreichen (ADR 0002).
public enum DownloadRetryPromptKind: String, Codable, Sendable, Equatable {
    case start
    case askForCellular
}

public enum DownloadRetryCoordinatorOutcome: String, Codable, Sendable, Equatable {
    case done
    case notApplicable
    case rejectedPlaybackActive
}

public enum DownloadRetryTraceEventKind: Codable, Sendable, Equatable {
    case buttonTapped
    case seedUnavailable
    case promptPrepared(DownloadRetryPromptKind)
    case promptConfirmed
    case promptDismissed
    case coordinatorReturned(DownloadRetryCoordinatorOutcome)
    case retryAccepted
    case attemptClaimed
    case attemptStarted
    case attemptEnded

    var diagnosticToken: String {
        switch self {
        case .buttonTapped: "buttonTapped"
        case .seedUnavailable: "seedUnavailable"
        case let .promptPrepared(kind): "promptPrepared:" + kind.rawValue
        case .promptConfirmed: "promptConfirmed"
        case .promptDismissed: "promptDismissed"
        case let .coordinatorReturned(outcome): "coordinatorReturned:" + outcome.rawValue
        case .retryAccepted: "retryAccepted"
        case .attemptClaimed: "attemptClaimed"
        case .attemptStarted: "attemptStarted"
        case .attemptEnded: "attemptEnded"
        }
    }

    fileprivate func replaces(_ other: Self, attemptID: UUID?, otherAttemptID: UUID?) -> Bool {
        switch (self, other) {
        case (.buttonTapped, .buttonTapped),
             (.seedUnavailable, .seedUnavailable),
             (.promptPrepared, .promptPrepared),
             (.promptConfirmed, .promptConfirmed),
             (.promptDismissed, .promptDismissed),
             (.coordinatorReturned, .coordinatorReturned),
             (.retryAccepted, .retryAccepted):
            true
        case (.attemptClaimed, .attemptClaimed),
             (.attemptStarted, .attemptStarted),
             (.attemptEnded, .attemptEnded):
            attemptID == otherAttemptID
        default:
            false
        }
    }
}

public struct DownloadRetryTraceEvent: Codable, Sendable, Equatable {
    public let traceID: UUID
    public let kind: DownloadRetryTraceEventKind
    public let elapsedMilliseconds: Int
    public let attemptID: UUID?
    public let status: DownloadStatus?
    public let failureReason: DownloadFailureReason?

    public init(
        traceID: UUID,
        kind: DownloadRetryTraceEventKind,
        elapsedMilliseconds: Int,
        attemptID: UUID? = nil,
        status: DownloadStatus? = nil,
        failureReason: DownloadFailureReason? = nil
    ) {
        self.traceID = traceID
        self.kind = kind
        self.elapsedMilliseconds = max(0, elapsedMilliseconds)
        self.attemptID = attemptID
        self.status = status
        self.failureReason = failureReason
    }
}

public struct DownloadRetryTrace: Codable, Sendable, Equatable {
    public let traceID: UUID
    public let rowID: UUID
    public let startedAt: Date
    public private(set) var events: [DownloadRetryTraceEvent]

    fileprivate init(
        traceID: UUID, rowID: UUID, status: DownloadStatus,
        failureReason: DownloadFailureReason?, startedAt: Date
    ) {
        self.traceID = traceID
        self.rowID = rowID
        self.startedAt = startedAt
        events = [DownloadRetryTraceEvent(
            traceID: traceID,
            kind: .buttonTapped,
            elapsedMilliseconds: 0,
            status: status,
            failureReason: failureReason
        )]
    }

    fileprivate mutating func record(_ event: DownloadRetryTraceEvent) {
        guard event.traceID == traceID else { return }
        if let index = events.firstIndex(where: {
            event.kind.replaces(
                $0.kind, attemptID: event.attemptID, otherAttemptID: $0.attemptID
            )
        }) {
            events[index] = event
        } else {
            events.append(event)
        }
        if events.count > DownloadRetryTraceArchive.maximumEventsPerTrace {
            events.removeFirst(events.count - DownloadRetryTraceArchive.maximumEventsPerTrace)
        }
    }
}

/// Versioniertes, streng begrenztes Archiv. Die Grenzen sind Teil des Datenschutzvertrags und
/// werden beim Schreiben erneut durchgesetzt, auch wenn ein beschädigter Altstand geladen wurde.
public struct DownloadRetryTraceArchive: Codable, Sendable, Equatable {
    public static let currentVersion = 1
    public static let maximumTraces = 3
    public static let maximumEventsPerTrace = 12

    public let version: Int
    public private(set) var traces: [DownloadRetryTrace]

    public init() {
        version = Self.currentVersion
        traces = []
    }

    public mutating func begin(
        traceID: UUID,
        rowID: UUID,
        status: DownloadStatus,
        failureReason: DownloadFailureReason?,
        startedAt: Date
    ) {
        traces.removeAll { $0.traceID == traceID }
        traces.append(DownloadRetryTrace(
            traceID: traceID,
            rowID: rowID,
            status: status,
            failureReason: failureReason,
            startedAt: startedAt
        ))
        if traces.count > Self.maximumTraces {
            traces.removeFirst(traces.count - Self.maximumTraces)
        }
    }

    public mutating func record(_ event: DownloadRetryTraceEvent) {
        guard let index = traces.firstIndex(where: { $0.traceID == event.traceID }) else { return }
        traces[index].record(event)
    }
}
