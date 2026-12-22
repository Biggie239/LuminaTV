import Foundation
import SwiftData
import IPTVModels

/// Die Handlung des Nutzers, mit der das Altfeld einer Playlist übernommen wird (B-905 PR 4,
/// Plan §5.2). Jede Handlung am Eintrag „XMLTV-Adresse von ‹Playlist›" oder am Anbieter-Schalter
/// seiner Playlist löst die Übernahme aus — und fügt im selben Speichervorgang ihre eigene Zeile ein.
public enum EPGAdoptionAction: Sendable, Equatable {
    case rename(String)
    /// „Adresse eingeben" oder ändern; mit fehlender Adresse am Gerät der einzige Weg außer Löschen.
    case setAddress(String)
    case setEnabled(Bool)
    case setInterval(hours: Int)
    /// Neue Stelle in der Liste (null-basiert, begrenzt auf die Listenlänge).
    case moveTo(position: Int)
    case delete
    /// Anbieter-EPG der **Playlist** ein- oder ausschalten.
    case setProviderEnabled(Bool)
    case setProviderInterval(hours: Int)
}

public enum EPGAdoptionResult: Sendable, Equatable {
    /// Diese Handlung hat das Altfeld übernommen.
    case adopted(entryID: UUID)
    /// Es gab die Quelle schon (andere Handlung, anderes Gerät, zweiter Lauf); die Handlung ist normal
    /// ausgeführt worden.
    case alreadyAdopted(entryID: UUID)
}

public enum EPGAdoptionError: Error, Equatable, Sendable {
    /// Die Playlist trägt kein Marker-Altfeld (`epgOverrideSetAt` fehlt): nichts zu übernehmen. Das ist
    /// auch der Ausgang, wenn eine 1.4-App den Marker vor der Übernahme gelöscht hat (A29) und für ein
    /// Altfeld nur auf dem Apple TV (E3 a): Es bleibt an seine Playlist gebunden.
    case noLegacyField
    case unknownPlaylist
    /// Die Adresse liegt auf diesem Gerät nicht (mehr) in der Nutzlast: Alle Handlungen außer Löschen und
    /// „Adresse eingeben" sind gesperrt (Plan §5.2).
    case addressMissingOnDevice
    /// Apple TV übernimmt ein Marker-Altfeld nur durch Löschen — „Am iPhone oder iPad ändern": Seine
    /// Adresse käme auf den anderen Geräten nie an.
    case blockedOnAppleTV
    /// Das Secret war vorübergehend nicht lesbar. Nicht als „Adresse fehlt" deuten.
    case credentialUnavailable
}

/// Eingaben der Übernahme im Repository.
///
/// **Was die Übernahme begründet, wird unter dem Tor gelesen**: Playlist-Zeile,
/// Referenz und Nutzlast bestimmt erst `adoptLegacy` unter `SourceWriteGate.syncedUserData`. Der Auftrag
/// trägt deshalb keine Adresse, sondern nur die Funktion, die sie zur dort gelesenen Referenz liefert.
struct EPGAdoptionRequest: Sendable {
    let playlist: UUID
    let action: EPGAdoptionAction
    /// Anzeigename der neuen Quelle; `nil` = „XMLTV-Adresse von ‹Playlist›".
    let name: String?
    let isAppleTV: Bool
    /// Liest die gültige Altadresse zur Referenz der Playlist — nebenwirkungsfrei (`peek`). `nil` =
    /// bestätigt fehlend; ein Lesefehler wirft (`EPGAdoptionError.credentialUnavailable`).
    let readLegacyAddress: @Sendable (_ credentialRef: UUID?) throws -> String?
    /// Frische Prüfung von Jugendschutz-Freigabe und Reset-Epoche unmittelbar vor der ersten Änderung, **unter dem Tor**
    /// (B-905 PR 6b, A-1). `nil` auf dem Weg ohne Fassade (`EPGLegacyAdoption.adopt`).
    var writeGuard: EPGWriteGuard?
    /// Nur für den Anbieter-Schalter (A-4): Gibt es nichts zu übernehmen — kein Marker-Altfeld, keine M3U-Zeile — oder ist
    /// die Quelle schon übernommen, schreibt **dieselbe Sperre** die gewöhnliche Anbieter-Zeile. Die Entscheidung
    /// „übernehmen oder gewöhnlich“ fällt so nie vor einer Sperre und das Schreiben nach ihr.
    var providerFallback = false
}

enum EPGAdoptionOutcome: Sendable, Equatable {
    case adopted(UUID)
    case alreadyAdopted
    /// Nur mit `providerFallback`: Die gewöhnliche Anbieter-Zeile wurde unter derselben Sperre geschrieben.
    case wroteOrdinary
}

extension EPGSourceRepository {
    /// **Die Übernahme, ein Speichervorgang** (Plan §5.2): neue Fassung(en) schreiben, danach in
    /// **einem** Speichervorgang die `adopt`-Zeile (Zähler 0, abgeleitete `entryID`) und die Zeile(n) der
    /// Handlung einfügen. Scheitert das, werden genau die eben geschriebenen Fassungen gelöscht
    /// (`insertWithNewAddressVersions`); eine fremde Fassung derselben Quelle bleibt.
    ///
    /// Läuft unter dem Nutzerdaten-Tor der Playlist: Eine zweite, gleichzeitige Übernahme derselben
    /// Playlist sieht danach die Quelle (`alreadyAdopted`) und führt nur ihre Handlung aus — so
    /// entstehen aus zwei parallelen Läufen auf diesem Gerät nie zwei Quellen. Über Geräte hinweg
    /// entstehen zwei `adopt`-Zeilen derselben `entryID`, und `fold` macht daraus eine Quelle (A1).
    ///
    /// **Nur der Nutzer löst das aus:** Aufrufer ist ausschließlich `EPGLegacyAdoption.adopt` (A14). Der
    /// Aufrufer hält dabei `SourceWriteGate.sourceLifecycle` der Playlist: Ein laufendes
    /// Update des Schreibtrichters samt möglicher Rücknahme liegt damit ganz vor oder ganz nach dieser Lesung.
    func adoptLegacy(_ request: EPGAdoptionRequest) async throws -> EPGAdoptionOutcome {
        try await SourceWriteGate.withExclusiveAccess(sourceID: request.playlist, on: .syncedUserData) {
            // A-1: als Erstes nach dem Warten auf die Sperre, noch vor jedem Lesen. Zwischen dieser Prüfung und dem
            // Einfügen liegt kein `await` (Existenz, Zustand, Fassung, Zeilen sind ein synchroner Block).
            try await request.writeGuard?.require()
            do { try requireSourceExists(request.playlist, in: modelContext) } catch ImportError.sourceRemoved {
                throw EPGAdoptionError.unknownPlaylist
            }
            let state = try settings()
            if state.adoptedPlaylistIDs.contains(request.playlist) {
                guard request.providerFallback else { return .alreadyAdopted }
                return try writeOrdinaryProvider(request, state: state)
            }
            // Unter dem Tor: die **maßgebliche** Playlist-Zeile (`SourceRepository.authoritativeRow`), ihr
            // Marker, ihre Referenz und die Nutzlast dazu — alles aus derselben Zeile, nie der Schnappschuss des
            // Aufrufers. Löschen braucht keine Adresse.
            let row = try authoritativePlaylistRow(request.playlist)
            let hasLegacyField = row.epgOverrideSetAt != nil
            if hasLegacyField, request.isAppleTV, request.action != .delete { throw EPGAdoptionError.blockedOnAppleTV }
            guard hasLegacyField, row.kind == .m3uURL else {
                guard request.providerFallback else { throw EPGAdoptionError.noLegacyField }
                return try writeOrdinaryProvider(request, state: state)
            }
            let address = request.action == .delete ? nil : try request.readLegacyAddress(row.credentialRef)

            let entryID = EPGLegacyAdoption.entryID(forPlaylist: request.playlist)
            let plan = try AdoptionPlan(
                request: request, playlistName: row.displayName, legacyAddress: address,
                state: state, entryID: entryID, now: clock()
            )
            if plan.addresses.isEmpty {
                try insert(plan.rows(versions: []))
            } else {
                try insertWithNewAddressVersions(entryID: entryID, addresses: plan.addresses) { plan.rows(versions: $0) }
            }
            if request.action == .delete {
                do { try addressStore.deleteAll(entryID: entryID) } catch { logQuietFailure(error, "epg-adopt-delete-all") }
            }
            return .adopted(entryID)
        }
    }

    /// Die gewöhnliche Anbieter-Zeile, geschrieben unter dem Tor und der Prüfung von `adoptLegacy`. Nur der
    /// Anbieter-Schalter und das Anbieter-Intervall nehmen diesen Weg (`providerFallback`).
    private func writeOrdinaryProvider(_ request: EPGAdoptionRequest, state: EPGSettings) throws -> EPGAdoptionOutcome {
        switch request.action {
        case .setProviderEnabled(let enabled):
            try insert([EPGChangeRow(
                kind: .providerEnabled, entryID: request.playlist,
                counter: state.nextCounter(entryID: request.playlist, attribute: .providerEnabled),
                createdAt: clock(), flag: enabled
            )])
        case .setProviderInterval(let hours):
            guard EPGRefreshInterval.allowedHours.contains(hours) else { throw EPGSourceError.invalidInterval }
            try insert([EPGChangeRow(
                kind: .providerInterval, entryID: request.playlist,
                counter: state.nextCounter(entryID: request.playlist, attribute: .providerInterval),
                createdAt: clock(), intervalHours: hours
            )])
        default:
            throw EPGAdoptionError.noLegacyField
        }
        return .wroteOrdinary
    }

    /// **Die maßgebliche Zeile einer Playlist**: dieselbe Wahl wie der
    /// Schreibtrichter (`SourceRepository.authoritativeRow` — erste Zeile mit Referenz nach `createdAt`,
    /// sonst die erste Zeile). **Markerregel für Duplikate:** Es zählt allein der Marker dieser Zeile; ein
    /// Marker auf einer anderen Duplikatzeile zählt nicht, weil deren Nutzlast nie gelesen wird — Marker und
    /// Nutzlast stammen so immer aus derselben Zeile.
    private func authoritativePlaylistRow(_ playlist: UUID) throws -> Source {
        let rows = try modelContext.fetch(FetchDescriptor<Source>(
            predicate: #Predicate { $0.id == playlist }, sortBy: [SortDescriptor(\Source.createdAt)]
        ))
        guard let row = SourceRepository.authoritativeRow(in: rows) else { throw EPGAdoptionError.unknownPlaylist }
        return row
    }

    /// Die Referenz der maßgeblichen Zeile (für den Apple-TV-Nachzug); `nil`, wenn es die Playlist nicht gibt.
    func authoritativeCredentialRef(playlist: UUID) throws -> (found: Bool, credentialRef: UUID?) {
        do {
            return (true, try authoritativePlaylistRow(playlist).credentialRef)
        } catch EPGAdoptionError.unknownPlaylist {
            return (false, nil)
        }
    }

    // MARK: - Apple-TV-Nachzug

    /// Darf dieses Gerät lokal unter eine geltende Fassung schreiben? Nur das Apple TV.
    var supportsLocalCatchUp: Bool { (addressStore as? EPGAddressStore)?.allowsLocalOverwrite == true }

    /// Ist der Nachzug für diese Quelle fällig (Plan §5.2): geltende Adresse ein Ausgangswert der
    /// Übernahme (Zähler 0), die Quelle lebt, und lokal liegt keine Fassung, die sie ersetzen könnte
    /// (`resolvableAddressVersion`).
    func isCatchUpDue(entryID: UUID) throws -> Bool {
        guard supportsLocalCatchUp, let entry = try settings().entry(entryID) else { return false }
        return try isCatchUpDue(entry)
    }

    private func isCatchUpDue(_ entry: EPGSettings.Entry) throws -> Bool {
        guard !entry.isDeleted, entry.legacyPlaylistSourceID != nil, entry.addressIsInitialValue,
              entry.addressVersionID != nil else { return false }
        let local = Set(try addressStore.versions(entryID: entry.entryID))
        return entry.resolvableAddressVersion(localVersions: local) == nil
    }

    /// Die übernommenen Quellen, für die der Nachzug fällig ist (immer leer außerhalb des Apple TV).
    func catchUpCandidates() throws -> [(entryID: UUID, playlistID: UUID)] {
        guard supportsLocalCatchUp else { return [] }
        return try settings().entries.compactMap { entry in
            guard let playlist = entry.legacyPlaylistSourceID, try isCatchUpDue(entry) else { return nil }
            return (entry.entryID, playlist)
        }
    }

    /// **Schreibt die Altadresse lokal unter die geltende Fassung** — nur Apple TV, nur lokal, nur wenn
    /// der Nachzug fällig ist. Läuft **innerhalb** von `EPGAddressChange` (erst frische Auftragskennung,
    /// dann Adresse, R3-3); nicht öffentlich.
    ///
    /// **B13:** `ResetGate` und Besitz vor dem Schreiben; danach noch einmal. Der Speicher entfernt seine
    /// Fassung selbst, wenn der Reset nach dem Schreiben sperrt (`saveLocal` prüft davor und danach).
    /// Wurde die Quelle inzwischen gelöscht (Löschzeile aus iCloud, `deleteAll` lief davor), entfernt
    /// dieser Weg die eben geschriebene Fassung wieder, damit kein Konto einer gelöschten Quelle bleibt.
    /// - Returns: `.skipped`, wenn **vor dem Schreiben** entschieden wurde, nichts zu tun (nicht mehr fällig, keine Fassung,
    ///   kein lokaler Speicher); `.stored`, wenn die Fassung steht; `.storedThenGone`, wenn sie geschrieben und danach
    ///   wegen einer erkannten Fernlöschung wieder entfernt wurde (AS-5: das ist **nicht** „unberührt").
    func catchUpLocalAddress(entryID: UUID, address: String) throws -> EPGCatchUpResult {
        try ResetGate.allowOrThrow()
        let text = try validatedAddressForCatchUp(address)
        let state = try settings()
        guard let entry = state.entry(entryID), !entry.isDeleted else { throw EPGSourceError.unknownSource }
        guard try isCatchUpDue(entry), let version = entry.addressVersionID,
              let overwriting = addressStore as? any EPGLocalAddressOverwriting else { return .skipped }
        try overwriting.saveLocal(entryID: entryID, version: version, address: text)
        let after: EPGSettings.Entry?
        do { after = try settings().entry(entryID) } catch {
            try? addressStore.delete(entryID: entryID, version: version)
            throw error
        }
        guard after?.isDeleted == false else {
            try? addressStore.delete(entryID: entryID, version: version)
            return .storedThenGone
        }
        NotificationCenter.default.post(name: .epgLocalAddressDidStore, object: nil)
        return .stored
    }

    private func validatedAddressForCatchUp(_ raw: String) throws -> String {
        guard EPGFeedAddress.validated(raw) != nil else { throw EPGSourceError.invalidAddress }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Der Ausgang des Nachzugs, wie ihn `EPGAddressChange` für die Rücknahme der Auftragskennung braucht (Klasse S, AS-5).
enum EPGCatchUpResult: Sendable, Equatable {
    case skipped
    case stored
    case storedThenGone
}

/// **Welche Zeilen und Fassungen die Übernahme schreibt** — rein, ohne Speicher. Die erste Fassung ist
/// der Ausgangswert aus der Nutzlast (Zähler 0, falls die Adresse da ist), die zweite die Eingabe der
/// Handlung „Adresse ändern" (Zähler ≥ 1). Zwei getrennte Fassungen sind nötig: Würde die Eingabe als
/// Ausgangswert eingetragen, könnte die parallele Übernahme eines anderen Geräts (ebenfalls Zähler 0)
/// sie nach Uhrzeit überstimmen, obwohl der Nutzer sie ausdrücklich gewählt hat.
private struct AdoptionPlan {
    let request: EPGAdoptionRequest
    let entryID: UUID
    let now: Date
    let state: EPGSettings
    let sortIndex: Int
    let initialAddress: String?
    let inputAddress: String?
    /// Name der Playlist, unter dem Tor gelesen.
    let playlistName: String
    private(set) var addresses: [String] = []

    /// `legacyAddress`: die unter dem Tor gelesene Altadresse dieses Geräts; `nil` = fehlt.
    init(
        request: EPGAdoptionRequest, playlistName: String, legacyAddress: String?, state: EPGSettings,
        entryID: UUID, now: Date
    ) throws {
        self.request = request
        self.playlistName = playlistName
        self.entryID = entryID
        self.now = now
        self.state = state
        let live = state.liveEntries
        sortIndex = (live.map(\.sortIndex).filter { $0 != Int.max }.max() ?? -1) + 1
        switch request.action {
        case .delete:
            initialAddress = nil
            inputAddress = nil
        case .setAddress(let input):
            guard EPGFeedAddress.validated(input) != nil else { throw EPGSourceError.invalidAddress }
            initialAddress = legacyAddress
            inputAddress = input.trimmingCharacters(in: .whitespacesAndNewlines)
        case .rename(let text):
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw EPGSourceError.invalidName }
            initialAddress = legacyAddress
            inputAddress = nil
        case .setInterval(let hours), .setProviderInterval(let hours):
            guard EPGRefreshInterval.allowedHours.contains(hours) else { throw EPGSourceError.invalidInterval }
            initialAddress = legacyAddress
            inputAddress = nil
        case .setEnabled, .moveTo, .setProviderEnabled:
            initialAddress = legacyAddress
            inputAddress = nil
        }
        // Alles außer Löschen und „Adresse eingeben" setzt die Adresse dieses Geräts voraus.
        if initialAddress == nil, inputAddress == nil, request.action != .delete {
            throw EPGAdoptionError.addressMissingOnDevice
        }
        addresses = [initialAddress, inputAddress].compactMap { $0 }
    }

    /// Die Zeilen; `versions` sind die neu geschriebenen Fassungen in der Reihenfolge von `addresses`.
    func rows(versions: [UUID]) -> [EPGChangeRow] {
        var remaining = versions[...]
        let initialVersion = initialAddress == nil ? nil : remaining.popFirst()
        let inputVersion = inputAddress == nil ? nil : remaining.popFirst()
        let name = request.name ?? "XMLTV-Adresse von \(playlistName)"
        let adopt = EPGChangeRow(
            kind: .adopt, entryID: entryID, counter: 0, createdAt: now, displayName: name,
            addressVersionID: initialVersion, flag: true, sortIndex: sortIndex,
            legacyPlaylistSourceID: request.playlist
        )
        return [adopt] + actionRows(inputVersion: inputVersion)
    }

    private func counter(_ id: UUID, _ attribute: EPGAttribute) -> Int { state.nextCounter(entryID: id, attribute: attribute) }

    private func actionRows(inputVersion: UUID?) -> [EPGChangeRow] {
        switch request.action {
        case .rename(let text):
            return [EPGChangeRow(
                kind: .name, entryID: entryID, counter: counter(entryID, .name), createdAt: now,
                displayName: text.trimmingCharacters(in: .whitespacesAndNewlines)
            )]
        case .setAddress:
            return [EPGChangeRow(
                kind: .address, entryID: entryID, counter: counter(entryID, .address), createdAt: now,
                addressVersionID: inputVersion
            )]
        case .setEnabled(let enabled):
            // Eine neu übernommene Quelle ist eingeschaltet; „einschalten" ist keine Änderung.
            guard !enabled else { return [] }
            return [EPGChangeRow(
                kind: .enabled, entryID: entryID, counter: counter(entryID, .enabled), createdAt: now, flag: false
            )]
        case .setInterval(let hours):
            return [EPGChangeRow(
                kind: .interval, entryID: entryID, counter: counter(entryID, .interval), createdAt: now,
                intervalHours: hours
            )]
        case .moveTo(let position):
            return orderRows(position: position)
        case .delete:
            return [EPGChangeRow(kind: .delete, entryID: entryID, counter: 1, createdAt: now)]
        case .setProviderEnabled(let enabled):
            return [EPGChangeRow(
                kind: .providerEnabled, entryID: request.playlist,
                counter: counter(request.playlist, .providerEnabled), createdAt: now, flag: enabled
            )]
        case .setProviderInterval(let hours):
            return [EPGChangeRow(
                kind: .providerInterval, entryID: request.playlist,
                counter: counter(request.playlist, .providerInterval), createdAt: now, intervalHours: hours
            )]
        }
    }

    /// Wie `EPGSourceRepository.reorder`: je Quelle mit geändertem Platz eine eigene `order`-Zeile (A9).
    private func orderRows(position: Int) -> [EPGChangeRow] {
        let live = state.liveEntries
        var ids = live.map(\.entryID)
        let target = min(max(position, 0), ids.count)
        ids.insert(entryID, at: target)
        var rows: [EPGChangeRow] = []
        for (index, id) in ids.enumerated() {
            let current = id == entryID ? sortIndex : (live.first { $0.entryID == id }?.sortIndex ?? Int.max)
            guard current != index else { continue }
            rows.append(EPGChangeRow(
                kind: .order, entryID: id, counter: counter(id, .order), createdAt: now, sortIndex: index
            ))
        }
        return rows
    }
}
