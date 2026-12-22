import Foundation
import IPTVDesignSystem
import IPTVSync

/// Plattformweiche für Peek und Dateischutz (B-738). Aus `AppResetController.swift`
/// gezogen, weil die Datei sonst über das Längenlimit läuft.
func appResetProductionPeek() -> FileAppResetStateStore.MarkerFilePeek {
#if os(tvOS)
    KeychainAppResetStateStore.peekProduction()
#else
    FileAppResetStateStore.peekProductionFile()
#endif
}

/// Baut den Datei-Löscher und schützt dabei **beide** Dateien, die den Reset überleben müssen:
/// den Marker und den Signal-Cursor (B-743).
///
/// Der Konstruktor lehnt jede Wurzel ab, die eine der beiden enthält oder in ihr liegt. Ohne den
/// zweiten Schutz könnte eine künftig hinzugefügte Löschwurzel den Cursor mitnehmen — und ein
/// Gerät ohne Cursor hält jede alte Nachricht für neu.
///
/// `catalogRoots` (Teilmenge von `roots`) sind die Wurzeln, die auch der Aufräum-Weg
/// (`remoteCleanup`) räumt; der Aufrufer weiß, welche das sind.
func makeAppResetFileCleaner(
    roots: [URL], catalogRoots: [URL] = [], location: AppResetMarkerLocation
) throws -> DirectoryTreeReset {
#if os(tvOS)
    DirectoryTreeReset.withoutProtectedFileMarker(roots: roots, catalogRoots: catalogRoots)
#else
    guard let markerURL = location.protectedFileURL,
        let cursorURL = location.protectedCursorFileURL
    else {
        throw AppResetCompositionError.missingMarkerFileURL
    }
    return try DirectoryTreeReset(
        roots: roots, catalogRoots: catalogRoots, protectedURLs: [markerURL, cursorURL]
    )
#endif
}

/// Baut Marker- **und** Cursor-Speicher an EINER Stelle (B-743).
///
/// Beide müssen jeden Reset überleben, beide liegen im selben Verzeichnis bzw.
/// Schlüsselbund-Service. Sie getrennt zu komponieren hieße, dass eines von beiden vergessen
/// werden kann — und ein vergessener Cursor lässt einen ferngesteuerten Reset bei jedem Start
/// wiederkehren. Aus `AppResetController` gezogen, weil die Datei sonst über das Längenlimit
/// läuft.
///
/// `@MainActor`, weil `InstallIdentity.current()` es ist — die Funktion stand vorher im
/// `@MainActor`-Controller und erbte die Isolation von dort.
@MainActor
func makeAppResetMarkerLocation() -> AppResetMarkerLookup {

#if os(tvOS)
    let installID: String
    do {
            installID = try InstallIdentity.current()
    } catch {
            return .identityUnavailable
    }
    let location = AppResetMarkerLocation(
            store: KeychainAppResetStateStore(installID: installID),
            // tvOS: eigener Account im selben Reset-Service. Der Löschlauf räumt service-weit
            // nur den Credentials-Service; dieser bleibt stehen.
            cursorStore: KeychainResetSignalCursorStore(installID: installID),
            protectedFileURL: nil,
            protectedCursorFileURL: nil
    )
#else
    let url: URL
    let cursorURL: URL
    do {
            url = try FileAppResetStateStore.productionFileURL()
            cursorURL = try FileResetSignalCursorStore.productionFileURL()
    } catch {
            return .locationUnavailable
    }
    let installID: String
    do {
            installID = try InstallIdentity.current()
    } catch {
            return .identityUnavailable
    }
    let location = AppResetMarkerLocation(
            store: FileAppResetStateStore(fileURL: url, installID: installID),
            cursorStore: FileResetSignalCursorStore(fileURL: cursorURL, installID: installID),
            protectedFileURL: url,
            protectedCursorFileURL: cursorURL
    )
#endif
    return .ready(location)
}

/// Reset-Teilnehmer für den Poster-Cache (B-817): wartet einen bereits
/// laufenden Schreibvorgang ab, bevor der Reset das Verzeichnis löscht und zählt. Die Engine
/// ruft die Teilnehmer nach dem Schließen der Sperre — genau die Reihenfolge, die
/// `PosterDiskStore.waitForInFlightWrite` voraussetzt. Der Adapter lebt in der App, weil das
/// Design-Modul nicht an `IPTVSync` hängt.
struct PosterDiskStoreResetBarrier: AppResetQuiesceParticipating {
    func cancelInFlightWork() async {
        await PosterDiskStore.shared.waitForInFlightWrite()
    }
}
