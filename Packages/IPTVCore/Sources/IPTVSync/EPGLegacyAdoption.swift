import CryptoKit
import Foundation
import IPTVModels

/// **Übernahme des Altfelds in einen Listeneintrag** (B-905 PR 4, Plan §5.2) und der Apple-TV-Nachzug.
///
/// Das Altfeld ist die heutige XMLTV-Adresse einer M3U-Playlist: Nutzlast v2 im Schlüsselbund plus
/// Marker `Source.epgOverrideSetAt`. 2.0 liest es weiter (Plan §5.1) und **schreibt es nie um**; erst
/// die **erste Nutzerhandlung** am Eintrag oder am Anbieter-Schalter seiner Playlist übernimmt es.
///
/// **Kein automatischer Umzug (E1 a, A14):** Es gibt genau einen Weg hinein, `adopt(playlist:action:)`,
/// und er braucht eine `EPGAdoptionAction`. Wer ihn aufruft, handelt für den Nutzer — beim Start, im
/// Abgleich-Durchlauf oder im Import ruft ihn niemand auf. Der Nachzug (`catchUpLocalAddresses`) ist
/// dagegen kein Umzug: Er schreibt nur lokal, nur auf dem Apple TV, nur unter eine Fassung, die eine
/// Zeile bereits nennt.
public struct EPGLegacyAdoption: Sendable {
    let sources: EPGSourceRepository
    let cache: ChannelCacheRepository
    let credentials: any CredentialStoring
    let isAppleTV: Bool

    public init(
        sources: EPGSourceRepository, cache: ChannelCacheRepository, credentials: any CredentialStoring,
        isAppleTV: Bool = EPGLegacyAdoption.runsOnAppleTV
    ) {
        self.sources = sources
        self.cache = cache
        self.credentials = credentials
        self.isAppleTV = isAppleTV
    }

    #if os(tvOS)
    public static let runsOnAppleTV = true
    #else
    public static let runsOnAppleTV = false
    #endif

    /// **Die abgeleitete `entryID`** (Plan §5.2 Punkt 3): deterministisch aus der Kennung der Playlist,
    /// auf jedem Gerät dieselbe. Zwei Geräte, die dasselbe Altfeld übernehmen, fügen damit zwei
    /// `adopt`-Zeilen **derselben** Quelle ein — und `EPGSettings.fold` macht daraus eine (A1). Ein
    /// zweiter Lauf findet die Quelle (idempotent). Aufbau wie eine namensbasierte UUID (Version 5,
    /// SHA-256 statt SHA-1): Die Kennung ist kein Geheimnis und muss nur stabil und kollisionsfrei sein.
    /// Die Eingangszeichenkette ist Teil des Formats und darf nie geändert werden.
    public static func entryID(forPlaylist playlist: UUID) -> UUID {
        let digest = SHA256.hash(data: Data("luminatv.epg.adopt.v1:\(playlist.uuidString)".utf8))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    /// **Übernimmt das Altfeld mit der Handlung des Nutzers** — oder führt die Handlung nur aus, wenn es
    /// die Quelle schon gibt.
    ///
    /// Ablauf: Adresse aus der Nutzlast lesen → neue Fassung schreiben → in **einem** Speichervorgang die
    /// `adopt`-Zeile und die Zeile der Handlung einfügen → bei Fehlschlag genau die eigene Fassung
    /// löschen (`EPGSourceRepository.adoptLegacy`). `Source` und Nutzlast werden nie berührt (A13).
    ///
    /// - Throws: `EPGAdoptionError` (`noLegacyField`, `addressMissingOnDevice`, `blockedOnAppleTV`, …)
    ///   und die Fehler der Einzelhandlungen (`EPGSourceError`).
    @discardableResult
    public func adopt(
        playlist: SourceSnapshot, action: EPGAdoptionAction, name: String? = nil
    ) async throws -> EPGAdoptionResult {
        // Nur eine Absage vorab — sie schreibt nichts. Die Art zählt unter dem Tor erneut (Zeile der Playlist).
        guard playlist.kind == .m3uURL else { throw EPGAdoptionError.noLegacyField }
        let entryID = Self.entryID(forPlaylist: playlist.id)
        // Playlist, Referenz und Nutzlast liest `adoptLegacy` unter dem Tor — der
        // Schnappschuss liefert nur die Kennung.
        let credentials = credentials
        let request = EPGAdoptionRequest(
            playlist: playlist.id, action: action, name: name, isAppleTV: isAppleTV,
            readLegacyAddress: { try Self.legacyAddress(credentialRef: $0, credentials: credentials) }
        )
        // Dieselbe Sperre wie der Schreibtrichter, in seiner Reihenfolge: `sourceLifecycle` → `syncedUserData`
        // (in `adoptLegacy`). Ein Update samt Rücknahme liegt damit ganz vor oder ganz nach der Lesung.
        let sources = sources
        let outcome = try await SourceWriteGate.withExclusiveAccess(sourceID: playlist.id, on: .sourceLifecycle) {
            try await sources.adoptLegacy(request)
        }
        switch outcome {
        case .adopted(let id):
            return .adopted(entryID: id)
        case .alreadyAdopted:
            try await apply(action, toExistingEntry: entryID, playlist: playlist.id)
            return .alreadyAdopted(entryID: entryID)
        case .wroteOrdinary:
            // Nur mit `providerFallback` (Fassade `EPGSourceActions`); dieser Weg setzt es nie. Die Handlung ist geschrieben.
            return .alreadyAdopted(entryID: entryID)
        }
    }

    /// Die Altadresse aus der Nutzlast: nur eine **gültige** Adresse (`EPGFeedAddress`) zählt. `nil` heißt
    /// „fehlt auf diesem Gerät" (keine Referenz, kein Eintrag, keine M3U-Nutzlast, keine gültige Adresse).
    /// Ein nicht lesbares Secret ist ein Fehler, nie „fehlt": Sonst ließe sich eine Übernahme ohne Adresse
    /// beginnen, obwohl sie nur gerade nicht lesbar ist.
    ///
    /// **Nebenwirkungsfrei**: `peek` statt `load` — trennt „fehlt" von „nicht
    /// lesbar". (Vor B-947 zog ein `FallbackCredentialStore` bei `load` zudem die Playlist-Nutzlast in den
    /// primären Speicher.) Geschrieben wird auf diesem Weg ausschließlich das EPG-Konto der Quelle.
    static func legacyAddress(credentialRef: UUID?, credentials: any CredentialStoring) throws -> String? {
        guard let credentialRef else { return nil }
        switch credentials.peek(credentialRef: credentialRef) {
        case .absent: return nil
        case .unreadable: throw EPGAdoptionError.credentialUnavailable
        case .present(let secret):
            guard let payload = try? ProviderAccess.m3uPayload(secret: secret),
                  let raw = payload.epgOverrideURL, EPGFeedAddress.validated(raw) != nil else { return nil }
            return raw
        }
    }

    /// Die Handlung auf eine schon vorhandene Quelle — der gewöhnliche Weg über die Repository-Methoden.
    private func apply(_ action: EPGAdoptionAction, toExistingEntry entryID: UUID, playlist: UUID) async throws {
        switch action {
        case .rename(let name): try await sources.rename(entryID: entryID, name: name)
        case .setAddress(let address):
            try await EPGAddressChange(sources: sources, cache: cache).setAddress(entryID: entryID, address: address)
        case .setEnabled(let enabled): try await sources.setEnabled(entryID: entryID, enabled: enabled)
        case .setInterval(let hours): try await sources.setInterval(entryID: entryID, hours: hours)
        case .moveTo(let position):
            var ids = try await sources.settings().liveEntries.map(\.entryID).filter { $0 != entryID }
            ids.insert(entryID, at: min(max(position, 0), ids.count))
            try await sources.reorder(entryIDs: ids)
        case .delete:
            // Wiederholtes Löschen ist kein Fehler: Die Quelle ist weg, wie gewollt.
            do { try await sources.delete(entryID: entryID) } catch EPGSourceError.unknownSource {}
        case .setProviderEnabled(let enabled): try await sources.setProviderEnabled(playlist: playlist, enabled: enabled)
        case .setProviderInterval(let hours): try await sources.setProviderInterval(playlist: playlist, hours: hours)
        }
    }

    // MARK: - Apple-TV-Nachzug

    /// **Nachzug der Altadresse auf dem Apple TV** (Plan §5.2): Hat ein iPhone oder iPad das Altfeld
    /// übernommen, nennt die geltende Zeile eine Fassung, die auf dem Apple TV nie ankommt (sein
    /// Schlüsselbund reist nie). Steht dieselbe Adresse in der lokalen Altnutzlast, schreibt das Apple TV
    /// sie unter genau diese Fassung — damit die übernommene Quelle auch hier arbeitet.
    ///
    /// Bedingungen, alle zugleich: nur Apple TV · nur lokal · nur bei geltender Adresse mit Zähler 0 ·
    /// nur wenn sie lokal fehlt · nur wenn sie in der lokalen Altnutzlast steht. Eine Änderung nach der
    /// Übernahme (Zähler ≥ 1) wird nie durch die alte Nutzlast ersetzt (A25). Auf iPhone und iPad ist das
    /// immer ein Nichts.
    ///
    /// Jeder Schreibvorgang läuft über `EPGAddressChange`: erst frische Auftragskennung, dann Adresse
    /// (R3-3); davor `ResetGate` und Besitz, danach Nachprüfung (B13).
    ///
    /// - Parameter playlists: die Playlists dieses Geräts. Nur Kandidaten dieser Playlists werden nachgezogen;
    ///   Referenz und Nutzlast liest `catchUp` unter der Playlist-Sperre frisch, nie aus dem Schnappschuss.
    /// - Returns: Zahl der Quellen, für die eine Fassung geschrieben wurde.
    @discardableResult
    public func catchUpLocalAddresses(playlists: [SourceSnapshot]) async throws -> Int {
        // Rückweg (Plan §5.2): Bei geschlossenem Freigabeschalter gibt es keinen Nachzug.
        guard cache.sourcesGateIsOpen else { return 0 }
        var written = 0
        for candidate in try await sources.catchUpCandidates() {
            try Task.checkCancellation()
            guard playlists.contains(where: { $0.id == candidate.playlistID }) else { continue }
            do {
                if try await catchUp(candidate) { written += 1 }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Reset, gelöschte Quelle, Speicherfehler: nichts bleibt liegen, der nächste Lauf versucht es neu.
                logQuietFailure(error, "epg-catch-up")
            }
        }
        return written
    }
}

extension EPGLegacyAdoption {
    /// **Ein Nachzug unter der Playlist-Sperre**: Unter `sourceLifecycle` der Playlist —
    /// derselben Sperre, die jeder Schreiber der Altnutzlast hält (Schreibtrichter: Ändern, Anlegen, Ersetzen,
    /// Löschen) — werden maßgebliche Zeile, Referenz und Nutzlast (`peek`) frisch gelesen. Erst danach folgen
    /// unter dem Cache-Tor Fälligkeit, Kennungswechsel und Speichern. Ersetzt oder entfernt jemand die
    /// Altadresse, während der Nachzug wartet, liest er die neue bzw. keine; fehlt sie, bleibt die Kennung.
    /// Reihenfolge der Sperren: `sourceLifecycle` (Playlist) → `shared` (Quelle) — wie beim Trichter das
    /// äußerste zuerst; niemand hält `shared` und wartet auf `sourceLifecycle`.
    func catchUp(_ candidate: (entryID: UUID, playlistID: UUID)) async throws -> Bool {
        let sources = sources
        let credentials = credentials
        let change = EPGAddressChange(sources: sources, cache: cache)
        return try await SourceWriteGate.withExclusiveAccess(sourceID: candidate.playlistID, on: .sourceLifecycle) {
            let row = try await sources.authoritativeCredentialRef(playlist: candidate.playlistID)
            guard row.found,
                  let address = try? Self.legacyAddress(credentialRef: row.credentialRef, credentials: credentials)
            else { return false }
            return try await change.catchUpLocalAddress(entryID: candidate.entryID, address: address)
        }
    }
}

/// Ein Wert, den ein `@Sendable`-Schreibbereich zurückmeldet. Er wird nur innerhalb von
/// `changeProgrammeAddress` nacheinander geschrieben und danach gelesen.
private final class WriteFlag: @unchecked Sendable {
    var value = false
}

extension EPGAddressChange {
    /// Nachzug (siehe `EPGLegacyAdoption.catchUpLocalAddresses`): **unter dem Tor der Quelle, unmittelbar
    /// vor dem Kennungswechsel** prüfen, ob er fällig ist — ein Nachzug, der nichts
    /// schreibt, macht keinen laufenden Auftrag ungültig. Zwei Nachzüge können sich so nicht beide auf eine
    /// Vorprüfung berufen: Der zweite sieht unter dem Tor die schon geschriebene Fassung und lässt die
    /// Kennung eines inzwischen angemeldeten Abrufs stehen. Dann wie jeder lokale Adresswechsel: erst frische
    /// Auftragskennung, dann das Schreiben.
    func catchUpLocalAddress(entryID: UUID, address: String) async throws -> Bool {
        guard EPGFeedAddress.validated(address) != nil else { throw EPGSourceError.invalidAddress }
        let sources = sources
        let wrote = WriteFlag()
        let note = localChangeNote ?? EPGLocalChangeObservation.current
        do {
            try await cache.changeProgrammeAddress(
                storeID: entryID, betweenSteps: betweenSteps,
                isDue: {
                    guard try await sources.isCatchUpDue(entryID: entryID) else { return false }
                    // Fällig: Die Änderung folgt, die Meldung geht vor der frischen Kennung hinaus (§25 T4).
                    await note?(entryID)
                    return true
                },
                write: {
                    let result = try await sources.catchUpLocalAddress(entryID: entryID, address: address)
                    wrote.value = result == .stored
                    // Nur „vor dem Schreiben übersprungen“ nimmt die Kennung zurück; „geschrieben, dann Fernlöschung
                    // erkannt“ bleibt entwertet (AS-5).
                    return result == .skipped ? .untouched : .written
                }
            )
        } catch ImportError.sourceRemoved {
            throw EPGSourceError.unknownSource
        }
        return wrote.value
    }
}
