import Foundation
import IPTVModels
import IPTVSync

/// **Die eine Funktion für alle Detailseiten** (B-909, Plan 4): Speicher lesen, Frische prüfen, Verweildauer
/// abwarten, abrufen, speichern.
///
/// Zwei Wege: `stored` liest nur den Speicher (kein Netz, für das erste Bild), `refreshed` liefert den
/// danach besten Stand und wirft nur `CancellationError`. Welche Zuordnung vertrauenswürdig ist, entscheidet
/// ausschließlich `TMDBMatchQuality` — hier wird nur gefragt.
///
/// **Rückgaben stammen aus einem synchronen Abschnitt nach der letzten Prüfung.** Nach jedem `await`
/// (Verweildauer, geteilter Abruf) gilt der Vorgangsnachweis neu; erst dann wird ein Wert gelesen oder
/// zurückgegeben.
extension MDBListService {
    // MARK: - Ohne Netz

    /// Der gespeicherte Stand — ohne Netz, ein synchroner Abschnitt. `nil` bei schwacher Zuordnung, bei nicht
    /// verbundenem Schlüssel, wenn nichts gespeichert ist oder „bei MDBList unbekannt“ gemerkt wurde. Bei
    /// `unavailable` (Schlüsselbund gerade nicht lesbar) wird der gespeicherte Stand geliefert. **Solange ein
    /// Aufräumen nach dem Trennen aussteht, `nil`** — die alten Zeilen sind unsichtbar.
    public func stored(tmdbID: Int, mediaType: TitleMediaType, quality: TMDBMatchQuality) -> ExternalRatings? {
        guard quality == .trusted, !isCleanupPending else { return nil }
        if case .absent = readKey() { return nil }
        return storedRatings(tmdbID: tmdbID, mediaType: mediaType)
    }

    /// Ginge `refreshed` für diesen Titel ins Netz? Ohne Netz, ein synchroner Abschnitt. `false` bei schwacher Zuordnung,
    /// ohne Verbindung und bei einem frischen gespeicherten Stand (auch „bei MDBList unbekannt“).
    public func needsFetch(
        tmdbID: Int, mediaType: TitleMediaType, releaseYear: Int?, quality: TMDBMatchQuality
    ) -> Bool {
        guard quality == .trusted, tmdbID > 0, !isCleanupPending, case .present = readKey() else { return false }
        return freshCached(tmdbID: tmdbID, mediaType: mediaType, releaseYear: releaseYear) == nil
    }

    /// Liegt für diesen Titel nachweislich ein frischer Stand vor, auch „bei MDBList unbekannt“? **Nicht** das Gegenteil von
    /// `needsFetch`: Ist der Schlüsselbund gerade nicht lesbar oder steht ein Aufräumen aus, verneinen beide.
    public func hasFreshEntry(
        tmdbID: Int, mediaType: TitleMediaType, releaseYear: Int?, quality: TMDBMatchQuality
    ) -> Bool {
        guard quality == .trusted, !isCleanupPending, case .present = readKey() else { return false }
        return freshCached(tmdbID: tmdbID, mediaType: mediaType, releaseYear: releaseYear) != nil
    }

    // MARK: - Mit Auffrischung

    /// Der danach beste Stand: neu abgerufen, sonst gespeichert, sonst `nil`. Wirft nur `CancellationError`.
    ///
    /// - Parameter dwell: die Verweildauer vor dem Netzabruf. Der Aufrufer entscheidet je Ort: 0 auf der geöffneten
    ///   Detailseite (B-972), `dwellTime` auf der Start-Bühne.
    public func refreshed(
        tmdbID: Int, mediaType: TitleMediaType, releaseYear: Int?, quality: TMDBMatchQuality,
        dwell: TimeInterval = MDBListService.dwellTime
    ) async throws -> ExternalRatings? {
        guard quality == .trusted, tmdbID > 0 else { return nil }

        // Abschnitt 1 (synchron): Aufräumen, Schlüssel, frischer Treffer.
        guard retryPendingCleanup() else { return nil }
        let first = readKey()
        guard case .present(let key) = first else {
            // `unavailable` (Schlüsselbund gerade nicht lesbar) zeigt den gespeicherten Stand, `absent` nichts.
            return first == .absent ? nil : storedRatings(tmdbID: tmdbID, mediaType: mediaType)
        }
        let scope = capture(key)
        if let fresh = freshCached(tmdbID: tmdbID, mediaType: mediaType, releaseYear: releaseYear) {
            return Self.presentable(fresh.ratings)
        }

        // Verweildauer je Aufrufer, vor dem Beitritt: Ein Abbruch währenddessen löst keinen Abruf aus.
        try await clock.sleep(dwell)
        try Task.checkCancellation()

        // Abschnitt 2 (synchron): gilt der Vorgang noch? Währenddessen kann ein anderer Aufrufer denselben
        // Titel schon geholt haben. Der Abruf selbst ist geteilt und wird durch den Abbruch eines Wartenden
        // nicht abgebrochen; ein abgebrochener Aufrufer kehrt erst nach dessen Ende zurück (höchstens das
        // Zeitlimit des Transports).
        guard isCurrent(scope) else { return nil }
        if let fresh = freshCached(tmdbID: tmdbID, mediaType: mediaType, releaseYear: releaseYear) {
            return Self.presentable(fresh.ratings)
        }
        let interest = MDBListInterest()
        let task = flight(for: key, scope: scope, tmdbID: tmdbID, mediaType: mediaType, interest: interest)
        // Ein Abbruch widerruft nur die eigene Zulassung, synchron; der Abruf selbst läuft für die übrigen Wartenden
        // weiter und unterbleibt nur, wenn vor dem Versand niemand mehr wartet.
        let outcome = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            interest.revoke()
        }
        try Task.checkCancellation()

        // Abschnitt 3 (synchron): gilt derselbe Vorgang noch? Sonst gehört das Ergebnis zu einer früheren
        // Verbindung, einem anderen Konto oder liegt vor einem Reset. Der Rückfall liest den Speicher hier,
        // nach der letzten Prüfung.
        guard isCurrent(scope) else { return nil }
        switch outcome {
        case .fresh(let ratings): return Self.presentable(ratings)
        case .unknown, .discarded: return nil
        case .fallback: return storedRatings(tmdbID: tmdbID, mediaType: mediaType)
        }
    }

    // MARK: - Intern

    /// Leere Wertungen (MDBList kennt den Titel, aber keine der vier Zahlen) gelten als „nichts anzuzeigen“.
    private static func presentable(_ ratings: ExternalRatings?) -> ExternalRatings? {
        guard let ratings, !ratings.isEmpty else { return nil }
        return ratings
    }

    private func freshCached(tmdbID: Int, mediaType: TitleMediaType, releaseYear: Int?) -> MDBListStoredRatings? {
        guard let cached = try? table.cached(tmdbID: tmdbID, mediaType: mediaType),
              MDBListFreshness.isFresh(
                  fetchedAt: cached.fetchedAt, isUnknown: cached.isUnknown, releaseYear: releaseYear, now: clock.wall()
              )
        else { return nil }
        return cached
    }

    private func storedRatings(tmdbID: Int, mediaType: TitleMediaType) -> ExternalRatings? {
        guard let cached = try? table.cached(tmdbID: tmdbID, mediaType: mediaType), !cached.isUnknown
        else { return nil }
        return Self.presentable(cached.ratings)
    }

    /// Tritt einem laufenden Abruf desselben Titels **und** Nachweises bei oder startet einen. Synchron.
    private func flight(
        for key: MDBListKeyConfiguration.StoredKey, scope: MDBListScope, tmdbID: Int, mediaType: TitleMediaType,
        interest: MDBListInterest
    ) -> Task<FetchOutcome, Never> {
        let flightKey = FlightKey(title: MDBListTitleKey(tmdbID: tmdbID, mediaType: mediaType), scope: scope)
        if var existing = flights[flightKey], let task = existing.task {
            noteSharedJoin()
            existing.waiters.append(interest)
            flights[flightKey] = existing
            return task
        }
        let id = nextFlightID
        nextFlightID &+= 1
        flights[flightKey] = Flight(id: id, task: nil, waiters: [interest])
        let task = Task {
            let outcome = await self.runFetch(
                key: key, scope: scope, tmdbID: tmdbID, mediaType: mediaType,
                stillWanted: { self.isWanted(flightKey, id: id) }
            )
            self.finishFlight(flightKey, id: id)
            return outcome
        }
        if flights[flightKey]?.id == id { flights[flightKey]?.task = task }
        return task
    }

    private func finishFlight(_ flightKey: FlightKey, id: UInt64) {
        if flights[flightKey]?.id == id { flights[flightKey] = nil }
    }

    /// **Die Zulassung zum Versand:** Wartet noch jemand auf diesen Abruf? Synchron, im Abschnitt direkt vor dem Netz.
    /// Wartet niemand mehr, verlässt der Abruf die Tabelle im selben Schritt — ein späterer Aufrufer startet einen neuen,
    /// statt einem aufgegebenen beizutreten.
    private func isWanted(_ flightKey: FlightKey, id: UInt64) -> Bool {
        guard let flight = flights[flightKey], flight.id == id else { return false }
        guard flight.interest > 0 else {
            flights[flightKey] = nil
            return false
        }
        return true
    }

    /// Ruft ab und speichert. Der Nachweis wird im Abschnitt nach der Antwort **noch einmal** geprüft, und
    /// Verbuchen, Schreiben der Zeile und das Ergebnis entstehen in demselben Abschnitt: Ein Trennen, ein
    /// erneutes Verbinden oder ein Reset zwischen Antwort und Schreiben füllt die Tabelle nicht wieder.
    private func runFetch(
        key: MDBListKeyConfiguration.StoredKey, scope: MDBListScope, tmdbID: Int, mediaType: TitleMediaType,
        stillWanted: () -> Bool
    ) async -> FetchOutcome {
        var outcome = FetchOutcome.fallback
        let request = Request(kind: .title(MDBListTitleKey(tmdbID: tmdbID, mediaType: mediaType)), key: key, scope: scope)
        let performed = await perform(
            request,
            quotaOf: { $0.quota }, apply: { _, _ in },
            operation: { try await $0.title(tmdbID: tmdbID, mediaType: mediaType) },
            admits: stillWanted,
            inBlock: { result in
                guard case .success(let title) = result else { return }
                outcome = commit(title, tmdbID: tmdbID, mediaType: mediaType)
            }
        )
        if !performed.recorded, case .success = performed.result { return .discarded }
        return outcome
    }

    /// Schreibt das Ergebnis in die Tabelle — **nur im zugelassenen Abschnitt aufrufen.** Ein Speicherfehler
    /// oder eine Sperre mitten im Abschnitt ergibt „nicht gespeichert“.
    private func commit(_ title: MDBListTitleResult, tmdbID: Int, mediaType: TitleMediaType) -> FetchOutcome {
        do {
            switch title.outcome {
            case .ratings(let ratings):
                try table.store(ratings, tmdbID: tmdbID, mediaType: mediaType, fetchedAt: clock.wall())
                return .fresh(ratings)
            case .notFound:
                try table.storeUnknown(tmdbID: tmdbID, mediaType: mediaType, fetchedAt: clock.wall())
                return .unknown
            }
        } catch {
            return .discarded
        }
    }
}
