import CoreData
import Foundation

/// Ergebnis der Probe „nur den lokalen Store öffnen" (B-871).
public enum LocalStoreProbe: Sendable, Equatable {
    /// Der lokale Store öffnet — der Fehler liegt anderswo (synchronisierter Teil, CloudKit,
    /// Berechtigungen).
    case opens
    /// Der lokale Store öffnet nicht. `code` ist der numerische Fehlercode (kein Freitext).
    case fails(code: Int)
    /// Die Probe wurde nicht ausgeführt oder ist nicht belastbar.
    case unknown
}

/// Wem ein gescheiterter Containerstart zugeschrieben wird.
public enum StoreLoadBlame: String, Sendable, Equatable {
    case local
    case notLocal
    case unknown
}

/// Die Fehlerdomäne als geschlossene Aufzählung: `NSError.domain` ist
/// Freitext und kann einen Pfad tragen — ins öffentliche Protokoll darf nur ein fester Wert.
public enum StoreErrorDomain: String, Sendable, Equatable {
    case swiftData, cocoa, sqlite, posix, other

    public init(_ domain: String) {
        switch domain {
        case "SwiftData.SwiftDataError": self = .swiftData
        case NSCocoaErrorDomain: self = .cocoa
        case NSSQLiteErrorDomain: self = .sqlite
        case NSPOSIXErrorDomain: self = .posix
        default: self = .other
        }
    }
}

/// Ein gescheiterter Containerstart, reduziert auf das, was strukturell keinen Pfad tragen kann:
/// eine feste Domänen-Kategorie und Zahlencodes (ADR 0002).
public struct StoreLoadFailure: Sendable, Equatable {
    public let blame: StoreLoadBlame
    public let domain: StoreErrorDomain
    public let code: Int
    /// Code des ersten verschachtelten Fehlers (`NSUnderlyingErrorKey`), falls vorhanden.
    public let underlyingCode: Int?

    public init(
        blame: StoreLoadBlame, domain: StoreErrorDomain, code: Int, underlyingCode: Int? = nil
    ) {
        self.blame = blame
        self.domain = domain
        self.code = code
        self.underlyingCode = underlyingCode
    }

    /// Reine Zuordnung — ohne Seiteneffekt, damit testbar.
    public static func classify(error: any Error, probe: LocalStoreProbe) -> StoreLoadFailure {
        let nsError = error as NSError
        let underlying = (nsError.userInfo[NSUnderlyingErrorKey] as? NSError)?.code
        let blame: StoreLoadBlame
        switch probe {
        case .fails: blame = .local
        case .opens: blame = .notLocal
        case .unknown: blame = .unknown
        }
        return StoreLoadFailure(
            blame: blame, domain: StoreErrorDomain(nsError.domain), code: nsError.code,
            underlyingCode: underlying
        )
    }

    /// Führt die Probe aus und ordnet zu. Blockierend — nicht auf dem MainActor aufrufen.
    public static func diagnose(error: any Error) -> StoreLoadFailure {
        classify(error: error, probe: ModelContainerFactory.probeLocalStore())
    }

    /// Schreibt `store-load-failed attempt= blame= code= sync=` ins Protokoll — nur Codes und Enums.
    public func log(attempt: Int, syncEnabled: Bool) {
        Log.storeBootstrap.error(
            """
            store-load-failed attempt=\(attempt, privacy: .public) \
            blame=\(blame.rawValue, privacy: .public) \
            domain=\(domain.rawValue, privacy: .public) code=\(code, privacy: .public) \
            underlying=\(underlyingCode ?? 0, privacy: .public) \
            sync=\(syncEnabled, privacy: .public)
            """
        )
    }
}

/// Wann der Knopf „Zwischenspeicher neu aufbauen" erscheint (Nutzerentscheide 1–3, B-871).
public enum StoreRecoveryPolicy {
    /// - Parameters:
    ///   - blame: Zuordnung aus der Probe.
    ///   - failedRetries: Wie oft „Erneut versuchen" schon gescheitert ist.
    ///   - probeReliable: `false`, wenn die Probe als unzuverlässig erklärt wurde (Gate-Ergebnis) —
    ///     dann erscheint der Knopf nach einem gescheiterten Wiederholen immer.
    public static func offersRebuild(
        blame: StoreLoadBlame, failedRetries: Int, probeReliable: Bool
    ) -> Bool {
        guard failedRetries >= 1 else { return false }
        guard probeReliable else { return true }
        // `.unknown` bei verlässlicher Probe heißt: keine Schuld belegt — nichts löschen.
        return blame == .local
    }
}
