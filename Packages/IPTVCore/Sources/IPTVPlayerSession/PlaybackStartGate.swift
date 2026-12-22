import Foundation
import IPTVDownloads
import IPTVSync

/// Die Regel „Muss der Player vor dem Start fragen?" (B-859, B-860 PR 3a) — rein, ohne Zustand.
///
/// Gefragt wird nur, wenn **alles** zutrifft: Das Konto hat die Verbindungsgrenze 1, kein eigener
/// Player hält es schon (dann übernimmt die Sperre beim Zappen, bei Bild-in-Bild und bei „nächste
/// Folge" ohne Dialog), und es gibt etwas, das der Start stören würde. In jedem anderen Fall startet
/// die Wiedergabe sofort — bei mehreren Verbindungen oder unbekannter Grenze laufen Download und
/// Wiedergabe parallel wie vor B-859.
///
/// **Höchstens ein Dialog je Start, in fester Rangfolge:** eigener Download (B-859) → fremde
/// Wiedergabe → fremder Download. Der eigene Download gewinnt, weil seine Pause ein Verlust ist, den
/// nur die Nutzerin abwägen kann; ein zweiter Dialog über dasselbe Konto folgt nie. (Spielt ein anderes
/// Gerät, ist der eigene Download ohnehin schon zurückgestellt — beides zugleich gibt es nur im
/// Staleness-Fenster der Präsenz.)
///
/// Die Rückfrage trägt das, was die Entscheidung der Nutzerin braucht: wie weit der Download ist und
/// ob er nach der Pause ab Byte-Stand weiterläuft oder von vorn beginnt — bzw. auf welchem Gerät das
/// Konto gerade belegt ist.
public enum PlaybackStartGate {
    public enum Decision: Sendable, Equatable {
        case start
        case askPauseDownload(percent: Int, resumable: Bool)
        /// Ein anderes eigenes Gerät spielt das Konto gerade.
        case askForeignPlayback(deviceName: String)
        /// Ein anderes eigenes Gerät lädt gerade vom Konto.
        case askForeignDownload(deviceName: String)
    }

    public static func decide(
        limit: ConnectionLimit,
        ownHoldCount: Int,
        ownTransfer: PlaybackStartAssessment.OwnTransfer?,
        foreign: PlaybackStartAssessment.ForeignOccupant? = nil
    ) -> Decision {
        guard limit.singleAccount != nil, ownHoldCount == 0 else { return .start }
        if let ownTransfer {
            return .askPauseDownload(percent: ownTransfer.percent, resumable: ownTransfer.resumable)
        }
        guard let foreign else { return .start }
        switch foreign.kind {
        case .playback: return .askForeignPlayback(deviceName: foreign.deviceName)
        case .download: return .askForeignDownload(deviceName: foreign.deviceName)
        }
    }

    public static func decide(_ assessment: PlaybackStartAssessment) -> Decision {
        decide(
            limit: assessment.limit, ownHoldCount: assessment.ownHoldCount,
            ownTransfer: assessment.transfer, foreign: assessment.foreign
        )
    }
}

/// Die offene Rückfrage, die der Player anzeigt. `id` trennt aufeinanderfolgende Fragen, damit eine
/// späte Antwort auf eine alte nie die neue beantwortet.
public struct PauseDownloadRequest: Sendable, Equatable, Identifiable {
    public let id = UUID()
    public let percent: Int
    public let resumable: Bool

    public init(percent: Int, resumable: Bool) {
        self.percent = percent
        self.resumable = resumable
    }
}

/// Die offene Rückfrage „Auf einem anderen Gerät läuft gerade …" (B-860 PR 3a). `id` trennt
/// aufeinanderfolgende Fragen wie bei `PauseDownloadRequest`. Der Gerätename ist nur für die Anzeige
/// bestimmt — er wird weder gespeichert noch protokolliert (ADR 0002).
public struct ForeignStartRequest: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Equatable {
        case playback
        case download
    }

    public let id = UUID()
    public let kind: Kind
    public let deviceName: String

    public init(kind: Kind, deviceName: String) {
        self.kind = kind
        self.deviceName = deviceName
    }
}
