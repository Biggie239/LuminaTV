import Foundation

/// **Der Schlüssel, unter dem ein Sender sein EPG-Icon nachschlägt** (B-904).
///
/// Quelle, kanonische Kennung und die Rückfall-Namen in Vorrangfolge — dieselbe Reihenfolge wie
/// beim Programm (Kennung zuerst, dann `tvg-name`, dann Anzeigename).
///
/// **Der Initializer ist `package`**, die einzige Fabrik für die App ist
/// `LiveProgrammeLayout.ChannelLookup.iconKey(sourceID:)` in `IPTVEPG`. Die Schlüsselbildung bleibt
/// damit an der einen Stelle, an der auch der Programm-Lookup entsteht; ein Leseweg, der sie
/// übergeht, wird zum Übersetzungsfehler statt zu einem übersehenen Fehler.
public struct EPGIconKey: Hashable, Sendable {
    public let sourceID: UUID
    /// Die kanonische Kennung (`EPGChannelID.normalized`), `nil` bei einem Sender ohne Kennung.
    public let channelID: String?
    /// Die Namen für den Rückfall, in der Reihenfolge ihres Vorrangs; leer, wenn es keine gibt.
    public let channelNames: [String]

    package init(sourceID: UUID, channelID: String?, channelNames: [String]) {
        self.sourceID = sourceID
        self.channelID = channelID
        self.channelNames = channelNames
    }
}
