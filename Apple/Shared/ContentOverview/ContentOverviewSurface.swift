import Foundation
import SwiftUI
import IPTVModels
import IPTVSync

// Bausteine der Seite „Inhalt“, die iPhone/iPad und Apple TV gemeinsam lesen (B-906 PR E). Reine Werte ohne
// View, damit die Regeln auf beiden Plattformen dieselben sind und ein gehosteter Test sie prüft.

// MARK: - Sammelrückfrage

/// Eine offene Sammelrückfrage: die Richtung plus die Bestätigung, die Quelle, Art, Richtung, Schlüssel und
/// Lese-Epoche trägt (Nutzerentscheid 2026-11-28). Die **Gültigkeit** prüft jede Plattform an
/// denselben Stellen mit derselben Regel: beim Setzen, in der Alert-Bindung und beim Bestätigen.
struct ContentOverviewBulkRequest: Equatable {
    let intent: ContentOverviewBulkIntent
    let confirmation: ContentOverviewStore.BulkConfirmation

    /// Quelle und Bereich der Seite sind noch die der Rückfrage.
    func matchesTarget(sourceID: UUID?, kind: ChannelKind) -> Bool {
        confirmation.sourceID == sourceID && confirmation.kind == kind
    }

    /// Die Rückfrage darf stehen: Ziel unverändert, es darf geschrieben werden, und die Schlüssel wurden
    /// unter dem **jetzigen** Sperrstand gelesen (sonst nennte der Dialog Zahlen aus einer anderen Sitzung).
    func isValid(sourceID: UUID?, kind: ChannelKind, allowsWriting: Bool, lockEpoch: ContentLockEpoch) -> Bool {
        matchesTarget(sourceID: sourceID, kind: kind) && allowsWriting && confirmation.readEpoch == lockEpoch
    }
}

// MARK: - Hinweise unter den Sammelknöpfen

/// Die Fußnoten unter den Sammelknöpfen. Welche stehen, entscheidet allein der Zugang und der Speicher.
enum ContentOverviewNote: Equatable {
    case visibility
    case needsPIN
    case listUnreadable
    case provisional

    static func notes(access: ContentOverviewAccess, isProvisional: Bool) -> [ContentOverviewNote] {
        var notes: [ContentOverviewNote] = [.visibility]
        if case .content(.noPIN) = access { notes.append(.needsPIN) }
        if case .content(.openListUnreadable) = access { notes.append(.listUnreadable) }
        if isProvisional { notes.append(.provisional) }
        return notes
    }

    /// Auf dem Apple TV wird nicht getippt, sondern gewählt.
    private static var needsPINText: LocalizedStringKey {
        #if os(tvOS)
        return "Sperren brauchen eine PIN. Wähle ein Schloss, um eine einzurichten."
        #else
        return "Sperren brauchen eine PIN. Tippe auf ein Schloss, um eine einzurichten."
        #endif
    }

    var text: LocalizedStringKey {
        switch self {
        case .visibility:
            "Ausblenden gilt über iCloud auf allen deinen Geräten. Sperren gelten nur auf diesem Gerät."
        case .needsPIN: Self.needsPINText
        case .listUnreadable:
            "Die Sperrliste lässt sich nicht lesen oder stammt von einer neueren Version der App. Zur Sicherheit bleibt alles gesperrt."
        case .provisional:
            "Der Katalog wird gerade aktualisiert. Ausblenden und Sperren sind erst danach möglich."
        }
    }
}

// MARK: - Zustand der Liste

/// Was die Liste unter den Knöpfen gerade zeigt. Eine Stelle für die Reihenfolge der Fälle, damit beide
/// Plattformen sie gleich lesen.
enum ContentOverviewListState: Equatable {
    /// Der Stand gehört nicht (mehr) zu Auftrag und Sperrstand: Ladeanzeige.
    case loading
    case failed
    case empty
    /// Zeilen; `readFailed`: Das Auffrischen scheiterte, der alte Stand bleibt stehen.
    case rows(readFailed: Bool)
}

extension ContentOverviewStore {
    /// Der Zustand der Liste **für das Ziel der Ansicht**: Gehört der geladene Stand nicht zu dem Bereich
    /// und der Quelle, die die Ansicht jetzt zeigt, steht sofort die Ladeanzeige da — nie die Zeilen des vorherigen
    /// Bereichs. „Fehlgeschlagen“ gilt nur für den Auftrag, der wirklich dem Ziel entspricht.
    func listState(for target: Target) -> ContentOverviewListState {
        guard matches(target) else {
            let isRequested = job?.sourceID == target.sourceID && job?.kind == target.kind
            return isRequested && phase == .failed ? .failed : .loading
        }
        if rows(for: target).isEmpty { return .empty }
        return .rows(readFailed: readFailed)
    }
}

// MARK: - Fokusziele (Apple TV)

/// Die benannten Fokusziele der Seite auf dem Apple TV. Die Kennungen sind stabil und tragen den Fokus über
/// Neuaufbauten (Rückkehr aus der PIN-Eingabe, Auffrischen nach dem Schreiben) und die UI-Tests.
///
/// Die Zeilen tragen zwei Ziele (Auge, Schloss); der Titel ist keins.
enum ContentOverviewFocusTarget: Hashable {
    case chip(ChannelKind)
    case bulk(ContentOverviewBulkIntent)
    /// „Sperren anzeigen und bearbeiten“ **und** „Wieder sperren“: dieselbe Kennung in beiden Zuständen, damit
    /// der Fokus nach der PIN auf der Stelle bleibt (Muster `ParentalListFooter.stableID`).
    case sessionRow
    case lockedChannels
    case eye(HiddenGroupKey)
    case lock(HiddenGroupKey)
    case stale(HiddenGroupKey)

    /// Stabile Kennung als Zeichenkette (`accessibilityIdentifier` der UI-Tests, Fokusprotokoll).
    var identifier: String {
        switch self {
        case .chip(let kind): "content-overview-chip-\(kind.rawValue)"
        case .bulk(let intent): intent == .showAll ? "content-overview-bulk-show-all" : "content-overview-bulk-hide-all"
        case .sessionRow: "content-overview-session-row"
        case .lockedChannels: "content-overview-locked-channels"
        case .eye(let key): "content-overview-eye-\(Self.rowSuffix(key))"
        case .lock(let key): "content-overview-lock-\(Self.rowSuffix(key))"
        case .stale(let key): "content-overview-stale-\(Self.rowSuffix(key))"
        }
    }

    private static func rowSuffix(_ key: HiddenGroupKey) -> String {
        "\(key.kind.rawValue)-\(key.groupTitle ?? "")"
    }
}

// MARK: - Quellkontext der Unterseite „Gesperrte Sender“

/// **Die Unterseite gehört zu der Quelle, mit der sie geöffnet wurde**. Wechselt die effektive Quelle
/// bei offener Unterseite, zeigt sie nichts mehr und schließt; „Entsperren“ prüft denselben Kontext. Reine Regel
/// ohne View, damit iPhone/iPad, Apple TV (Shell-Ziel und Tab-Kopf) und der Test dieselbe lesen.
enum ContentOverviewLockedChannels {
    /// Die Quelle der Unterseite ist noch die wirksame (aktive oder gerade ausgewählte) Quelle.
    static func isCurrent(screenSource: UUID, effectiveSource: UUID?) -> Bool {
        effectiveSource == screenSource
    }

    enum UnlockResult: Equatable {
        /// Nichts geschrieben: Quelle, Sitzung oder Eintrag stimmten am Schreibbeginn nicht mehr.
        case skipped
        case saved
        /// Das Schreiben scheiterte, und Quelle und Sitzung gelten noch (nur dann gibt es eine Meldung).
        case failed
    }

    /// **„Entsperren“ eines Senders**: Quelle, Sitzung und Eintrag werden **im Task** unmittelbar
    /// vor dem Modellaufruf geprüft, nicht beim Tippen; `effectiveSource` wird dort gelesen. Ein Fehler wird nur
    /// gemeldet, wenn beide danach noch gelten.
    @MainActor
    static func unlock(
        _ key: LockedChannelKey, screenSource: UUID, effectiveSource: () -> UUID?, model: ParentalControlModel,
        startedInSession: Int
    ) async -> UnlockResult {
        guard key.sourceID == screenSource, isCurrent(screenSource: screenSource, effectiveSource: effectiveSource()),
              model.session == .unlocked, model.sessionEpoch == startedInSession, model.canEditLockList
        else { return .skipped }
        if await model.unlock(channel: key) { return .saved }
        guard isCurrent(screenSource: screenSource, effectiveSource: effectiveSource()),
              model.sessionEpoch == startedInSession
        else { return .skipped }
        return .failed
    }

    /// Die einzeln gesperrten Sender der Unterseite — **leer**, sobald der Quellkontext nicht mehr stimmt.
    static func keys(_ list: ContentLockList, screenSource: UUID, effectiveSource: UUID?) -> [LockedChannelKey] {
        guard isCurrent(screenSource: screenSource, effectiveSource: effectiveSource) else { return [] }
        return list.sortedLockedChannels.filter { $0.sourceID == screenSource }
    }
}

// MARK: - Fokus nach der PIN (Apple TV)

/// **Wann der Fokus nach der PIN auf die Sitzungszeile zurückgesetzt werden darf**. Die Korrektur gehört
/// zu **einer** PIN-Rückkehr und gilt nur in deren Sitzung. Sie greift nur bei **verlorenem** Fokus; eine neue Wahl
/// (anderes Ziel, anderer Bereich) beendet sie vor jedem Versuch.
enum ContentOverviewFocusRestore {
    /// Die Sitzung, in der die PIN zurückkehrte, und die jetzige.
    struct Session: Equatable {
        let startedIn: Int
        let current: Int
        let isOpen: Bool

        var holds: Bool { isOpen && startedIn == current }
    }

    /// Der Fokus wird **nur** gesetzt, wenn er verloren ist (`nil`). Liegt er auf einem Chip, einem Auge oder sonst
    /// einem Ziel, hat jemand (oder das System) gewählt: Das wird nie überstimmt — weder im ersten noch im zweiten
    /// Versuch. Abbruch, anderer Sitzungsstand und geschlossene Sitzung beenden jeden Versuch.
    static func shouldApply(currentFocus: ContentOverviewFocusTarget?, session: Session, isCancelled: Bool) -> Bool {
        !isCancelled && session.holds && currentFocus == nil
    }
}

// MARK: - Ziel im Moment des Schreibens

extension SourceSwitchCoordinator {
    /// Die wirksame Quelle **jetzt**: liest den gespeicherten Stand, nicht den Wert, den eine View
    /// bei ihrem Aufbau erfasst hat. Jede schreibende Aktion fragt damit im Task unmittelbar vor dem Schreiben.
    @MainActor
    func liveEffectiveSourceID() -> UUID? {
        let raw = UserDefaults.standard.string(forKey: ActiveSourceStore.defaultsKey) ?? ""
        return effectiveSourceID(committedSourceID: UUID(uuidString: raw))
    }
}
