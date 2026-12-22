#if DEBUG
import Foundation
import SwiftData
import IPTVSync

/// Nur DEBUG, nur für UI-Tests (B-871): Der UI-Test-Runner ist ein eigener Prozess und kann nicht in
/// den Container der App schreiben. Deshalb legt die App den Fehlerfall auf Wunsch selbst an.
///
/// Auslöser ist ausschließlich das Startargument `-UITestCorruptStore local` bzw.
/// `-UITestCorruptStore synced`; jeder andere Wert tut nichts. Der Block steht nicht im Release-Build: kein
/// Argument-String, kein Code. Das Onboarding überspringt der Test mit `-hasCompletedOnboarding YES`
/// (`@AppStorage` liest dieselbe Argument-Domain) — dafür ist hier nichts nötig.
///
/// **Zerstört die Nutzerdaten des Simulators:** Beide Stores werden vorher gelöscht, damit der
/// Ausgangszustand reproduzierbar ist (nur der gewählte ist danach beschädigt).
enum UITestStoreFixture {
    /// Die beiden zulässigen Modi. Alles andere — fehlender Wert, Tippfehler — tut nichts.
    enum Mode: String {
        case local, synced
    }

    static let argument = "-UITestCorruptStore"

    /// Liest den Modus **nur aus den Startargumenten**, nie aus `UserDefaults`:
    /// Dort läge auch ein gespeicherter Wert gleichen Namens, und der löste den Helfer dann ohne
    /// Startargument aus.
    static func requestedMode(in arguments: [String]) -> Mode? {
        guard let index = arguments.firstIndex(of: argument),
              arguments.indices.contains(index + 1) else { return nil }
        return Mode(rawValue: arguments[index + 1])
    }

    /// Muss vor dem ersten Ladeversuch laufen — seit B-886 am App-Einstieg vor der Zettel-Prüfung,
    /// nicht mehr in `AppBootstrapView`: Dort liefe sie nach jedem Neuaufbau des Baums erneut und
    /// beschädigte den gerade frisch angelegten Store wieder. Ohne gültiges Argument kehrt sie
    /// **vor jedem Dateizugriff** zurück.
    static func prepareIfRequested() {
        guard let mode = requestedMode(in: ProcessInfo.processInfo.arguments) else { return }
        prepare(
            mode,
            local: ModelContainerFactory.makeLocalConfiguration().url,
            // Der Pfad hängt nur am Namen; `.none` vermeidet jeden CloudKit-Bezug beim Ableiten.
            synced: ModelConfiguration("synced", cloudKitDatabase: .none).url
        )
    }

    /// Löscht beide Store-Familien (reproduzierbarer Ausgangszustand) und beschädigt den gewählten.
    static func prepare(_ mode: Mode, local: URL, synced: URL) {
        for url in [local, synced] { removeFamily(of: url) }
        let target = mode == .local ? local : synced
        try? FileManager.default.createDirectory(
            at: target.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        // Zufallsbytes statt SQLite-Kopf: Die Datei ist garantiert keine lesbare Datenbank.
        let garbage = Data((0..<4096).map { _ in UInt8.random(in: .min ... .max) })
        try? garbage.write(to: target)
    }

    private static func removeFamily(of url: URL) {
        let path = url.path(percentEncoded: false)
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: path + suffix)
        }
    }
}

/// Nur DEBUG, nur für UI-Tests (B-886): legt einen **unterbrochenen Reset** an, damit der Test die
/// Karte „Die App-Daten lassen sich nicht öffnen" erreicht. Zusammen mit `-UITestCorruptStore`.
///
/// Startargument `-UITestInterruptedReset local|cloud|flagged`:
/// - `local`: laufender Zettel eines lokalen Resets (`.ownLocal`), nach dem ersten Schritt;
/// - `cloud`: dasselbe für einen Reset mit iCloud-Löschung (`.own`);
/// - `flagged`: lokaler Zettel, auf dem schon ein Notlöschen begonnen hat.
/// Jeder andere Wert tut nichts. Ein vorhandener Zettel wird überschrieben — auf dem Apple TV
/// liegt er im Schlüsselbund und überlebt sonst eine Neuinstallation.
enum UITestInterruptedResetFixture {
    enum Mode: String {
        case local, cloud, flagged
    }

    static let argument = "-UITestInterruptedReset"

    /// Nur aus den Startargumenten, nie aus `UserDefaults` (Lehre aus #648).
    static func requestedMode(in arguments: [String]) -> Mode? {
        guard let index = arguments.firstIndex(of: argument),
              arguments.indices.contains(index + 1) else { return nil }
        return Mode(rawValue: arguments[index + 1])
    }

    static func state(for mode: Mode) -> AppResetPersistedState {
        switch mode {
        case .local:
            AppResetPersistedState(isRunning: true, lastCompletedStep: .disableCloudSync, scope: .ownLocal)
        case .cloud:
            AppResetPersistedState(
                isRunning: true, lastCompletedStep: .deleteSynced,
                scope: .own(broadcastWipesDeviceState: false)
            )
        case .flagged:
            AppResetPersistedState(
                isRunning: true, lastCompletedStep: .disableCloudSync, scope: .ownLocal,
                emergencyWipe: .forInterruptedRun(scope: .ownLocal)
            )
        }
    }

    /// Muss vor `AppResetController.checkMarkerAtStart()` laufen.
    @MainActor
    static func prepareIfRequested() {
        guard let mode = requestedMode(in: ProcessInfo.processInfo.arguments),
              case .ready(let location) = makeAppResetMarkerLocation() else { return }
        try? location.store.save(state(for: mode))
    }
}

/// **Testdaten-Modus für Messungen im Simulator** (B-874, Code-Audit Paket 6; Nutzerentscheide
/// 2026-11-14: Online-Demo-Playlist, nur Debug, nur Simulator).
///
/// Startargument `-LuminaTestData demo`. Dann gilt **für diesen Start**:
/// - iCloud-Sync aus (`CloudKitSyncPreference.syncDisabledKey`) — damit auch der Geräteabgleich,
///   der denselben Schalter liest;
/// - Einführung übersprungen (`OnboardingGate.completedKey`);
/// - hat die App noch keine Quelle, legt sie die Demo-Playlist an und startet deren Import über
///   denselben Weg wie das Formular (`AddSourceService` → `ImportFlowController`).
///
/// Beide Schalter landen nur in der flüchtigen Argument-Domain von `UserDefaults` — nichts davon
/// wird gespeichert; der nächste Start ohne Argument verhält sich wie vorher.
///
/// **Nur im Simulator** (Nutzerentscheid): Jeder Simulator hat seinen eigenen App-Speicher ohne
/// echte Nutzerdaten. Auf Geräten gibt es den Modus nicht — dort lägen Demo-Quelle und
/// Schlüsselbund-Eintrag im echten Bestand und würden beim nächsten Start mit Sync hochgeladen.
/// Der Block steht wie der Rest der Datei nicht im Release-Build.
enum TestDataMode {
    static let argument = "-LuminaTestData"
    static let demoPlaylistURL = "https://www.buildingvibes.de/luminatv-demo-playlist.m3u"

    /// Liest den Modus **nur aus den Startargumenten**, nie aus `UserDefaults` (Lehre aus #648).
    static func isRequested(in arguments: [String]) -> Bool {
        guard let index = arguments.firstIndex(of: argument),
              arguments.indices.contains(index + 1) else { return false }
        return arguments[index + 1] == "demo"
    }

    static var isActive: Bool {
        #if targetEnvironment(simulator)
        isRequested(in: ProcessInfo.processInfo.arguments)
        #else
        false
        #endif
    }

    /// Muss vor dem ersten Lesen der Schalter laufen — am App-Einstieg, vor dem Einfrieren des
    /// Sync-Modus (`CloudKitSyncPreference.activeSyncEnabled`) und vor `@AppStorage`.
    static func applyLaunchDefaultsIfRequested(defaults: UserDefaults = .standard) {
        guard isActive else { return }
        var domain = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        domain[CloudKitSyncPreference.syncDisabledKey] = true
        domain[OnboardingGate.completedKey] = true
        defaults.setVolatileDomain(domain, forName: UserDefaults.argumentDomain)
    }

    /// Legt die Demo-Quelle an, wenn noch keine Quelle existiert, und startet ihren Import.
    @MainActor
    static func seedIfRequested(container: ModelContainer, importController: ImportFlowController) async {
        guard isActive else { return }
        let repository = SourceRepository.make(modelContainer: container)
        do {
            guard try await repository.count() == 0 else { return }
            guard let secret = M3UCredentialPayload.secretData(playlistURL: demoPlaylistURL, epgOverrideURL: nil) else { return }
            let service = AddSourceService(repository: repository, store: SourceCredentialStore.live())
            let id = try await service.addSource(kind: .m3uURL, displayName: "Demo", secret: secret)
            if let snapshot = try await repository.source(id: id) {
                importController.start(source: snapshot, container: container)
            }
        } catch {
            Log.testData.error("testdaten-seed fehlgeschlagen: \(String(describing: type(of: error)), privacy: .public)")
        }
    }
}
#endif
