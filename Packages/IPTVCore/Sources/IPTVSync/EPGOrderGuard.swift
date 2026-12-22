import Foundation
import SwiftData

/// **Ansatzpunkte der Auftragsprüfung** (B-905, Plan §7.2, Fehlerklasse B).
///
/// Drei Stellen, an denen ein Schreibvorgang auf einen EPG-Bestand seinen Auftrag prüft:
///
/// - `admitAttempt`: **Anmelden** unter dem Quellen-Tor, **vor** dem Lesen der Adresse. Bei `false`
///   wird weder Versuchszeit noch Kennung geschrieben.
/// - `admitMarker`: unmittelbar **vor dem Marker**, innerhalb von `withProgrammeGenerationSwap`.
///   Bei `false` wird die Generation verworfen, der alte Stand bleibt sichtbar.
/// - `admitFailureWord`: unmittelbar **vor dem Schreiben eines Fehlerworts**. Bei `false` bleibt
///   das Wort ungeschrieben.
///
/// Alle drei laufen synchron: Der Umschwenk ist es auch (keine Unterbrechung mittendrin), und die
/// Prüfung gehört an die Schreibstelle, nicht an den Auslöser.
///
/// Produktiv gibt es genau eine Umsetzung, `EPGOrderCheck` (die echte Prüfung über einen frischen
/// Kontext). Die übrigen sind Testattrappen.
protocol EPGOrderGuard: Sendable {
    func admitAttempt(_ order: EPGOrder) throws -> Bool
    func admitMarker(_ order: EPGOrder) throws -> Bool
    func admitFailureWord(_ order: EPGOrder) throws -> Bool
}

/// **Die echte Auftragsprüfung** (Plan §7.2): Jeder Ansatzpunkt liest über einen **frischen**
/// Kontext desselben Containers — so sieht die Prüfung eben aus iCloud eingetroffene Zeilen und die
/// zuletzt gespeicherte Auftragskennung, nie den Zwischenstand eines Aktors.
///
/// Marker und Fehlerwort prüfen **dasselbe** (`EPGOrder.isStillValid`); das Anmelden prüft alles
/// außer dem Kennungsvergleich, weil die eigene Kennung erst danach geschrieben wird.
struct EPGOrderCheck: EPGOrderGuard {
    let modelContainer: ModelContainer
    /// Adressspeicher (B-905 PR 4, „Erst Quelle laden") und Lese-Naht — gesetzt von `orderLookup`.
    let lookup: EPGOrderLookup

    /// Der Adressspeicher ist Pflicht: Ohne ihn fiele die Stellvertreter-Sperre an der Schreibstelle
    /// stillschweigend weg.
    init(modelContainer: ModelContainer, addresses: any EPGAddressStoring,
         beforeChangeRowRead: (@Sendable () throws -> Void)? = nil) {
        self.modelContainer = modelContainer
        lookup = EPGOrderLookup(addresses: addresses, beforeChangeRowRead: beforeChangeRowRead)
    }

    func admitAttempt(_ order: EPGOrder) throws -> Bool {
        try order.isAdmissible(in: ModelContext(modelContainer), lookup: lookup)
    }

    func admitMarker(_ order: EPGOrder) throws -> Bool {
        try order.isStillValid(in: ModelContext(modelContainer), lookup: lookup)
    }

    func admitFailureWord(_ order: EPGOrder) throws -> Bool {
        try order.isStillValid(in: ModelContext(modelContainer), lookup: lookup)
    }
}

/// Der Wächter, der alles zulässt — **nur für Tests.** Er prüft nichts; ein Produktivaufrufer
/// bekommt ihn nicht (produktiv: `EPGOrderCheck`).
struct EPGOrderGuardAlwaysValid: EPGOrderGuard {
    func admitAttempt(_ order: EPGOrder) throws -> Bool { true }
    func admitMarker(_ order: EPGOrder) throws -> Bool { true }
    func admitFailureWord(_ order: EPGOrder) throws -> Bool { true }
}

/// Der Auftrag ist überholt: Ein neuerer Lauf, eine Änderung oder eine Löschung hat ihn ungültig
/// gemacht. Kein Fehler des Abrufs — und deshalb **kein** Fehlerwort.
struct EPGOrderSuperseded: Error, Equatable {}

extension ChannelCacheRepository {
    /// Die echte Auftragsprüfung auf dem Container dieses Repositories.
    nonisolated var orderCheck: EPGOrderCheck {
        EPGOrderCheck(
            modelContainer: modelContainer, addresses: epgAddresses,
            beforeChangeRowRead: changeRowReadProbe.withLock { $0 }
        )
    }

    /// Dieselben Eingaben für die Lesungen außerhalb der Prüfung (Vorentscheidung, Räumen, Anmelden).
    nonisolated var orderLookup: EPGOrderLookup { orderCheck.lookup }
}
