import Foundation
import os

/// **Marke „App bereit"** (B-874, Code-Audit Paket 6): der eine Zeitpunkt je Prozess, an dem die
/// Startseite zum ersten Mal steht — mit Inhalt oder mit ihrem Leerzustand.
///
/// Ohne diese Marke maß eine Startzeit-Messung nur bis zum ersten Bild, also bis zum Splash oder
/// zum leeren Rahmen. Die Marke erscheint in Instruments als Signpost-Ereignis `AppReady`
/// (Subsystem `de.lokalwerk.iptv`, Kategorie `Startup`) und zusätzlich als eine Protokollzeile
/// `app-ready reason=<grund> ms=<seit Prozessstart>` im Muster von `playback-start`.
///
/// In allen Builds aktiv: Ein Signpost-Ereignis kostet ohne laufende Aufzeichnung praktisch nichts,
/// und gemessen wird sinnvoll gerade der Release-Build. Die Zeile enthält nur Grund und Dauer,
/// keine Inhalte (ADR 0002).
///
/// **Genau einmal je Prozess, und erst sichtbar fertig:** Die Startseite fragt bei jeder
/// Änderung ihrer Lage `reason(for:)`; gemeldet wird beim ersten „ja". Nicht unter Splash,
/// Einführung, Import- oder Wechsel-Vollbild, nicht vor dem fertigen ersten Aufbau und nicht im
/// vorläufigen Leerzustand des Testdaten-Modus.
public final class AppReadyMarker: Sendable {
    public enum Reason: String, Sendable {
        /// Die Startseite zeigt ihre Reihen (erster abgeschlossener Aufbau mit Quelle).
        case content
        /// Es gibt keine Quelle; die Startseite zeigt ihren Leerzustand.
        case emptyState
    }

    public static let shared = AppReadyMarker()

    private let hasFired = OSAllocatedUnfairLock(initialState: false)
    private let signposter = OSSignposter(subsystem: "de.lokalwerk.iptv", category: "Startup")
    private let logger = Logger(subsystem: "de.lokalwerk.iptv", category: "Startup")

    /// Intern, damit produktiv nur `shared` existiert; Tests bauen eigene Instanzen.
    init() {}

    /// Meldet die Bereitschaft. Gibt `true` zurück, wenn dies die erste Meldung dieses Prozesses
    /// war, sonst `false` (dann passiert nichts).
    @discardableResult
    public func markReady(_ reason: Reason, now: Date = Date(), processStart: Date? = ProcessStartTime.current()) -> Bool {
        let isFirst = hasFired.withLock { fired in
            guard !fired else { return false }
            fired = true
            return true
        }
        guard isFirst else { return false }

        signposter.emitEvent("AppReady", "\(reason.rawValue, privacy: .public)")
        if let milliseconds = Self.elapsedMilliseconds(from: processStart, to: now) {
            logger.info("app-ready reason=\(reason.rawValue, privacy: .public) ms=\(milliseconds, privacy: .public)")
        } else {
            logger.info("app-ready reason=\(reason.rawValue, privacy: .public) ms=unbekannt")
        }
        return true
    }

    /// Ganze Millisekunden zwischen Prozessstart und Meldung. `nil`, wenn der Start unbekannt ist
    /// oder nach der Meldung läge (verstellte Uhr) — dann lieber keine Zahl als eine falsche.
    static func elapsedMilliseconds(from start: Date?, to now: Date) -> Int? {
        guard let start else { return nil }
        let interval = now.timeIntervalSince(start)
        guard interval >= 0, interval.isFinite else { return nil }
        return Int((interval * 1_000).rounded(.down))
    }
}

/// Was die Startseite über sich weiß, wenn sie fragt, ob sie „bereit" melden darf.
public struct AppReadinessInputs: Equatable, Sendable {
    /// Der App-Baum ist freigegeben: kein Splash, keine Einführung, kein Zurücksetzen darüber
    /// (`AppEntryView` sperrt den Baum darunter nur, er ist aber schon montiert).
    public var isInteractive: Bool
    /// Ein Vollbild verdeckt die Startseite: Import-Fortschritt oder Quellenwechsel.
    public var isCoveredByOverlay: Bool
    public var hasSources: Bool
    /// Der erste Aufbau der Startseite ist vollständig: Reihen samt Bühne fertig und der
    /// Entdecken-Lauf abgeschlossen.
    public var hasCompletedFirstBuild: Bool
    /// Nur Testdaten-Modus: Die Demo-Quelle wird gerade angelegt; der Leerzustand ist vorläufig.
    public var isAwaitingSeed: Bool

    public init(
        isInteractive: Bool, isCoveredByOverlay: Bool, hasSources: Bool,
        hasCompletedFirstBuild: Bool, isAwaitingSeed: Bool
    ) {
        self.isInteractive = isInteractive
        self.isCoveredByOverlay = isCoveredByOverlay
        self.hasSources = hasSources
        self.hasCompletedFirstBuild = hasCompletedFirstBuild
        self.isAwaitingSeed = isAwaitingSeed
    }
}

/// Merkt sich, ob ein **vollständiger** Aufbau der Startseite schon mit abgeschlossenen
/// Entdecken-Daten gelaufen ist.
///
/// Reihen-Aufbau und Entdecken-Lauf sind getrennte Aufgaben. Ein früher Aufbau kann mit leeren
/// Entdecken-Sektionen fertig werden, bevor Entdecken zum ersten Mal abschließt; danach stößt der
/// neue Entdecken-Stand einen weiteren Aufbau an. Zählen darf erst dieser. Deshalb trägt jeder
/// Aufbau den Entdecken-Stand mit, den er **beim Start** gesehen hat; fertig ist die Startseite
/// erst, wenn ein nicht abgebrochener Aufbau mit mindestens einem abgeschlossenen Entdecken-Lauf
/// zu Ende gelaufen ist.
public struct HomeBuildReadiness: Equatable, Sendable {
    public private(set) var completedBuildDiscoverRuns: UInt64 = 0

    public init() {}

    /// Ein Aufbau ist bis zum Ende gelaufen; `discoverRunsAtStart` ist
    /// `DiscoverLoadEpoch.completedRuns` zum Zeitpunkt seines Starts.
    public mutating func buildFinished(discoverRunsAtStart: UInt64) {
        completedBuildDiscoverRuns = max(completedBuildDiscoverRuns, discoverRunsAtStart)
    }

    /// Mindestens ein vollständiger Aufbau hat abgeschlossene Entdecken-Daten verarbeitet.
    public var isComplete: Bool { completedBuildDiscoverRuns > 0 }
}

extension AppReadyMarker {
    /// Darf jetzt „bereit" gemeldet werden, und mit welchem Grund? `nil` heißt: noch nicht.
    /// Sichtbar muss die Startseite sein (freigegeben, nichts darüber), und mit Quelle zählt erst
    /// der vollständige erste Aufbau — nicht schon das erste Bild der Reihen.
    public static func reason(for inputs: AppReadinessInputs) -> Reason? {
        guard inputs.isInteractive, !inputs.isCoveredByOverlay else { return nil }
        if inputs.hasSources {
            return inputs.hasCompletedFirstBuild ? .content : nil
        }
        return inputs.isAwaitingSeed ? nil : .emptyState
    }
}

/// Startzeit des eigenen Prozesses laut Kernel (`sysctl`, `KERN_PROC_PID`). Das ist der Zeitpunkt,
/// ab dem auch Instruments' „App Launch" zählt — nicht erst der Aufruf des App-Einstiegs.
public enum ProcessStartTime {
    public static func current() -> Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        let result = mib.withUnsafeMutableBufferPointer { buffer in
            sysctl(buffer.baseAddress, u_int(buffer.count), &info, &size, nil, 0)
        }
        guard result == 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        guard start.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
    }
}
