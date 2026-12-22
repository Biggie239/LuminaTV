import Foundation

/// Die Adresse einer Folge im Zwischenspeicher: Quelle und Stream, dazu — falls der Start sie
/// vertrauenswürdig kennt — die Referenz beim Abschnittsdienst (B-907).
public struct EpisodeSegmentRequest: Sendable, Equatable {
    public var sourceID: UUID
    public var streamID: String
    /// `nil`: Start ohne Kontext (Home-Rückfall, Download, PiP) — dann gilt nur die gespeicherte Bindung, und
    /// es geht nie etwas ins Netz.
    public var reference: EpisodeSegmentReference?

    public init(sourceID: UUID, streamID: String, reference: EpisodeSegmentReference?) {
        self.sourceID = sourceID
        self.streamID = streamID
        self.reference = reference
    }
}
