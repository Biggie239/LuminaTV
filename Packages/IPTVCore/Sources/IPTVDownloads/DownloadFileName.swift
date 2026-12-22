import Foundation
import IPTVModels

/// Der Name der Enddatei eines Downloads — **ableitbar ausschließlich aus der Versuchskennung.**
///
/// Der Grund ist eine Kollision, die es sonst gäbe: Kämen die Namen vom Anbieter, hießen zwei
/// verschiedene Filme irgendwann beide `film.mp4`. Die Endablage des zweiten überschriebe dann die
/// fertige Datei des ersten, und zwei Zeilen zeigten anschließend auf dieselben Bytes — ein
/// heruntergeladener Film wäre stillschweigend ein anderer geworden.
///
/// Deshalb ist dies ein eigener Typ und keine Zeichenkette: Ein Ereignis, das einen Zielnamen
/// trägt, kann gar keinen anbieterbestimmten mehr transportieren. Versuchskennungen sind
/// eindeutig, also sind es die Namen auch — ohne Sperre, ohne Zähler, ohne Nachschlagen.
///
/// Die Endung überlebt, weil die Wiedergabe später an ihr entscheidet, welche Engine den Film
/// öffnet. Sie wird dabei auf harmlose Zeichen eingedampft; ein Punkt oder Schrägstrich darin
/// wäre ein Weg aus der Ablage heraus.
public struct DownloadFileName: Sendable, Equatable, CustomStringConvertible {
    public let value: String

    public init(attemptID: UUID, containerExtension: String?) {
        let suffix = Self.sanitizedExtension(containerExtension)
        value = suffix.isEmpty ? attemptID.uuidString : "\(attemptID.uuidString).\(suffix)"
    }

    public var description: String { value }

    /// Gehört dieser gespeicherte Name zu diesem Versuch?
    ///
    /// Die Gegenprobe an der Ablage: Der Name steht an der Zeile, damit ein Absturz mitten im
    /// Verschieben die fertige Datei nicht heimatlos zurücklässt — und genau deshalb muss die
    /// Ablage prüfen, dass er nicht zu einem anderen Versuch gehört.
    public static func belongs(_ value: String, to attemptID: UUID) -> Bool {
        guard value.hasPrefix(attemptID.uuidString) else { return false }
        let rest = value.dropFirst(attemptID.uuidString.count)
        guard !rest.isEmpty else { return true }
        guard rest.hasPrefix(".") else { return false }
        let suffix = String(rest.dropFirst())
        return !suffix.isEmpty && suffix == sanitizedExtension(suffix)
    }

    /// Kleinbuchstaben und Ziffern, gedeckelt — alles andere fällt weg.
    private static func sanitizedExtension(_ candidate: String?) -> String {
        guard let candidate else { return "" }
        let allowed = candidate.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return String(allowed.prefix(8))
    }
}
