import Foundation

/// **Die Zuordnung eines Systemauftrags, die einen Prozess-Tod überlebt** (B-744).
///
/// Ein Hintergrund-Transfer kann fertig werden, nachdem die App beendet wurde. iOS startet sie
/// dann eigens neu, um die Datei zu übergeben — und in diesem Moment gibt es keinen wartenden
/// Aufrufer mehr, keine Tabelle im Speicher, nichts. Die **einzige** verbliebene Zuordnung ist
/// das, was beim Start in die Auftragsbeschreibung geschrieben wurde.
///
/// Deshalb ist das Lesen genauso wichtig wie das Schreiben. Ohne diesen Weg verwirft der Adapter
/// die fertig geladene Playlist ausgerechnet in dem Fall, für den das System die App aufweckt —
/// und die vom Betriebssystem nur für diesen einen Rückruf bereitgestellte Datei ist danach weg.
/// (der Umsetzungsplan hatte den Fall beschrieben, der Code ihn nicht
/// umgesetzt.)
///
/// **ADR 0002:** Getragen werden Quellen-Kennung und Abdruck, nie die Adresse. Der Abdruck
/// identifiziert die Playlist, ohne sie zu verraten.
public struct PlaylistTaskMetadata: Sendable, Equatable {
    public let sourceID: UUID
    public let playlistDigest: String

    public init(sourceID: UUID, playlistDigest: String) {
        self.sourceID = sourceID
        self.playlistDigest = playlistDigest
    }

    /// Die Textform, die in `URLSessionTask.taskDescription` wandert.
    public var taskDescription: String {
        "\(sourceID.uuidString)|\(playlistDigest)"
    }

    /// Liest die Textform zurück — **streng**, weil ein falsch verstandener Text eine Playlist der
    /// falschen Quelle zuordnen würde.
    ///
    /// `nil` für alles, was nicht exakt aus einer gültigen UUID, einem Trennzeichen und einem
    /// nicht leeren Abdruck besteht. Der Aufrufer behandelt einen solchen Auftrag als herrenlos
    /// und bricht ihn ab, statt zu raten: Ein Auftrag, dessen Ziel unbekannt ist, hat kein Ziel.
    ///
    /// Bewusst kein `split(separator: "|")` mit anschließendem Zusammensetzen — die UUID-Textform
    /// hat eine feste Länge von 36 Zeichen, und genau dort muss der Trenner stehen. Ein Abdruck,
    /// der selbst ein Trennzeichen enthielte, könnte die Zerlegung sonst verschieben.
    public static func parse(_ raw: String?) -> PlaylistTaskMetadata? {
        guard let raw, raw.count > 37 else { return nil }
        let grenze = raw.index(raw.startIndex, offsetBy: 36)
        guard raw[grenze] == "|" else { return nil }
        guard let sourceID = UUID(uuidString: String(raw[raw.startIndex..<grenze])) else { return nil }
        let digest = String(raw[raw.index(after: grenze)...])
        guard !digest.isEmpty else { return nil }
        return PlaylistTaskMetadata(sourceID: sourceID, playlistDigest: digest)
    }
}
