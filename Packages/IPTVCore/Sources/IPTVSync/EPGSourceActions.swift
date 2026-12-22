import Foundation
import SwiftData
import Synchronization
import IPTVModels

/// Warum die Fassade eine Handlung nicht ausgeführt hat — bevor sie etwas geändert hat (B-905 PR 6b, Plan §24.15 A-1).
/// Alle anderen Fehler (`EPGSourceError`, `EPGAdoptionError`, `ActivityQuiesced`) reicht sie unverändert weiter.
public enum EPGSourceActionError: Error, Equatable, Sendable {
    /// Der Build bietet die Quellen-Liste nicht an.
    case notOffered
    /// Das Tor „Quellen“ des Jugendschutzes ist inzwischen nicht mehr offen.
    case parentalLocked
    /// Seit dem Auslösen begann ein Reset (auch ein schon wieder freigegebener).
    case interrupted
}

/// **Die frische Prüfung unmittelbar vor der ersten Änderung** (B-905 PR 6b, Plan §24.15 A-1; Vorbild
/// `SourceMutationFunnel` und `ActivityQuiesce`).
///
/// Sie wird **beim Auslösen** gebildet (Reset-Epoche und Jugendschutz-Freigabe des Aufrufers) und von der Schreibstelle
/// **nach jedem Warten** — auf die Sperre der Playlist, auf den Aktor des Repositories — noch einmal befragt. Eine
/// Antwort von vor dem Warten ist wertlos: Der Jugendschutz kann in der Zwischenzeit zugefallen, ein Reset gelaufen sein.
/// Die Freigabe wird auf dem Hauptakteur ausgewertet; die Epoche danach noch einmal, weil dieser Hopp selbst wartet.
struct EPGWriteGuard: Sendable {
    let quiesce: ActivityQuiesce
    let epoch: UInt64
    let proceed: SourceWriteProceed

    static func capture(proceed: @escaping SourceWriteProceed) -> EPGWriteGuard {
        let quiesce = ActivityQuiesce.current
        return EPGWriteGuard(quiesce: quiesce, epoch: quiesce.epoch, proceed: proceed)
    }

    private var isInterrupted: Bool { !quiesce.mayStart() || quiesce.epoch != epoch }

    func require() async throws {
        if isInterrupted { throw EPGSourceActionError.interrupted }
        guard await proceed() else { throw EPGSourceActionError.parentalLocked }
        if isInterrupted { throw EPGSourceActionError.interrupted }
    }
}

extension EPGSourceRepository {
    /// Die gewöhnlichen Handlungen mit Prüfung **auf dem Aktor**: nach dem Warten auf ihn, vor der ersten Änderung.
    /// Zwischen der Prüfung und der Änderung liegt kein `await`.
    func guardedSetEnabled(entryID: UUID, enabled: Bool, writeGuard: EPGWriteGuard) async throws {
        try await writeGuard.require()
        try setEnabled(entryID: entryID, enabled: enabled)
    }

    func guardedReorder(entryIDs: [UUID], writeGuard: EPGWriteGuard) async throws -> Bool {
        try await writeGuard.require()
        return try reorder(entryIDs: entryIDs)
    }

    /// Eine bereits übernommene Quelle an eine Stelle setzen — Zustand lesen und Zeilen einfügen in einem Block.
    func guardedMove(entryID: UUID, position: Int, writeGuard: EPGWriteGuard) async throws -> Bool {
        try await writeGuard.require()
        let live = try settings().liveEntries.map(\.entryID)
        guard live.contains(entryID) else { throw EPGSourceError.unknownSource }
        var ids = live.filter { $0 != entryID }
        ids.insert(entryID, at: min(max(position, 0), ids.count))
        return try reorder(entryIDs: ids)
    }
}

/// **Die eine Schreibstelle der Liste „TV-Programm“** (B-905 PR 6b, Plan §24.2 U4, §24.3, §24.15 A-1/A-4): Jede Handlung
/// der Oberfläche an Quellen und Anbieter-Schaltern geht hierüber — nie an der Fassade vorbei an ein Repository oder den
/// Schlüsselbund.
///
/// **Eine Instanz je Container (A-4):** `shared(container:make:)`. Zwei Fenster, zwei Seiten und beide Handlungen laufen
/// durch dasselbe Repository mit seinem einen seriellen Kontext; die Grenze „höchstens fünf wirksame Quellen“ und die
/// Lebendigkeit werden so in einem Block geprüft und geschrieben, nie von zwei Kontexten gleichzeitig.
///
/// **Übernehmen oder gewöhnlich schreiben** entscheidet die Schreibstelle unter der Sperre der Playlist, nicht der
/// Aufrufer davor (A-4). **Jede Methode** endet bei geschlossenem Schalter sofort mit `notOffered`, bildet vor jedem
/// Warten die Prüfung aus Jugendschutz-Freigabe und Reset-Epoche und lässt sie die Schreibstelle nach dem Warten erneut
/// befragen (A-1). Der Name einer übernommenen Quelle kommt immer lokalisiert von der Oberfläche (B-4).
///
/// Die Formular-Handlungen (Hinzufügen, Name, Adresse, Intervall, Löschen, Abruf) stehen in `EPGSourceActions+Forms.swift`.
public final class EPGSourceActions: Sendable {
    let sources: EPGSourceRepository
    let credentials: any CredentialStoring
    let isAppleTV: Bool
    let isOffered: @Sendable () -> Bool
    /// Der Koordinator dieses Containers für Abruf und Abbruch (B-905 PR 6c); `nil` im Paket ohne Koordinator. Der Aufruf
    /// legt ihn erst an, wenn er gebraucht wird.
    let makeCoordinator: (@Sendable () -> EPGRefreshCoordinator)?
    /// Der Cache desselben Containers: Er trägt das Tor, unter dem ein Adresswechsel den laufenden Auftrag ungültig macht.
    let cache: ChannelCacheRepository

    public init(
        sources: EPGSourceRepository, credentials: any CredentialStoring,
        isAppleTV: Bool = EPGLegacyAdoption.runsOnAppleTV,
        isOffered: @escaping @Sendable () -> Bool = { EPGSourcesReleaseGate.isOfferedInThisBuild },
        coordinator: (@Sendable () -> EPGRefreshCoordinator)? = nil
    ) {
        self.sources = sources
        self.credentials = credentials
        self.isAppleTV = isAppleTV
        self.isOffered = isOffered
        makeCoordinator = coordinator
        cache = ChannelCacheRepository.make(modelContainer: sources.modelContainer)
    }

    /// Der Produktionsweg: Adressspeicher ist der Schlüsselbund dieses Geräts; `coordinator` liefert den Koordinator des
    /// Containers (die App kennt seine Anbieter-Abfrage).
    public static func live(
        container: ModelContainer, credentials: any CredentialStoring,
        isOffered: @escaping @Sendable () -> Bool = { EPGSourcesReleaseGate.isOfferedInThisBuild },
        coordinator: (@Sendable () -> EPGRefreshCoordinator)? = nil
    ) -> EPGSourceActions {
        EPGSourceActions(
            sources: EPGSourceRepository(modelContainer: container, addressStore: EPGAddressStore.live()),
            credentials: credentials, isOffered: isOffered, coordinator: coordinator
        )
    }

    // MARK: - Eine Instanz je Container (A-4)

    /// Die aktuelle Fassade samt Container — nur sie hält das Verzeichnis stark.
    private struct Entry {
        let container: ModelContainer
        let actions: EPGSourceActions
    }

    /// Schwacher Verweis auf eine Fassade, die noch jemand anders hält (ein Fenster, ein laufender Schreibauftrag).
    private final class Known: @unchecked Sendable {
        weak var container: ModelContainer?
        weak var actions: EPGSourceActions?

        init(container: ModelContainer, actions: EPGSourceActions) {
            self.container = container
            self.actions = actions
        }
    }

    private struct Registry {
        var current: Entry?
        var known: [ObjectIdentifier: Known] = [:]
    }

    private static let registry = Mutex(Registry())

    /// Die Fassade dieses Containers; `make` wird nur ausgewertet, wenn es für ihn keine lebende gibt.
    ///
    /// **Eine lebende Fassade je Container (A-4):** Das Verzeichnis hält nur die zuletzt abgerufene stark; ein neuer
    /// Container löst die vorige ab, sodass nach Reset oder Containerwechsel kein alter Container festhängt. Eine
    /// abgelöste Fassade, die noch jemand hält, wird über den schwachen Verweis **wiedergefunden** — ein späterer Zugriff
    /// auf ihren Container erzeugt nie eine zweite neben ihr. Abgelaufene Verweise entfernt dieselbe Sperre.
    public static func shared(container: ModelContainer, make: @autoclosure () -> EPGSourceActions) -> EPGSourceActions {
        registry.withLock { registry in
            registry.known = registry.known.filter { $0.value.container != nil && $0.value.actions != nil }
            let key = ObjectIdentifier(container)
            if let known = registry.known[key], known.container === container, let actions = known.actions {
                registry.current = Entry(container: container, actions: actions)
                return actions
            }
            let actions = make()
            registry.current = Entry(container: container, actions: actions)
            registry.known[key] = Known(container: container, actions: actions)
            return actions
        }
    }

    // MARK: - Lesen

    /// Die Rohfakten über die Adressen dieses Geräts (`EPGSourceRepository.addressSnapshot`); schreibt nichts.
    public func addressSnapshot() async throws -> EPGSourceAddressSnapshot {
        try await sources.addressSnapshot(credentials: credentials)
    }

    // MARK: - Handlungen

    /// Schalter einer Zeile der Liste „Eigene Quellen“. Für eine Altfeld-Zeile (`legacyPlaylist != nil`) ist das die
    /// Handlung, die das Altfeld übernimmt — mit dem lokalisierten Namen der Oberfläche; ist es inzwischen übernommen
    /// (anderes Gerät, anderes Fenster), führt sie nur den Schalter aus.
    public func setEnabled(
        entryID: UUID, enabled: Bool, legacyPlaylist: UUID?, adoptionName: String, proceed: @escaping SourceWriteProceed
    ) async throws {
        guard isOffered() else { throw EPGSourceActionError.notOffered }
        let writeGuard = EPGWriteGuard.capture(proceed: proceed)
        guard let playlist = legacyPlaylist else {
            try await sources.guardedSetEnabled(entryID: entryID, enabled: enabled, writeGuard: writeGuard)
            return
        }
        let outcome = try await adopt(
            playlist: playlist, action: .setEnabled(enabled), name: adoptionName, writeGuard: writeGuard
        )
        if case .alreadyAdopted = outcome {
            try await sources.guardedSetEnabled(
                entryID: EPGLegacyAdoption.entryID(forPlaylist: playlist), enabled: enabled, writeGuard: writeGuard
            )
        }
    }

    /// Anbieter-Schalter einer Playlist. Trägt sie ein nicht übernommenes Marker-Altfeld, übernimmt die Handlung es;
    /// sonst schreibt dieselbe Sperre die gewöhnliche Zeile (A-4).
    public func setProviderEnabled(
        playlist: UUID, enabled: Bool, adoptionName: String, proceed: @escaping SourceWriteProceed
    ) async throws {
        guard isOffered() else { throw EPGSourceActionError.notOffered }
        let writeGuard = EPGWriteGuard.capture(proceed: proceed)
        try await adopt(
            playlist: playlist, action: .setProviderEnabled(enabled), name: adoptionName, writeGuard: writeGuard,
            providerFallback: true
        )
    }

    /// Umsortieren aus der Liste (Ziehen oder „Nach oben/unten“). `.none` schreibt nichts.
    public func reorder(
        _ plan: EPGSourceReorderPlan, adoptionName: String, proceed: @escaping SourceWriteProceed
    ) async throws -> EPGReorderOutcome {
        guard isOffered() else { throw EPGSourceActionError.notOffered }
        let writeGuard = EPGWriteGuard.capture(proceed: proceed)
        switch plan {
        case .none:
            return .unchanged
        case .reorder(let entryIDs):
            return try await sources.guardedReorder(entryIDs: entryIDs, writeGuard: writeGuard) ? .changed : .unchanged
        case .adoptLegacy(let playlist, let position):
            let outcome = try await adopt(
                playlist: playlist, action: .moveTo(position: position), name: adoptionName, writeGuard: writeGuard
            )
            guard case .alreadyAdopted = outcome else { return .changed }
            let moved = try await sources.guardedMove(
                entryID: EPGLegacyAdoption.entryID(forPlaylist: playlist), position: position, writeGuard: writeGuard
            )
            return moved ? .changed : .unchanged
        }
    }

    // MARK: - Übernahme unter den Sperren der Playlist

    /// Dieselbe Sperrenfolge wie `EPGLegacyAdoption.adopt`: `sourceLifecycle` → `syncedUserData`. Das Ergebnis sagt,
    /// ob die Handlung das Altfeld übernommen hat, ob es schon übernommen war oder ob (nur Anbieter) die gewöhnliche
    /// Zeile unter derselben Sperre geschrieben wurde.
    @discardableResult
    func adopt(
        playlist: UUID, action: EPGAdoptionAction, name: String, writeGuard: EPGWriteGuard, providerFallback: Bool = false
    ) async throws -> EPGAdoptionOutcome {
        let credentials = credentials
        var request = EPGAdoptionRequest(
            playlist: playlist, action: action, name: name, isAppleTV: isAppleTV,
            readLegacyAddress: { try EPGLegacyAdoption.legacyAddress(credentialRef: $0, credentials: credentials) }
        )
        request.writeGuard = writeGuard
        request.providerFallback = providerFallback
        let sources = sources
        let final = request
        return try await SourceWriteGate.withExclusiveAccess(sourceID: playlist, on: .sourceLifecycle) {
            try await sources.adoptLegacy(final)
        }
    }
}
