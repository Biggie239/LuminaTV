import Foundation
import IPTVModels
import IPTVSync

/// Die Auflösung der Wiedergabe-Adresse als Naht.
///
/// Als Protokoll und nicht als konkreter Typ, damit die Scheduler-Tests jeden `ResolveError`
/// einstreuen und das Auflösen verzögern können — der Abbruch **während** des Auflösens ist ein
/// eigener Prüfgegenstand, und ohne Verzögerung wäre er nicht herstellbar.
public protocol DownloadURLResolving: Sendable {
    func resolvePlayURL(item: PlayableItem, source: SourceSnapshot, allowsCellular: Bool) async throws -> URL
}

extension StreamURLResolver: DownloadURLResolving {}

/// Der Griff auf eine geschärfte Frist. Ihn loszulassen heißt: Sie läuft nicht mehr ab.
public struct DownloadDeadlineHandle: Sendable {
    private let cancellation: @Sendable () -> Void

    public init(cancellation: @escaping @Sendable () -> Void) {
        self.cancellation = cancellation
    }

    public func cancel() { cancellation() }
}

/// Die Erste-Byte-Frist als Naht (B-676).
///
/// **Als Protokoll und nicht als `Task.sleep` im Coordinator**, aus demselben Grund wie bei
/// `DownloadURLResolving`: Sonst wäre die Zusage „nach einer Minute ohne Byte fällt die Zeile
/// sichtbar zurück" nur mit einer echten Minute Wartezeit prüfbar — und eine zeitbasierte Prüfung
/// war in diesem Projekt schon einmal eine teure Flackerquelle (B-610).
///
/// `schedule` ist **synchron**: Der Coordinator schärft die Überwachung innerhalb seines eigenen
/// Aktors, ohne ihn zwischen Startvermerk und Überwachung freizugeben.
/// Die drei fehlbaren Schreibschritte, die als eigene Naht stehen — jeder, weil ein Test seine
/// Wiederholung oder sein Nicht-Sperren belegen muss.
extension DownloadCoordinator {
    typealias RemovalRequestOperation =
        @Sendable (UUID) async throws -> DownloadRemovalRequestResult
    typealias RemovalFinalizationOperation =
        @Sendable (UUID) async throws -> DownloadApplyResult
    /// Der Schreibschritt der Netzwechsel-Korrektur. Eigene Naht, weil sie **kein terminales
    /// Systemereignis** ist: Ihr Fehlschlag lässt nichts unverbucht und darf deshalb weder
    /// Quittungen sperren noch den Scheduler anhalten.
    typealias FailureCorrectionOperation =
        @Sendable (UUID) async throws -> DownloadApplyResult
}

public protocol DownloadDeadlineScheduling: Sendable {
    /// Ruft `body` nach `duration` auf — es sei denn, der Griff wird vorher losgelassen.
    func schedule(
        after duration: TimeInterval, _ body: @escaping @Sendable () async -> Void
    ) -> DownloadDeadlineHandle
}

/// Die Frist an der Uhr — die Produktionsfassung.
///
/// **Die Frist misst Prozesslaufzeit, nicht Wanduhr:** Wird die App suspendiert, während der
/// Hintergrundtransfer weiterläuft, friert auch dieser Schlaf ein und läuft beim Fortsetzen ab.
/// Für die Zusage ist das die richtige Lesart — die sichtbare Auskunft entsteht spätestens dann,
/// wenn die Nutzerin wieder hinsieht.
public struct DownloadClockDeadlines: DownloadDeadlineScheduling {
    public init() {}

    public func schedule(
        after duration: TimeInterval, _ body: @escaping @Sendable () async -> Void
    ) -> DownloadDeadlineHandle {
        let task = Task {
            do {
                try await Task.sleep(for: .seconds(duration))
            } catch {
                // Abgebrochen heißt: Das erste Byte ist da oder der Versuch ist beendet.
                return
            }
            await body()
        }
        return DownloadDeadlineHandle { task.cancel() }
    }
}

/// Die Antwort eines einzelnen Sprungs der Vorauflösung — **nur ihr Kopf.**
///
/// Mehr braucht die Entscheidung nicht, und mehr darf sie nicht bekommen: Ein Rumpf würde Bytes
/// kosten, die der Heilweg nicht anfassen soll, und könnte Zugangsdaten enthalten.
public struct DownloadRedirectProbe: Sendable, Equatable {
    public let statusCode: Int
    public let location: String?

    public init(statusCode: Int, location: String?) {
        self.statusCode = statusCode
        self.location = location
    }
}

/// Die Vorauflösung der Weiterleitung als Naht (B-676, ADR 0004).
///
/// **Sie folgt der Weiterleitung ausdrücklich NICHT** — sie meldet sie. Genau das ist der Zweck:
/// Der App-Prozess soll das Ziel *sehen*, um es übersetzen zu können, statt es blind zu verfolgen.
/// Ob und wohin gesprungen wird, entscheidet `DownloadRedirectPlan` im Paket.
///
/// **Die Client-Kennung ist Pflicht, nicht Kosmetik** (B-654): Am 2026-08-06 von außen gemessen —
/// derselbe Endpunkt antwortet ohne Kennung mit HTTP 401 und null Bytes. Eine Vorauflösung ohne
/// Kennung fragte also etwas anderes als der Transfer danach und wäre als Auskunft wertlos.
///
/// `nil` heißt: keine verwertbare Antwort (Frist, Leitungsfehler). Der Aufrufer behandelt das wie
/// jeden anderen Fehlerpfad — er endet im sichtbaren Rückfall.
public protocol DownloadRedirectProbing: Sendable {
    func probe(
        url: URL, headers: [String: String], timeout: TimeInterval
    ) async -> DownloadRedirectProbe?
}

/// Die Quelle eines Auftrags als Naht — der Coordinator kennt nur ihre Kennung.
public protocol DownloadSourceProviding: Sendable {
    func source(id: UUID) async throws -> SourceSnapshot?
}

extension SourceRepository: DownloadSourceProviding {}

/// Die Verbindungsgrenze des Anbieter-Zugangs hinter einer Quelle (B-859).
///
/// Als Naht, weil an ihr der ganze Schutz hängt: Die Wiedergabe-Sperre, die Zugangs-Wache und die
/// Abbruch-Erkennung gelten nur bei `.single`. `.multiple` und `.unknown` heißen Verhalten vor
/// B-859. Die Antwort kommt aus dem lokalen Cache; fehlt dort jede Angabe, liest die Produktion
/// sie einmal nach (`ConnectionLimitResolver`).
public protocol ConnectionLimitProviding: Sendable {
    /// Der gespeicherte Wert; nur eine Quelle ohne jede Angabe löst einmal eine Abfrage aus.
    func connectionLimit(forSource sourceID: UUID) async -> ConnectionLimit
    /// Der Wiedergabestart: eine budgetierte Auffrischung beim Anbieter. Vorübergehende Fehler
    /// lassen die zuletzt gelesene Grenze stehen.
    func refreshConnectionLimit(forSource sourceID: UUID) async -> ConnectionLimit
}

extension ConnectionLimitProviding {
    public func refreshConnectionLimit(forSource sourceID: UUID) async -> ConnectionLimit {
        await connectionLimit(forSource: sourceID)
    }
}

/// Ein Download-Wunsch.
///
/// Als Struct statt als Parameterliste, damit die Aufrufstellen die Fünf-Parameter-Grenze nie
/// streifen und ein später hinzukommendes Feld keine Signatur bricht.
public struct DownloadRequest: Sendable, Equatable {
    public let streamID: String
    public let sourceID: UUID
    public let kind: ChannelKind
    public let displayTitle: String
    public let episodeSeriesTitle: String?
    public let containerExtension: String?
    public let normalizedStreamKey: String?
    /// Die ausdrücklich bestätigte Mobilfunk-Freigabe. Sie ist monoton: einmal erteilt, wird sie
    /// nie stillschweigend entzogen (siehe `DownloadRegistry.enqueue`).
    public let allowsCellular: Bool
    /// B-695: das Anbieterbild, das die Oberfläche im Moment des Antippens kennt. `nil`, wenn es
    /// keins gibt — die Anzeige fällt dann wie bisher auf den Katalog-Nachschlag zurück.
    public let providerArtworkURL: String?
    /// B-876 PR 8: Gruppentitel des Katalogeintrags; die Sperre seiner Kategorie gilt für den Download.
    public let groupTitle: String?
    /// Kennung der Elternserie einer Xtream-Folge (B-876 PR 8).
    public let parentSeriesStreamID: String?

    public init(
        streamID: String,
        sourceID: UUID,
        kind: ChannelKind,
        displayTitle: String,
        episodeSeriesTitle: String? = nil,
        containerExtension: String? = nil,
        normalizedStreamKey: String? = nil,
        allowsCellular: Bool = false,
        providerArtworkURL: String? = nil,
        groupTitle: String? = nil,
        parentSeriesStreamID: String? = nil
    ) {
        self.streamID = streamID
        self.sourceID = sourceID
        self.kind = kind
        self.displayTitle = displayTitle
        self.episodeSeriesTitle = episodeSeriesTitle
        self.containerExtension = containerExtension
        self.normalizedStreamKey = normalizedStreamKey
        self.allowsCellular = allowsCellular
        self.providerArtworkURL = providerArtworkURL
        self.groupTitle = groupTitle
        self.parentSeriesStreamID = parentSeriesStreamID
    }
}

/// Wie eine Nutzer-Absicht ausgegangen ist — typisiert, damit die UI ihre eigenen Texte wählt.
///
/// Der Coordinator produziert grundsätzlich keine Zeichenketten: Lokalisierung ist Sache der
/// Oberfläche, und ein Grund, der als fertiger Satz durchs Paket reist, lässt sich weder
/// übersetzen noch anders darstellen.
public enum DownloadActionOutcome: Sendable, Equatable {
    case done
    /// Die Datei wird gerade abgespielt; Löschen würde dem Player den Boden wegziehen.
    case rejectedPlaybackActive
    /// In diesem Zustand ergibt die Absicht nichts — die Zeile fehlt, oder der Übergang ist
    /// nicht vorgesehen.
    case notApplicable
}

public enum DownloadLeaseOutcome: Sendable, Equatable {
    /// Die lokale Datei-URL für den Player. Eine Dateisystem-URL ohne Zugangsdaten — ADR 0002
    /// ist nicht berührt.
    case acquired(URL)
    case unavailable
}
