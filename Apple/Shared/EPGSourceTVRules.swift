import Foundation
import IPTVSync

/// **Reine Regeln für „TV-Programm“ auf Apple TV** (B-905 PR 7b, Plan §25.7/§25.10, P7-N5):
/// angebotene Aktionen je Zeile, Reihenfolge-Fokus am Rand, Nachbarkarte nach Löschen und der
/// Kurzwert in der Rail. Kein SwiftUI, kein Speicher — vollständig im Hosted-Testziel prüfbar.
enum EPGSourceTVRules {
    /// Welche Bedienelemente die Apple-TV-Detailseite für eine Zeile anbietet (V-05 bis V-09).
    struct DetailActions: Equatable, Sendable {
        /// Schalter Ein/Aus (gesperrt bei Marker-Altfeld und bei einem Anbieter mit nicht übernommenem Altfeld).
        let canToggle: Bool
        /// „Adresse eingeben“ / „Adresse ändern“ (PR 7c, E-05: nur eigene Quellen, nie Altfeld oder Anbieter).
        let canEditAddress: Bool
        /// „Vom iPhone übertragen“ (PR 8, §6.3: nur eigene Quellen mit bestätigter fehlender Adresse).
        let canTransferFromIPhone: Bool
        /// Intervall-Auswahl (gleiche Sperre wie der Schalter).
        let canEditInterval: Bool
        /// „Jetzt synchronisieren“ / „Abbrechen“ (nur bei wirksamer Quelle mit Ziel).
        let canSync: Bool
        /// „Quelle löschen…“ (eigene Quellen und Altfeld-Zeilen, nie Anbieter).
        let canDelete: Bool
        /// Hinweis „Am iPhone oder iPad ändern“ (V-06, P7-N3).
        let showsChangeOnPhoneHint: Bool
        /// Abschnitt „Reihenfolge“ mit „Platz n von m“ und „Nach oben/unten“ (nur eigene Quellen ab 2 Stück, nie Altfeld).
        let showsReorder: Bool
        /// 1-basierter Platz unter den eigenen Quellen (`nil`, wenn keine eigene Quelle).
        let position: Int?
        /// Anzahl der eigenen Quellen (ohne Altfelder).
        let totalOwnCount: Int
        let canMoveUp: Bool
        let canMoveDown: Bool
    }

    /// Die beiden Reihenfolge-Knöpfe der Detailseite für die Fokusübergabe am Rand (V-08).
    enum ReorderFocusAction: Hashable, Sendable {
        case moveUp
        case moveDown
    }

    /// Prüft, ob eine Anbieter-Zeile ein nicht übernommenes Marker-Altfeld trägt (P7-N3, V-06).
    static func hasUnadoptedLegacyField(for row: EPGSourceRow, in ownRows: [EPGSourceRow]) -> Bool {
        guard row.kind == .provider, let playlistID = row.playlistID else { return false }
        return ownRows.contains { $0.kind == .legacy && $0.playlistID == playlistID }
    }

    /// Leitet alle zulässigen Handlungen der Apple-TV-Detailseite aus Zeile und Listenstand ab.
    ///
    /// - Parameters:
    ///   - row: die geöffnete Zeile.
    ///   - ownRows: die angezeigten Zeilen unter „Eigene Quellen“ (nach Anwendung einer vorläufigen Reihenfolge).
    static func detailActions(for row: EPGSourceRow, ownRows: [EPGSourceRow]) -> DetailActions {
        let lockedByLegacy = row.kind == .legacy || hasUnadoptedLegacyField(for: row, in: ownRows)
        let ownOnly = ownRows.filter { $0.kind == .own }
        let position = row.kind == .own
            ? ownOnly.firstIndex(where: { $0.id == row.id }).map { $0 + 1 }
            : nil
        let showsReorder = row.kind == .own && ownOnly.count > 1
        let canMoveUp = showsReorder && EPGSourceReorderPlan.canMoveUp(rows: ownOnly, id: row.id)
        let canMoveDown = showsReorder && EPGSourceReorderPlan.canMoveDown(rows: ownOnly, id: row.id)
        return DetailActions(
            canToggle: !lockedByLegacy,
            canEditAddress: row.kind == .own,
            canTransferFromIPhone: row.kind == .own && row.address == .missing,
            canEditInterval: !lockedByLegacy,
            canSync: row.target != nil,
            canDelete: row.kind != .provider,
            showsChangeOnPhoneHint: lockedByLegacy,
            showsReorder: showsReorder,
            position: position,
            totalOwnCount: ownOnly.count,
            canMoveUp: canMoveUp,
            canMoveDown: canMoveDown
        )
    }

    /// Fokusübergabe nach „Nach oben“ oder „Nach unten“ (V-08): Erreicht die Zeile den Rand,
    /// wird der gedrückte Knopf gesperrt und der Fokus wandert auf die Gegenrichtung.
    static func reorderFocusAfterMove(
        attempted: ReorderFocusAction,
        canMoveUp: Bool,
        canMoveDown: Bool
    ) -> ReorderFocusAction? {
        switch attempted {
        case .moveUp:
            if canMoveUp { return .moveUp }
            return canMoveDown ? .moveDown : nil
        case .moveDown:
            if canMoveDown { return .moveDown }
            return canMoveUp ? .moveUp : nil
        }
    }

    enum FocusTarget: Hashable, Sendable {
        case row(UUID)
        case syncAll
        case addSource
    }

    enum FocusObservation {
        case bindingChanged(FocusTarget?)
        case controlConfirmed(UUID)
    }

    /// Die Kennung schützt auch die Fortsetzung nach einem Yield vor einem inzwischen ersetzten Auftrag.
    struct FocusRetry {
        let id = UUID()
        let origin: FocusTarget
        let target: FocusTarget

        func canApply(currentID: UUID?, isPaneActive: Bool, isRailFocused: Bool) -> Bool {
            currentID == id && isPaneActive && !isRailFocused
        }

        func canContinue(after observation: FocusObservation) -> Bool {
            switch observation {
            case .bindingChanged(let focus): focus == nil || focus == origin || focus == target
            case .controlConfirmed(let confirmedID): confirmedID != id
            }
        }
    }

    /// Gewünschtes Fokusziel beim Zurückkehren aus dem Detail ins Pane (T6, V-04, V-09, E-01, AT-5).
    enum PendingFocus: Equatable, Sendable {
        /// Normale Rückkehr (Menü-Taste): fokussiert dieselbe Karte, sofern sie noch existiert.
        case returnTo(UUID)
        /// Nach Neuanlage (E-01, AT-5): wartet, bis `@Query` genau die neue Kennung bestätigt.
        case afterAdd(UUID)
        /// Eigene oder fremde Löschung: wartet, bis `deletedID` aus `@Query` verschwunden ist,
        /// und wählt erst dann das lebende Nachbarziel, den Fallback oder „Alle jetzt synchronisieren“.
        case afterDelete(deletedID: UUID, preferredNeighbourID: UUID?, fallbackID: UUID?)

        var origin: FocusTarget {
            switch self {
            case .returnTo(let id), .afterDelete(let id, _, _): .row(id)
            case .afterAdd: .addSource
            }
        }

        func acceptsFocus(_ focus: FocusTarget) -> Bool {
            focus == origin
        }
    }

    /// Ergebnis der Fokusauflösung gegen den bestätigten `@Query`-Stand (`currentRowIDs`).
    enum ResolvedFocus: Equatable, Sendable {
        /// Die gelöschte Karte steht noch in `@Query` — weiter warten, nichts vorzeitig anwenden.
        case wait
        case row(UUID)
        case syncAll
    }

    /// Bestimmt die Nachbarkarte nach dem Löschen einer Karte (V-09): bevorzugt die folgende Karte
    /// in der bisherigen Reihenfolge, sonst die vorherige, sonst `nil` (Liste leer).
    static func neighbourCardID(afterDeleting deletedID: UUID, in orderedIDs: [UUID]) -> UUID? {
        guard let index = orderedIDs.firstIndex(of: deletedID) else { return nil }
        if index + 1 < orderedIDs.count { return orderedIDs[index + 1] }
        if index > 0 { return orderedIDs[index - 1] }
        return nil
    }

    /// Löst ein vorgemerktes Fokusziel streng gegen den bestätigten `@Query`-Stand auf (T6).
    /// Bei `.afterDelete` wird erst nach dem Verschwinden von `deletedID` fokussiert; fehlt der
    /// gewünschte Nachbar inzwischen ebenfalls, greift der Fallback oder `.syncAll`.
    /// Bei `.afterAdd` wird ein bereits per Fernlöschung entfernter Eintrag (`deletedEntryIDs`)
    /// sofort verbraucht und auf die erste sichtbare Zeile oder `.syncAll` aufgelöst (PR 7c).
    static func resolvePendingFocus(
        _ pending: PendingFocus,
        currentRowIDs: [UUID],
        deletedEntryIDs: Set<UUID> = []
    ) -> ResolvedFocus {
        switch pending {
        case .returnTo(let id):
            if currentRowIDs.contains(id) { return .row(id) }
            return currentRowIDs.first.map { .row($0) } ?? .syncAll
        case .afterAdd(let id):
            if currentRowIDs.contains(id) { return .row(id) }
            if deletedEntryIDs.contains(id) {
                return currentRowIDs.first.map { .row($0) } ?? .syncAll
            }
            return .wait
        case .afterDelete(let deletedID, let preferred, let fallback):
            if currentRowIDs.contains(deletedID) { return .wait }
            if let preferred, currentRowIDs.contains(preferred) { return .row(preferred) }
            if let fallback, currentRowIDs.contains(fallback) { return .row(fallback) }
            return .syncAll
        }
    }

    /// Wirkung einer Umsortierung am bestätigten `@Query`-Stand:
    /// VoiceOver sagt nur den bestätigten neuen Platz an; bei unveränderter Position (z. B. nach
    /// Abweisung oder Fehler) gibt es weder Ansage noch Fokuswechsel.
    struct ReorderEffect: Equatable, Sendable {
        let announcedPosition: Int?
        let nextFocus: ReorderFocusAction?
    }

    static func confirmedReorderEffect(
        attempted: ReorderFocusAction?,
        previousConfirmedPosition: Int?,
        currentConfirmedPosition: Int?,
        canMoveUp: Bool,
        canMoveDown: Bool
    ) -> ReorderEffect {
        guard let previousConfirmedPosition,
              let currentConfirmedPosition,
              currentConfirmedPosition != previousConfirmedPosition else {
            return ReorderEffect(announcedPosition: nil, nextFocus: nil)
        }
        let nextFocus = attempted.flatMap {
            reorderFocusAfterMove(attempted: $0, canMoveUp: canMoveUp, canMoveDown: canMoveDown)
        }
        return ReorderEffect(announcedPosition: currentConfirmedPosition, nextFocus: nextFocus)
    }

    /// Der Zähler in der Rail für den Bereich „TV-Programm“ (V-13, P7-V1): eingeschaltete, wirksame
    /// eigene Quellen — dieselbe Zahl wie auf iPhone und iPad.
    static func railChipCount(for state: EPGSourceListState) -> Int {
        state.effectiveOwnCount
    }

    // MARK: - Alt-Einstieg und Anlegen auf Apple TV (PR 7c, E-07 bis E-10, AT-1)

    /// Wohin die Zeile „Programmführer“ in `TVSourceDetailScreen+Zugang` führt (E-07, P7-N7).
    enum LegacyEntryDestination: Equatable, Sendable {
        case oldPage
        case tvProgrammeArea
    }

    /// Bei geschlossenem Schalter öffnet immer die alte Seite (E-10). Bei offenem Schalter öffnet sie
    /// nur noch für den Altfall „nur Apple TV“ (lokale Übersteuerung ohne Marker), sonst wechselt
    /// die Zeile in den Bereich „TV-Programm“ (E-07, T7).
    static func legacyEntryDestination(
        epgSourcesOffered: Bool,
        hasLocalEPGOverride: Bool,
        hasMarker: Bool
    ) -> LegacyEntryDestination {
        guard epgSourcesOffered else { return .oldPage }
        return (hasLocalEPGOverride && !hasMarker) ? .oldPage : .tvProgrammeArea
    }

    /// Ob `TVSourceEPGScreen` das Eingabefeld anbietet (E-08, E-10, AT-1):
    /// Geschlossen unverändert (`true`); offen nur, solange eine lokale Apple-TV-Altadresse ohne Marker
    /// besteht — kein neues Altfeld mehr anlegbar (T7).
    static func oldEPGPageAllowsEdit(
        epgSourcesOffered: Bool,
        hasLocalOverride: Bool,
        hasMarker: Bool
    ) -> Bool {
        guard epgSourcesOffered else { return true }
        return hasLocalOverride && !hasMarker
    }

    /// Effektive XMLTV-Altadresse beim Anlegen einer M3U-Playlist auf Apple TV (E-09, E-10, AT-1):
    /// Bei offenem Schalter immer leer — auch bei Formular-Neuversuch oder übernommenem iPhone-Entwurf.
    static func effectiveCreateEPGOverride(_ raw: String, epgSourcesOffered: Bool) -> String {
        epgSourcesOffered ? "" : raw
    }

    /// Bereinigt eine empfangene M3U-Nutzlast beim direkten iPhone-Empfang auf Apple TV (`TVDraftReceiveScreen`,
    /// AT-1, E-09): Bei offenem Schalter wird eine mitgelieferte XMLTV-Altadresse vor Neuanlage und vor
    /// provisorischem Überschreiben entfernt. Bei geschlossenem Schalter bleibt die Nutzlast unverändert (E-10).
    static func sanitizedM3USecretForTVCreate(_ secret: Data, epgSourcesOffered: Bool) -> Data {
        guard epgSourcesOffered,
              let payload = try? ProviderAccess.m3uPayload(secret: secret),
              payload.epgOverrideURL?.isEmpty == false,
              let stripped = M3UCredentialPayload.secretData(playlistURL: payload.playlistURL, epgOverrideURL: "")
        else { return secret }
        return stripped
    }
}
