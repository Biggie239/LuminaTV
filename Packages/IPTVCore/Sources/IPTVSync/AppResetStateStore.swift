import Foundation
import Synchronization

/// Persistierter Reset-Fortschritt. Liegt bewusst **nicht** in der UserDefaults-Domain
/// der App und **nicht** in SwiftData: der Domain-Schritt löscht die Domain, der
/// lokale Schritt die lokalen Tabellen. Ein Marker dort würde den eigenen Fortschritt mitlöschen.
public struct AppResetPersistedState: Sendable, Equatable, Codable {
    public var isRunning: Bool
    public var lastCompletedStep: AppResetStep?
    public var lastFailure: AppResetError?
    /// Installations-Kennung, mit der dieser Marker geschrieben wurde.
    /// Ein wiederhergestellter Marker einer anderen Installation wird ignoriert.
    public var installID: String?
    /// Der Nutzer hat aufgegeben. Der Bestand ist unvollständig, und das bleibt lesbar —
    /// `status()` sagt weiter, wie weit der Lauf kam und woran er scheiterte. Nur
    /// `resumeIfNeeded()` springt nicht mehr an.
    public var abandoned: Bool
    /// An welchem Schritt zuletzt ein Fehler geworfen wurde, und wie oft hintereinander.
    ///
    /// **Gezählt wird an der Schritt-Identität, nicht am Fehlerwert.** Ein Absturz mitten im
    /// Schritt schreibt gar nichts — drei zufällige Abstürze an verschiedenen Stellen lassen
    /// den Zähler also bei 0 und den Fortschritt wachsen, während dreimal derselbe geworfene
    /// Fehler auf 3 zählt. Genau diese Unterscheidung braucht die Oberfläche, um zwischen
    /// „unglücklich" und „hier geht es nicht weiter" zu trennen.
    public var failedStep: AppResetStep?
    public var failureCount: Int
    /// Wofür dieser Lauf läuft (B-743).
    ///
    /// **Additiv, mit `nil`-Fallback.** `nil` heißt Altmarker: ein Lauf, der vor B-743 begonnen
    /// hat. Er läuft die Alt-Folge **ohne** Broadcast — ein Nutzer, der beim Update mitten im
    /// Reset steckt, hat den Schalter nie gesehen, und für ihn eine Nachricht an andere Geräte
    /// zu erfinden wäre eine Zusage größer als sein Auftrag.
    ///
    /// Der Scope steht deshalb im Marker und nicht nur im Arbeitsspeicher: Ein Absturz mitten im
    /// ferngesteuerten Lauf wird beim nächsten Start mit dem richtigen Plan **und der richtigen
    /// Nummer** fortgesetzt.
    public var scope: AppResetScope?
    /// Gesetzt, sobald der Nutzer das Notlöschen (B-886) bestätigt hat — vor der ersten Löschung.
    ///
    /// **Additiv, `nil` für jeden Altmarker.** Ein markierter Zettel gehört ausschließlich
    /// `AppResetEmergencyWipe`; `AppResetEngine` weist ihn ab (`run()`, `resumeIfNeeded()`,
    /// `abandon()`), damit ein markierter Lauf nie eine Nachricht an andere Geräte sendet und nie
    /// objektweise in iCloud löscht.
    public var emergencyWipe: AppResetEmergencyPolicy?

    public static let idle = AppResetPersistedState(
        isRunning: false, lastCompletedStep: nil, lastFailure: nil, installID: nil
    )

    public init(
        isRunning: Bool,
        lastCompletedStep: AppResetStep?,
        lastFailure: AppResetError? = nil,
        installID: String? = nil,
        abandoned: Bool = false,
        failedStep: AppResetStep? = nil,
        failureCount: Int = 0,
        scope: AppResetScope? = nil,
        emergencyWipe: AppResetEmergencyPolicy? = nil
    ) {
        self.isRunning = isRunning
        self.lastCompletedStep = lastCompletedStep
        self.lastFailure = lastFailure
        self.installID = installID
        self.abandoned = abandoned
        self.failedStep = failedStep
        self.failureCount = failureCount
        self.scope = scope
        self.emergencyWipe = emergencyWipe
    }

    /// Eigenes Dekodieren, damit ein **vor** diesen Feldern geschriebener Marker weiter liest.
    /// Ohne das läse `load()` einen laufenden Reset als unlesbar und damit als `.idle` — der
    /// Fortschritt eines Nutzers, der genau während des Updates mittendrin steckt, wäre weg.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isRunning = try container.decode(Bool.self, forKey: .isRunning)
        lastCompletedStep = try container.decodeIfPresent(AppResetStep.self, forKey: .lastCompletedStep)
        lastFailure = try container.decodeIfPresent(AppResetError.self, forKey: .lastFailure)
        installID = try container.decodeIfPresent(String.self, forKey: .installID)
        abandoned = try container.decodeIfPresent(Bool.self, forKey: .abandoned) ?? false
        failedStep = try container.decodeIfPresent(AppResetStep.self, forKey: .failedStep)
        failureCount = try container.decodeIfPresent(Int.self, forKey: .failureCount) ?? 0
        scope = try container.decodeIfPresent(AppResetScope.self, forKey: .scope)
        emergencyWipe = try container.decodeIfPresent(AppResetEmergencyPolicy.self, forKey: .emergencyWipe)
    }
}

public protocol AppResetStateStoring: Sendable {
    func load() throws -> AppResetPersistedState
    func save(_ state: AppResetPersistedState) throws
    func clear() throws
}

/// JSON-Datei unter Application Support, außerhalb von Downloads und Poster-Cache.
///
/// **iOS-Pfad (B-738).** Auf tvOS lebt der Marker im Schlüsselbund
/// (`KeychainAppResetStateStore`); dieser Datei-Store bleibt der unveränderte
/// iOS-Weg, inklusive des handgeschriebenen Decoders für einen laufenden Marker
/// beim Update. Der Ordner ist vom Backup ausgeschlossen. Zusätzlich trägt jeder
/// Marker die Installations-Kennung: Ein fremder Marker (Backup auf einem anderen
/// Gerät) wird ignoriert, nicht ausgeführt.
public struct FileAppResetStateStore: AppResetStateStoring, Sendable {
    public static let directoryName = "de.lokalwerk.iptv.reset"
    public static let fileName = "state.json"

    private let fileURL: URL
    private let installID: String
    private var fileManager: FileManager { .default }

    /// `installID` muss gerätelokal und nicht sicherungsfähig sein — nicht die
    /// UserDefaults-Domain, die der letzte Reset-Schritt löscht. PR 3 nimmt ein
    /// Keychain-Item *ThisDeviceOnly* in einem anderen Service; `identifierForVendor`
    /// ist nur die einmalige Saat, nie eine zweite Quelle.
    public init(fileURL: URL, installID: String) {
        self.fileURL = fileURL
        self.installID = installID
    }

    /// Application Support ist nicht da. In ein temporäres Verzeichnis zu fallen würde den
    /// Marker in einen löschbaren Ordner legen — nach einem Neustart sähe ein halber Reset
    /// aus wie keiner.
    public enum MarkerLocationError: Error, Equatable, Sendable {
        case applicationSupportUnavailable
    }

    public static func productionFileURL(
        fileManager: FileManager = .default
    ) throws -> URL {
        guard let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else {
            throw MarkerLocationError.applicationSupportUnavailable
        }
        return support
            .appending(path: directoryName, directoryHint: .isDirectory)
            .appending(path: fileName)
    }

    /// Blick auf den Zettel ohne Installations-Kennung. Braucht der Start, wenn die
    /// Kennung gerade nicht lesbar ist: Ein *laufender* Zettel darf nicht wie „kein
    /// Reset" aussehen — ein aufgebener oder stiller Zettel darf den Start aber nicht
    /// sperren.
    public enum MarkerFilePeek: Equatable, Sendable {
        case missing
        case running
        case notRunning
        case unreadable
    }

    public static func peekFile(
        at fileURL: URL, fileManager: FileManager = .default
    ) -> MarkerFilePeek {
        let path = fileURL.path(percentEncoded: false)
        guard fileManager.fileExists(atPath: path) else { return .missing }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoded = try JSONDecoder().decode(AppResetPersistedState.self, from: data)
            return decoded.isRunning ? .running : .notRunning
        } catch {
            return .unreadable
        }
    }

    public static func peekProductionFile(fileManager: FileManager = .default) -> MarkerFilePeek {
        guard let url = try? productionFileURL(fileManager: fileManager) else { return .unreadable }
        return peekFile(at: url, fileManager: fileManager)
    }

    /// **Ein Lesefehler ist keine Antwort.** Früher wurde hier jeder Fehler zu `.idle` — damit
    /// war „es liegt kein Marker vor" ununterscheidbar von „ich komme gerade nicht an ihn heran".
    /// Die Folge wäre die schlimmere von beiden: Die App liefe normal weiter, auf einem zur
    /// Hälfte gelöschten Bestand, während der Marker unangetastet auf der Platte liegt.
    ///
    /// Deshalb drei getrennte Ausgänge:
    /// - Datei nicht da → `.idle`. Es gibt nichts fortzusetzen.
    /// - Datei da, aber nicht lesbar (I/O oder beschädigtes JSON) → **wirft**. Der Aufrufer
    ///   soll anhalten, nicht raten. Ein halber Marker auf einem halb gelöschten Bestand
    ///   darf nicht wie „kein Reset" aussehen.
    /// - Lesbar, aber von einer fremden Installation → `.idle`. Ein aus einem fremden
    ///   Backup wiederhergestellter Marker gehört nicht diesem Gerät.
    public func load() throws -> AppResetPersistedState {
        let path = fileURL.path(percentEncoded: false)
        guard fileManager.fileExists(atPath: path) else { return .idle }
        let data = try Data(contentsOf: fileURL)
        let decoded = try JSONDecoder().decode(AppResetPersistedState.self, from: data)
        guard decoded.installID == installID else { return .idle }
        return decoded
    }

    public func save(_ state: AppResetPersistedState) throws {
        let directory = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try excludeFromBackup(directory)
        var stamped = state
        stamped.installID = installID
        let data = try JSONEncoder().encode(stamped)
        try data.write(to: fileURL, options: .atomic)
    }

    public func clear() throws {
        let path = fileURL.path(percentEncoded: false)
        guard fileManager.fileExists(atPath: path) else { return }
        try fileManager.removeItem(at: fileURL)
    }

    private func excludeFromBackup(_ directory: URL) throws {
        let current = try? directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        guard current?.isExcludedFromBackup != true else { return }
        var mutable = directory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try mutable.setResourceValues(values)
    }
}

/// Für Tests und für die Wiederaufnahme-Nachstellung. Kein Dateisystem.
public final class MemoryAppResetStateStore: AppResetStateStoring, Sendable {
    private let box = Mutex(AppResetPersistedState.idle)

    public init() {}

    public func load() -> AppResetPersistedState {
        box.withLock { $0 }
    }

    public func save(_ state: AppResetPersistedState) {
        box.withLock { $0 = state }
    }

    public func clear() {
        box.withLock { $0 = .idle }
    }
}
