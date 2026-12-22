import Foundation
import IPTVSync
import os
import IPTVDownloads

/// **Die einzige Datei, die für den Playlist-Import URLSession kennt** (B-744, PR 2).
///
/// Sie übersetzt Systemrückrufe in das Ergebnis eines `async`-Aufrufs und tut sonst nichts:
/// keine Entscheidung über Gültigkeit, keine Namensbildung, keine Frist. Alles Entscheidbare
/// liegt im Paket (`PlaylistTransferAssessment`, `PlaylistStagingStore`), weil dieses Target kein
/// Test-Target hat — was hier steht, ist bewusst so wenig wie möglich.
///
/// **Warum das Ganze.** Am Gerät gemessen: Der Import überlebt 5 Sekunden Abwesenheit, 90
/// Sekunden nicht. iOS friert die App ein, und eine gewöhnliche Vordergrund-Übertragung stirbt
/// mit ihr. Eine Hintergrund-Sitzung lässt das System zu Ende laden.
///
/// **Der Vertrag mit dem Aufrufer** steht am Protokoll `PlaylistFileTransferring`; besonders:
/// Ein Abbruch kommt als `CancellationError` heraus, nie als `URLError(.cancelled)`.
///
/// `@unchecked Sendable`, weil der veränderliche Zustand vollständig unter einem
/// `OSAllocatedUnfairLock` liegt und die Delegate-Rückrufe von System-Queues kommen — dasselbe
/// Muster wie `URLSessionDownloadTransport`.
final class PlaylistTransferService: NSObject, @unchecked Sendable, URLSessionDownloadDelegate {

    /// **Eine eigene Kennung, niemals eine der Download-Kennungen.** Deren Koordinator behandelt
    /// fremde Aufträge als Zombies und bricht sie beim nächsten Start ab — ein Playlist-Transfer
    /// in jenen Pools wäre nach einem Neustart weg.
    static let sessionIdentifier = "de.lokalwerk.iptv.playlist-import"

    /// **Genau eine Sitzung je Prozess.** Zwei Sitzungen mit derselben Kennung sind laut Apple
    /// undefiniertes Verhalten; dasselbe Singleton-Muster wie `DownloadService`.
    static let shared = PlaylistTransferService(
        ablage: PlaylistStagingCoordinator(
            staging: PlaylistStagingStore(root: PlaylistTransferService.defaultRoot)
        )
    )

    /// `Application Support/PlaylistImport` — eine eigene Wurzel neben der Download-Ablage.
    private static var defaultRoot: URL {
        let basis = (try? FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )) ?? URL.temporaryDirectory
        return basis.appending(path: "PlaylistImport", directoryHint: .isDirectory)
    }

    /// Ein wartender Aufrufer samt der Zuordnung, die sein Auftrag trägt.
    struct Wartender {
        let sourceID: UUID
        let playlistDigest: String
        let marke: Abbruchmarke
        /// Die Epoche, in der dieser Auftrag gestartet wurde — siehe `PlaylistResetGate`.
        let epoche: Int
        let fortsetzung: CheckedContinuation<URL, any Error>
    }

    struct Zustand {
        var sitzung: URLSession?
        /// Die Quittung eines Hintergrund-Aufweckens. Sie wird **gehalten**, bis die Sitzung ihr
        /// Ende gemeldet hat — ein zu früh gerufener Handler beendet die Zustellung.
        var quittung: (@Sendable () -> Void)?
        /// Wartende je `taskIdentifier` — **nicht** je Quelle: Zwei iPad-Fenster können dieselbe
        /// Quelle gleichzeitig übertragen (B-609-Fensterlogik).
        var wartende: [Int: Wartender] = [:]
        /// Ist die App im Vordergrund? Steuert die Schranke vor der Verarbeitung.
        var imVordergrund = true
        /// Aufrufer, die an der Vordergrund-Schranke parken.
        var anDerSchranke: [UUID: CheckedContinuation<Void, any Error>] = [:]
        /// Der Sweep läuft einmal je Prozess, beim ersten Abruf.
        var geräumt = false
    }

    let zustand = OSAllocatedUnfairLock(initialState: Zustand())
    /// **Die Ablage wird nur über diesen Koordinator angefasst.** Er hält Entscheidung und
    /// Mutation unter derselben Sperre — ein Prüfen hier und ein Ablegen dort wäre genau das
    /// Rennen aus PR #416.
    let ablage: PlaylistStagingCoordinator
    let logger = Log.playlistTransfer

    /// **Die serielle Reihe, an der die Ordnung hängt.** Alle Rückrufe der Sitzung laufen hier
    /// durch; was vorher eingereiht wurde, ist vorher zugestellt.
    private let delegateQueue: OperationQueue

    init(ablage: PlaylistStagingCoordinator) {
        self.ablage = ablage
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "de.lokalwerk.iptv.playlist-import.delegate"
        self.delegateQueue = queue
        super.init()
        // **Sofort, nicht bei Bedarf:** Erst die Delegate-Anbindung stellt aufgelaufene Meldungen
        // zu. Eine faul erzeugte Sitzung verlöre genau die Meldungen, für die es sie gibt — und
        // ein Hintergrund-Relaunch erreicht keinen SwiftUI-Baum, der sie erzeugen könnte.
        zustand.withLock { $0.sitzung = makeSession() }
    }

    private func makeSession() -> URLSession {
        let konfiguration = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        // **Ohne diese Zeile kommt bei manchen Anbietern kein Byte an** (B-654, gemessen): Einen
        // Hintergrund-Transfer führt ein Systemdienst aus, die sonst automatische Client-Kennung
        // fehlt dabei, und Anbieter, die eine verlangen, antworten mit HTTP 401.
        konfiguration.httpAdditionalHeaders = DownloadClientIdentity.headers(
            name: AppClientIdentity.name, version: AppClientIdentity.version
        )
        konfiguration.sessionSendsLaunchEvents = true
        // Der Nutzer hat den Import ausdrücklich angestoßen und wartet davor — das System soll
        // keinen günstigen Zeitpunkt suchen. Zur Grenze dieser Zusage siehe `fetchPlaylistFile`.
        konfiguration.isDiscretionary = false
        // **Ohne diese Zeile gilt Apples Vorgabe: sieben Tage** (B-682). Eine Hintergrund-Sitzung
        // lässt einen Auftrag bei einem Leitungsfehler nicht scheitern, sondern versucht still
        // weiter — das Import-Vollbild stünde derweil auf „läuft" und hat seit B-710 bewusst
        // keinen Abbrechen-Knopf. Der Wert liegt im Paket, weil dieses Target kein Test-Target hat.
        konfiguration.timeoutIntervalForResource = PlaylistTransferAssessment.resourceTimeout
        return URLSession(configuration: konfiguration, delegate: self, delegateQueue: delegateQueue)
    }

    // MARK: - Lebenszyklus der App

    /// Meldet die Vordergrund-Lage und öffnet dabei die Schranke.
    ///
    /// Die Grenze ist `.background`, nicht `.inactive`: Ein aufgezogenes Kontrollzentrum ist keine
    /// Hintergrundlage, nur eine ereignislose (dieselbe Ableitung wie beim Download-Dienst, B-684).
    func setAppActive(_ aktiv: Bool) {
        let zuWecken: [CheckedContinuation<Void, any Error>] = zustand.withLock { stand in
            stand.imVordergrund = aktiv
            guard aktiv else { return [] }
            let wartende = Array(stand.anDerSchranke.values)
            stand.anDerSchranke.removeAll()
            return wartende
        }
        for fortsetzung in zuWecken { fortsetzung.resume() }
    }

    /// B-894 (ADR 0011): Ein Hintergrund-Auftrag des Imports ist gerade angehängt worden — Wartende
    /// an der Schranke dürfen jetzt weiter.
    ///
    /// **Kein verlorenes Aufwecken:** Der Wartende prüft den Auftrag und trägt sich unter
    /// `zustand` ein; die Laufzeit setzt den Auftrag VOR diesem Aufruf, und dieser nimmt `zustand`
    /// danach. Entweder hat der Wartende sich schon eingetragen und wird hier geweckt, oder er
    /// prüft erst danach und sieht den Auftrag.
    func backgroundCarrierDidActivate() {
        let zuWecken: [CheckedContinuation<Void, any Error>] = zustand.withLock { stand in
            let wartende = Array(stand.anDerSchranke.values)
            stand.anDerSchranke.removeAll()
            return wartende
        }
        for fortsetzung in zuWecken { fortsetzung.resume() }
    }

    /// iOS hat die App aufgeweckt, weil die Sitzung Meldungen hat. `false`, wenn die Kennung
    /// nicht uns gehört — dann quittiert der Aufrufer selbst.
    func handleBackgroundEvents(identifier: String, handler: @escaping @Sendable () -> Void) -> Bool {
        guard identifier == Self.sessionIdentifier else { return false }
        // Ein früher eintreffender Handler wird gehalten, nicht gerufen: Die Zustellung beginnt
        // erst danach, und quittiert wird ausschließlich in `urlSessionDidFinishEvents`.
        let vorheriger = zustand.withLock { stand -> (@Sendable () -> Void)? in
            let alt = stand.quittung
            stand.quittung = handler
            return alt
        }
        // Zwei Aufweckungen ohne dazwischenliegende Meldung: Der alte Handler muss trotzdem
        // gerufen werden, sonst hält das System die App für unfertig.
        vorheriger?()
        return true
    }
}

/// Trägt einen Systemauftrag über die Abbruchgrenze.
///
/// `withTaskCancellationHandler` bekommt seinen Abbruch-Block, **bevor** der Auftrag existiert;
/// umgekehrt kennt der Block den Auftrag nicht. Diese Klammer verbindet beide und beantwortet
/// zusätzlich die Frage, die der Abschluss später stellt: War der Abbruch **unserer**? Ohne diese
/// Unterscheidung käme ein Serverabbruch als `CancellationError` heraus — und der Nutzer bekäme
/// für einen echten Netzfehler gar keine Meldung.
///
/// `@unchecked Sendable`: Der gesamte Zustand liegt unter einer Sperre, und `URLSessionTask.cancel()`
/// ist selbst threadsicher.
final class Abbruchmarke: @unchecked Sendable {
    private struct Stand {
        var auftrag: URLSessionTask?
        var abgebrochen = false
    }

    private let stand = OSAllocatedUnfairLock(initialState: Stand())

    /// Bindet den Auftrag. `false`, wenn der Abbruch schon **vor** dem Start kam — dann darf er gar
    /// nicht erst laufen, sonst überträgt das System für einen Aufrufer, den es nicht mehr gibt.
    func binden(_ auftrag: URLSessionTask) -> Bool {
        stand.withLock { stand in
            stand.auftrag = auftrag
            return !stand.abgebrochen
        }
    }

    func abbrechen() {
        let auftrag = stand.withLock { stand -> URLSessionTask? in
            stand.abgebrochen = true
            return stand.auftrag
        }
        // Schlicht `cancel()` — nie die Resume-Data-Variante: Deren Datenblock enthält die
        // vollständige Adresse samt Zugangsdaten (ADR 0002). Der Name der Variante steht hier
        // bewusst nicht ausgeschrieben, damit eine Grep-Prüfung echte Aufrufe findet, nicht diesen
        // Kommentar.
        auftrag?.cancel()
    }

    var wurdeAbgebrochen: Bool {
        stand.withLock { $0.abgebrochen }
    }
}
