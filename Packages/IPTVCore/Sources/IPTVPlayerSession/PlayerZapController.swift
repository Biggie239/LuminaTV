import Foundation
import SwiftData
import IPTVEPG
import IPTVModels
import IPTVPlayback
import IPTVSync

/// App-Adapter für die paketseitige `LiveZapNavigationSession` (B-562). Reicht Repository-Seiten
/// und die Promo-Sichtbarkeit hinein und veröffentlicht nur die **bestätigte** Auswahl.
///
/// **Element-Wahl:** `LiveZapWindow<CachedChannelSnapshot>` statt einer schlanken Kennung (der
/// Kern-Typ nennt `streamID` nur als BEISPIEL, siehe dortige Doku) — die App-Schicht braucht die
/// vollen Snapshots ohnehin sofort wieder (Logo/Name/EPG fürs Live-Info-Overlay), ein
/// zusätzliches Kennung→Snapshot-Mapping wäre reine Redundanz. `CachedChannelSnapshot` erfüllt
/// `Sendable & Equatable` und passt damit direkt in den generischen Fensterkern.
///
/// **Regel 7 (große Kataloge):** das Fenster lädt NIE die ganze Gruppe — ausschließlich über die
/// gedeckelte, paginierte `ChannelCacheRepository.channels(sourceID:kind:groupTitle:limit:offset:)`
/// (Muster `ChannelGroupScreen`). Nachlade-Fehler bleiben still (Doku an `prefetchIfNeeded`
/// unten) — das Zappen endet dann einfach am zuletzt geladenen Fensterrand
/// (`LiveZapWindow.neighbor` liefert dort `nil`), nie ein Fehlerzustand für die laufende
/// Wiedergabe.
@MainActor
@Observable
public final class PlayerZapController {
    /// Radius um den aktuellen Index, der initial UND je Nachlade-Schritt geladen wird — klein
    /// und fest (Spec: nie die ganze Gruppe). `windowCap` ist die daraus resultierende
    /// Fenster-Obergrenze für `LiveZapWindow.cap`.
    private static let windowRadius = 20
    private static var windowCap: Int { windowRadius * 2 + 1 }
    /// Seitengröße je Nachlade-Schritt (Fensterrand-Prefetch) — kleiner als das ganze Fenster,
    /// da nur der freigewordene Rand aufgefüllt werden muss.
    private static let prefetchPageSize = windowRadius

    /// Live-Start-Kontext (Task 2/6) — Quelle, Gruppe, Start-Index/-Gesamtzahl.
    public let context: LiveZapContext
    private let cache: ChannelCacheRepository
    /// EPG-Store fürs Live-Info-Overlay — EIGENE Instanz je Player (nicht die geteilte Instanz
    /// der Senderliste), `sourceID` aus dem Live-Start-Kontext. `loadEPGForCurrentChannel()` ruft
    /// `loadIfNeeded(tvgID:at:)` NUR für den jeweils aktuellen Zap-Ziel-Kanal (Regel 7: on-demand,
    /// gedeckelt, nie ein Voll-Scan der Gruppe).
    private let nowNextStore: PlayerNowNextCache

    /// Bestätigtes Fenster — `nil` vor dem ersten Laden bzw. wenn die Gruppe leer war.
    private(set) var window: LiveZapWindow<CachedChannelSnapshot>?
    private var session: LiveZapNavigationSession<CachedChannelSnapshot>?
    /// Outcome-Strom der Session, festgehalten weil der Aktor selbst nicht vom MainActor lesbar ist.
    private(set) var outcomes: AsyncStream<LiveZapNavigationSession<CachedChannelSnapshot>.NavigationOutcome>?

    var isReady: Bool { session != nil }

    /// Sperrstand (B-876): gesperrte Sender zählen wie Platzhalter als unsichtbar — Nachbarn und
    /// absolute Ziele überspringen sie, die Zählung „n von N" bleibt roh. `nil` = keine Sperre.
    private let contentLock: ContentLockSnapshotBox?

    public init(context: LiveZapContext, modelContainer: ModelContainer, contentLock: ContentLockSnapshotBox? = nil) {
        self.context = context
        self.contentLock = contentLock
        self.cache = ChannelCacheRepository.make(modelContainer: modelContainer)
        self.nowNextStore = PlayerNowNextCache(container: modelContainer, sourceID: context.sourceID)
    }

    // MARK: - Live-Info-Anzeigewerte

    /// Aktuell aktiver bestätigter Kanal — `nil` vor dem ersten Laden.
    public var currentChannel: CachedChannelSnapshot? {
        guard let window else { return nil }
        let localIndex = window.currentIndex - window.offset
        guard window.elements.indices.contains(localIndex) else { return nil }
        return window.elements[localIndex]
    }

    /// „n von N" für einen künftigen Zap-Modus — `nil` ohne geladenes Fenster.
    public var position: (index: Int, total: Int)? { window?.position }
    public var currentIndex: Int? { window?.currentIndex }

    /// Sichtbare Nachbarn für Banner-Hinweise — überspringt Promo-Platzhalter im geladenen Fenster.
    public var previousChannel: CachedChannelSnapshot? { visibleNeighbor(direction: .previous) }
    public var nextChannel: CachedChannelSnapshot? { visibleNeighbor(direction: .next) }

    private func visibleNeighbor(
        direction: LiveZapWindow<CachedChannelSnapshot>.Direction
    ) -> CachedChannelSnapshot? {
        guard let window else { return nil }
        return LiveZapVisibleNeighbor.element(
            in: window,
            direction: direction,
            isVisible: Self.visibility(contentLock: contentLock)
        )
    }

    /// **Eine** Sichtbarkeitsregel für Nachbarn, Banner und absolute Ziele: kein Platzhalter und
    /// nicht gesperrt. Der Sperrstand wird bei jeder Prüfung frisch gelesen — ein Wechsel mitten
    /// in einer Zapp-Folge gilt sofort.
    public static func visibility(
        contentLock: ContentLockSnapshotBox?
    ) -> @Sendable (CachedChannelSnapshot) -> Bool {
        { channel in
            guard ChannelTitleFilter.isVisibleChannelTitle(channel.name) else { return false }
            guard let contentLock, let sourceID = channel.sourceID else { return true }
            let key = LockedChannelKey(sourceID: sourceID, kind: channel.kind, streamID: channel.streamID)
            return ContentLockRules.allowsZapTarget(key, snapshot: contentLock.snapshot)
        }
    }

    /// Now/Next-Daten des aktuellen Kanals fürs Live-Info-Overlay — `nil` ohne `tvgID` oder solange
    /// `loadEPGForCurrentChannel()` noch nicht zurückgekehrt ist (die Anzeige blendet die EPG-Zeile
    /// dann aus, Leerzustand, s. `PlayerZapBanner`).
    public var currentNowNext: NowNext? {
        // B-707: derselbe Schlüssel wie beim Laden. Vorher schrieb der Ladeweg unter dem neuen
        // Schlüssel und dieser las unter der rohen Kennung — für Sender ohne Kennung kam damit nie
        // etwas an, und bei kanonisierten Kennungen konnte es danebengehen.
        guard let channel = currentChannel,
              let lookup = LiveProgrammeLayout.channelLookup(
                  tvgID: channel.tvgID, name: channel.name, epgName: channel.epgName,
                  shiftSeconds: channel.epgShiftSeconds
              )
        else { return nil }
        return nowNextStore.entry(for: lookup)
    }

    /// Öffentlicher Timer-Refresh für den persistenten iPhone-Live-Overlay: Der
    /// Overlay hat — anders als die Kanal-Listen-Zeilen — keinen eigenen Minuten-Tick, also bliebe
    /// die EPG-Zeile beim Sendungswechsel sonst auf der alten Sendung stehen. Ruft dieselbe
    /// on-demand-/Ablauf-Logik wie intern (`loadEPGForCurrentChannel`); `PlayerNowNextCache.loadIfNeeded`
    /// lädt NUR bei abgelaufenem Cache neu (kein Flackern, keine Doppelabfrage), rein additiv.
    public func refreshCurrentEPGIfNeeded() async {
        await loadEPGForCurrentChannel()
    }

    /// Lädt das initiale, um `context.startIndex` zentrierte Fenster — idempotent (no-op, wenn
    /// bereits geladen). Stellt nur Fenster und Navigations-Session her; Initial-EPG gehört dem
    /// Screen über `scheduleZapEPGRefresh()`. Fehler (Repository wirft, leere Quelle, Index
    /// außerhalb) bleiben still: `window` bleibt dann `nil` — kein Zappen möglich, aber auch
    /// kein Fehlerzustand für die laufende Wiedergabe.
    func loadInitialWindowIfNeeded() async {
        guard session == nil else { return }
        guard let newWindow = await loadWindow(centeredOn: context.startIndex) else { return }
        window = newWindow
        let sourceID = context.sourceID
        let groupTitle = context.groupTitle
        let order = context.order
        let cache = cache
        let newSession = LiveZapNavigationSession(
            window: newWindow,
            pageSize: Self.prefetchPageSize,
            isVisible: Self.visibility(contentLock: contentLock),
            loadPage: { offset, limit in
                try await cache.liveChannelPage(
                    sourceID: sourceID, groupTitle: groupTitle, order: order,
                    limit: limit, offset: offset
                )
            }
        )
        session = newSession
        outcomes = newSession.outcomes
    }

    func enqueueNeighbor(_ direction: LiveZapWindow<CachedChannelSnapshot>.Direction) async -> Int? {
        guard let session else { return nil }
        return await session.enqueueNeighbor(direction)
    }

    func enqueueAbsolute(rawIndex: Int, requestID: UUID) async -> Int? {
        guard let session else { return nil }
        return await session.enqueueAbsolute(rawIndex: rawIndex, requestID: requestID)
    }

    func commit(
        _ selection: LiveZapNavigationSession<CachedChannelSnapshot>.Selection
    ) async -> LiveZapNavigationSession<CachedChannelSnapshot>.Settlement {
        guard let session else { return .rejected }
        let result = await session.commit(selection)
        if let committedWindow = result.committedWindow {
            window = committedWindow
        }
        return result
    }

    func reject(
        _ selection: LiveZapNavigationSession<CachedChannelSnapshot>.Selection
    ) async -> LiveZapNavigationSession<CachedChannelSnapshot>.Settlement {
        guard let session else { return .rejected }
        let result = await session.reject(selection)
        if let committedWindow = result.committedWindow {
            window = committedWindow
        }
        return result
    }

    /// Liefert die Zahl der Befehle, die deshalb kein Ergebnis mehr melden — der Aufrufer rechnet
    /// genau diese Anfragen am Zapp-Zaun ab (ohne Session: keine).
    func cancelPending() async -> Int {
        await session?.cancelPending() ?? 0
    }

    func finishSession() async {
        await session?.finish()
        session = nil
        outcomes = nil
    }

    /// Lädt Now/Next NUR für den aktuell aktiven Kanal (Regel 7: on-demand je Zap-Ziel, nie die
    /// ganze Gruppe) — still bei fehlender `tvgID`/Fetch-Fehler (EPG ist Komfort, s.
    /// `PlayerNowNextCache.loadIfNeeded`-Doku).
    private func loadEPGForCurrentChannel() async {
        // B-707: Auch ohne Kennung wird gefragt — über den Sendernamen.
        guard let channel = currentChannel,
              let lookup = LiveProgrammeLayout.channelLookup(
                  tvgID: channel.tvgID, name: channel.name, epgName: channel.epgName,
                  shiftSeconds: channel.epgShiftSeconds
              )
        else { return }
        await nowNextStore.loadIfNeeded(lookup, at: .now)
    }

    /// Lädt ein neues, um `absoluteIndex` zentriertes Fenster aus dem Kanal-Cache — gemeinsamer,
    /// gedeckelter Lade-Kern (Regel 7) für `loadInitialWindowIfNeeded`, `recenterWindow` UND den
    /// Out-of-Window-Zweig von `revertToPlaying` (B-533⑤: ohne
    /// diese Zusammenführung hätte der Fix dieselbe Gedeckelt/Paginiert-Ladelogik ein drittes Mal
    /// dupliziert). Reine Fenster-Konstruktion ohne Seiteneffekt auf `window`/Banner/EPG — die
    /// Aufrufer entscheiden selbst, was mit dem Ergebnis passiert (`nil` bei ungültigem Index,
    /// leerer Quelle oder Fetch-Fehler, Muster der bisherigen drei Call-Sites). Prüft zusätzlich
    /// defensiv per `LiveZapWindow.contains(absoluteIndex:)`, dass `absoluteIndex` tatsächlich im
    /// zurückgegebenen Fenster liegt — schützt gegen eine (theoretisch) verkürzte Cache-Antwort,
    /// die `absoluteIndex` selbst aus der geladenen Seite herausfallen lassen könnte.
    private func loadWindow(centeredOn absoluteIndex: Int) async -> LiveZapWindow<CachedChannelSnapshot>? {
        let totalCount = await resolvedTotalCount()
        guard totalCount > 0, absoluteIndex >= 0, absoluteIndex < totalCount else { return nil }

        let lowerBound = max(0, absoluteIndex - Self.windowRadius)
        let upperBoundExclusive = min(totalCount, absoluteIndex + Self.windowRadius + 1)
        guard upperBoundExclusive > lowerBound else { return nil }

        guard let page = try? await cache.liveChannelPage(
            sourceID: context.sourceID, groupTitle: context.groupTitle, order: context.order,
            limit: upperBoundExclusive - lowerBound, offset: lowerBound
        ), !page.isEmpty else { return nil }

        let newWindow = LiveZapWindow(
            elements: page, offset: lowerBound, totalCount: totalCount,
            currentIndex: absoluteIndex, cap: Self.windowCap
        )
        guard newWindow.contains(absoluteIndex: absoluteIndex) else { return nil }
        return newWindow
    }

    /// Gesamtzahl aus dem Kontext — nur bei einem defensiv unplausiblen Wert (`<= 0`, sollte laut
    /// `LiveZapContext`-Vertrag nicht vorkommen: Task 6 befüllt ihn immer aus der Gruppen-Summary
    /// beim Live-Tap) wird sie zur Sicherheit über `groups(sourceIDs:kind:)` nachgeschlagen.
    private func resolvedTotalCount() async -> Int {
        guard context.totalCount <= 0 else { return context.totalCount }
        let groupTitle = context.groupTitle
        // B-876: Nur die Zahl der EIGENEN Gruppe; der Player steht hinter dem Tor, die Gruppe ist
        // erlaubt. Eine Sperre würde hier nur die Zahl nullen, ohne etwas zu schützen.
        let summaries = (try? await cache.groups(sourceIDs: [context.sourceID], kind: .live, locks: .off)) ?? []
        return summaries.first { $0.groupTitle == groupTitle }?.channelCount ?? 0
    }
}
