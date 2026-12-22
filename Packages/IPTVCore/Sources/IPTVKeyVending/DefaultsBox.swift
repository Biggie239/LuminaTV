import Foundation

/// Reicht `UserDefaults` in einen Actor hinein.
///
/// `UserDefaults` ist von Apple ausdrücklich als thread-sicher dokumentiert,
/// trägt aber keine `Sendable`-Kennzeichnung. Ohne diese Hülle liesse Swift 6
/// die Übergabe an den Abhol-Actor nicht zu.
///
/// Die Zusicherung ist bewusst **eng**: Sie gilt für genau diesen einen Typ und
/// stützt sich auf eine dokumentierte Eigenschaft, nicht auf eine Vermutung.
/// Eine pauschale Unterdrückung der Nebenläufigkeitsprüfung wäre das Gegenteil —
/// sie würde die Frage für allen künftigen Code hier mit beantworten.
public struct DefaultsBox: @unchecked Sendable {
    public let defaults: UserDefaults

    public init(_ defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }
}
