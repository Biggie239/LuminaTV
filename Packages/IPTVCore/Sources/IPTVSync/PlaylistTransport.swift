import Foundation

/// Warum eine Playlist-Übertragung gescheitert ist — **nur der sanitierte Code**, nie der rohe
/// Fehler.
///
/// ADR 0002: Ein `URLError` trägt die scheiternde Adresse in seinem `userInfo`, bei M3U samt
/// Token. Dieser Typ ist die Grenze, an der das abgeschnitten wird; wer ihn fängt, kann die
/// Adresse gar nicht mehr versehentlich weiterreichen. Dieselbe Zusage wie bei
/// `ImportError.network`, nur eine Ebene früher.
public struct PlaylistTransferError: Error, Sendable, Equatable {
    /// **Zwei Klassen, weil sie verschiedene Menschen betreffen.** Ein Netzfehler liegt zwischen
    /// Gerät und Anbieter; ein misslungenes Ablegen liegt am Gerät selbst und ist praktisch immer
    /// ein voller Speicher. Beide in einen Topf zu werfen hieße, dem Nutzer für ein volles Gerät
    /// den Anbieter zu beschuldigen — genau der Fehler, den B-744 gerade eine Ebene höher
    /// behoben hat.
    public enum Reason: Sendable, Equatable {
        /// `nil` heißt „kein `URLError`" — dann gibt es bewusst keine Behauptung über die Ursache.
        case network(URLError.Code?)
        /// Die Übertragung war vollständig, die Datei ließ sich aber nicht ablegen.
        case storageUnavailable
    }

    public let reason: Reason

    public init(reason: Reason) {
        self.reason = reason
    }

    /// Der häufige Fall in Kurzform — der Netzweg ist die Regel, das volle Gerät die Ausnahme.
    public init(code: URLError.Code?) {
        self.reason = .network(code)
    }
}

/// **Die Übertragung der M3U-Playlist als Naht — die einzige Stelle, an der eine
/// Hintergrund-Sitzung das Paket berühren wird** (B-744).
///
/// Alles dahinter liegt im App-Target: Eine Hintergrund-Sitzung braucht Kennung, Delegate und den
/// App-Delegate-Haken, und nichts davon gehört ins Paket. Dasselbe Muster wie bei
/// `DownloadTransporting` — Protokoll hier, `URLSession`-Adapter unter `Apple/iOS`.
///
/// **Warum das überhaupt sein muss.** Der Import zieht die Playlist heute über eine gewöhnliche
/// Vordergrund-Verbindung. Friert iOS die App während der Übertragung ein, stirbt sie
/// (`.networkConnectionLost`) — am Gerät gemessen: 5 Sekunden Abwesenheit überlebt der Import,
/// 90 Sekunden nicht. Eine Hintergrund-Sitzung lässt das System zu Ende laden.
///
/// **Warum async/await und kein Ereignisstrom.** Der Download-Zwilling meldet über einen Strom,
/// weil dort viele Aufträge nebeneinander laufen und eine Zustandsmaschine bedienen. Hier ist es
/// **ein** Abruf mitten in einem sequenziellen Ablauf; ein Strom zwänge den `SourceImporter` in
/// eine Form, die er sonst nirgends braucht. Die Delegate-Natur der Sitzung bleibt deshalb im
/// Adapter gekapselt.
///
/// **Abbruch-Vertrag, wortgleich zu `HTTPTransport.live` (B-612 PR 3):** Ein abgebrochener Aufruf
/// kommt als `CancellationError` heraus, **nie** als `URLError(.cancelled)` und nie als
/// `PlaylistTransferError(code: .cancelled)`. Geprüft wird dabei der Aufgaben-Zustand, nicht der
/// Fehlercode — auch eine Gegenstelle kann eine Verbindung abbrechen, und das bleibt ein echter
/// Netzwerkfehler. Test-Nähte erben diesen Vertrag nicht; wer einen Abbruch nachstellt, wirft
/// selbst `CancellationError`.
public protocol PlaylistFileTransferring: Sendable {
    /// Liefert die Playlist als **Datei**, nicht als Speicherblock — eine Hintergrund-Übertragung
    /// kann gar nichts anderes.
    ///
    /// Der Aufruf kehrt erst zurück, wenn die Datei lokal liegt. Existiert bereits eine passende
    /// Datei aus einem früheren, unterbrochenen Lauf, darf sie ohne neue Übertragung
    /// zurückgegeben werden — das ist der Sinn der Ablage.
    ///
    /// - Parameter playlistDigest: Der Abdruck der Adresse (nie die Adresse selbst). Er bindet
    ///   eine abgelegte Datei an genau die Playlist, für die sie geladen wurde: Zeigt die Quelle
    ///   inzwischen woandershin, passt der Abdruck nicht mehr und die Datei ist zu verwerfen.
    /// - Throws: `CancellationError` bei Abbruch, sonst `PlaylistTransferError`.
    func fetchPlaylistFile(sourceID: UUID, url: URL, playlistDigest: String) async throws -> URL

    /// Entfernt die abgelegte Datei dieser Quelle. Kein Fehler, wenn es keine gibt.
    ///
    /// Der Importer ruft das auf jedem Ausgang, an dem die Datei **verbraucht oder beweisbar
    /// unbrauchbar** ist. Nach einem Abbruch ausdrücklich nicht: Dort ist sie noch etwas wert,
    /// ein erneuter Anlauf spart sich damit die ganze Übertragung.
    func discardPlaylistFile(sourceID: UUID) async

    /// Bricht alle laufenden Übertragungen ab und räumt die Ablage — für das Zurücksetzen
    /// (B-728/B-738). Muss auch dann zurückkehren, wenn gerade nichts läuft.
    func cancelAll() async
}
