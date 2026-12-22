import Foundation
import IPTVEPG
import IPTVModels

/// **Der Logo-Schlüssel eines Senders für die Flächen der App** (B-904 PR 3).
///
/// Alle drei Senderformen (Snapshot, Cache-Modell, Player-Item) bilden ihn über denselben
/// privaten Baupunkt und damit über dieselbe Fabrik wie der Programm-Lookup
/// (`LiveProgrammeLayout.channelLookup` → `iconKey(sourceID:)`). Es sind **berechnete
/// Eigenschaften**, kein gespeichertes Feld: Die Codable-Form des Snapshots und das Schema des
/// Modells bleiben unberührt.
///
/// **Nur Live, nur mit Quelle:** Filme und Serien haben kein EPG-Icon; ein Sender ohne Quelle
/// kann keinem Programmführer zugeordnet werden. In beiden Fällen ist die Antwort `nil`.
private struct IconKeyBasis {
    let kind: ChannelKind
    let sourceID: UUID?
    let tvgID: String?
    let name: String
    let epgName: String?
    let shiftSeconds: Int?

    var key: EPGIconKey? {
        guard kind == .live, let sourceID else { return nil }
        return LiveProgrammeLayout.channelLookup(
            tvgID: tvgID, name: name, epgName: epgName, shiftSeconds: shiftSeconds
        )?.iconKey(sourceID: sourceID)
    }
}

extension CachedChannelSnapshot {
    /// Der Logo-Schlüssel dieses Senders; `nil` bei allem, was kein Live-Sender mit Quelle ist.
    public var epgIconKey: EPGIconKey? {
        IconKeyBasis(
            kind: kind, sourceID: sourceID, tvgID: tvgID, name: name, epgName: epgName,
            shiftSeconds: epgShiftSeconds
        ).key
    }
}

extension CachedChannel {
    /// Der Logo-Schlüssel dieses Senders; `nil` bei allem, was kein Live-Sender mit Quelle ist.
    public var epgIconKey: EPGIconKey? {
        IconKeyBasis(
            kind: kind, sourceID: sourceID, tvgID: tvgID, name: name, epgName: epgName,
            shiftSeconds: epgShiftSeconds
        ).key
    }
}

extension PlayableItem {
    /// Der Logo-Schlüssel dieses Items; `nil` bei allem, was kein Live-Sender mit Quelle ist.
    public var epgIconKey: EPGIconKey? {
        IconKeyBasis(
            kind: kind, sourceID: sourceID, tvgID: tvgID, name: title, epgName: epgName,
            shiftSeconds: epgShiftSeconds
        ).key
    }

    /// **Der Schlüssel folgt dem Objekt, das den Namen liefert.** Ist ein Zapp-Sender übergeben,
    /// gilt sein Schlüssel — auch wenn er `nil` ist (Film, fehlende Quelle). Bewusst kein `??`:
    /// Sonst bekäme ein Sender ohne Schlüssel das Logo des Start-Senders.
    public func epgIconKey(preferring channel: CachedChannelSnapshot?) -> EPGIconKey? {
        if let channel { return channel.epgIconKey }
        return epgIconKey
    }
}
