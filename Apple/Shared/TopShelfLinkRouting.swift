import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync
import IPTVTopShelf

// Entscheidungsregel und Ziel-Typ sind bewusst NICHT `#if os(tvOS)`: Das Hosted-Testziel
// (`IPTVCore-HostedTests`) baut mit `SDKROOT = iphoneos` — ein tvOS-only-Zweig würde dort
// nie kompiliert, und der Test prüfte nichts (dokumentierte Falle in
// `SourceSettingsRoutingHostedTests`). Nur der Modifier unten ist tvOS-only; das
// URL-Schema bleibt ohnehin allein in der tvOS-Info.plist registriert.

/// B-747 PR 1: Ziel eines aufgelösten Top-Shelf-Links — trägt fertige Snapshots, damit die
/// Destination-View keinen `@Model`-Zugriff braucht (Muster `routedChannelRow`-Snapshot-Fassung).
enum TopShelfDestination: Hashable {
    case movie(snapshot: CachedChannelSnapshot, source: SourceSnapshot)
    case series(snapshot: CachedChannelSnapshot, source: SourceSnapshot)
}

enum TopShelfLinkRouting {
    /// **Die Warte-Regel**. Reine Kernregel, herausgelöst für einen
    /// Hosted-Test ohne die View zu hosten — direkter Präzedenzfall:
    /// `SettingsSourcesPage.resolvePendingSourceEdit(pendingID:sources:)`, wo dieselbe Lade-Reihenfolge
    /// bereits einmal falsch behandelt war.
    ///
    /// **Warum es diese Funktion überhaupt gibt:** `@Query sources` ist beim ersten Rendern
    /// regelmäßig noch leer — beim Kaltstart über einen Link ist das der *Regelfall*, nicht der
    /// Randfall. Wer den Link dann schon konsumiert, löscht einen gültigen Wunsch, bevor er
    /// beantwortet werden konnte. Deshalb drei Ausgänge statt zwei, und `keepPending` ist der
    /// wichtigste.
    ///
    /// - `keepPending == true`: noch nichts entscheidbar, Link bleibt stehen.
    /// - `source != nil`: die aktive Quelle ist da und ist die des Links — Katalog befragen.
    /// - beides leer: endgültig verwerfen (fremde oder keine aktive Quelle).
    ///
    /// **Fremde Quelle wird endgültig verworfen, nicht geparkt.** Sonst feuerte ein alter Link
    /// später beim Quellenwechsel — der Nutzer landete auf einer Detailseite, die er vor einer
    /// Viertelstunde einmal angetippt hatte.
    ///
    /// Bleibt ein Link dauerhaft stehen, weil nie eine Quelle geladen wird, ist das ein inertes
    /// Leerlaufen wie im Präzedenzfall: Die Auswertung hängt an `.task(id:)` und feuert nur bei
    /// echter Änderung, nie per Timer oder Schleife.
    static func resolvePendingLink(
        link: TopShelfDeepLink,
        sources: [Source],
        activeSourceID: UUID?
    ) -> (source: Source?, keepPending: Bool) {
        guard let activeSourceID else {
            // Ohne aktive Quelle: Sind noch gar keine Quellen da, ist das der Ladefall — warten.
            // Sind Quellen da, aber keine aktiv, ist der Link gegenstandslos.
            return (nil, sources.isEmpty)
        }
        guard let active = sources.first(where: { $0.id == activeSourceID }) else {
            // Kennung gesetzt, Zeile noch nicht geliefert — die Query ist noch nicht befüllt.
            return (nil, true)
        }
        guard active.id == link.sourceID else { return (nil, false) }
        return (active, false)
    }

    /// **Die Gültigkeitsregel NACH der Katalogabfrage**. Zwischen dem
    /// Start der Abfrage und ihrem Ergebnis liegt eine Suspendierung. In dieser Zeit kann ein
    /// zweiter Link eintreffen oder die aktive Quelle wechseln. SwiftUI bricht die alte
    /// `.task(id:)` dann zwar ab — aber ein Abbruch beendet keine bereits laufende Funktion
    /// und verhindert keine Zeile NACH dem `await`. Ohne diese Regel navigierte das alte
    /// Ergebnis zum falschen Titel und löschte dabei den inzwischen aktuellen Wunsch.
    ///
    /// **Der Link ist ein einmaliges Arbeitsticket.** Nach der Suspendierung gilt er nur
    /// weiter, wenn er noch genau der wartende ist UND die Quelle, gegen die aufgelöst wurde,
    /// noch die aktive ist. Die zweite Bedingung steht bewusst hier und nicht allein im
    /// Abbruch: Wechselt nur die Quelle, bleibt der Link derselbe Wert — dann trüge der
    /// Vergleich der Links allein nichts.
    static func mayApplyResult(
        for link: TopShelfDeepLink,
        resolvedSourceID: UUID,
        pendingLink: TopShelfDeepLink?,
        activeSourceID: UUID?,
        isCancelled: Bool
    ) -> Bool {
        guard !isCancelled else { return false }
        guard pendingLink == link else { return false }
        return activeSourceID == resolvedSourceID
    }

    /// **Die Identität eines Auswertungsauftrags** (B-908 P4d-2): Ein Auftrag wirkt nur unter der Identität seiner Entstehung. Sie wird beim **Start**
    /// festgehalten — der Link und die aktive Quelle des Auslösers und die Generation des Stacks (`homeRevealGeneration`), in dem der Auftrag entstand. Ein Auftrag
    /// liest nie „den jetzigen Link“, um ihn zu bearbeiten.
    struct ResolutionIdentity: Equatable, Sendable {
        let link: TopShelfDeepLink
        let activeSourceID: UUID?
        let stackGeneration: Int
    }

    /// **Darf dieser Auftrag jetzt den Router verändern?** Dieselbe Prüfung an **jedem** Weg, der den Link verbraucht oder das Ziel setzt: dem sofortigen Verwerfen ohne
    /// Lookup und dem Verbrauch samt Zielzuweisung nach dem Lookup. Bedingungen, alle zugleich:
    /// 1. der Auftrag ist nicht abgebrochen (Abbruch zuerst — ein abgebrochener Auftrag kann seine Closure trotzdem ausführen);
    /// 2. der Stack, in dem er entstand, ist noch der jetzige (`stackGeneration`): Ein abgebauter oder ersetzter Stapel verbraucht keinen Link mehr, auch nicht
    ///    bei gleicher aktiver Quell-ID;
    /// 3. der Router-Link ist noch genau der Link des Auslösers (ein ersetzter Auftrag darf den neuen Link nie verbrauchen);
    /// 4. die aktive Quelle ist noch die des Auslösers.
    static func mayAct(
        identity: ResolutionIdentity,
        pendingLink: TopShelfDeepLink?,
        activeSourceID: UUID?,
        stackGeneration: Int,
        isCancelled: Bool
    ) -> Bool {
        guard !isCancelled else { return false }
        guard stackGeneration == identity.stackGeneration else { return false }
        guard pendingLink == identity.link else { return false }
        return activeSourceID == identity.activeSourceID
    }

    /// **B-877:** Ob ein Link überhaupt geöffnet werden darf. Die Detailseite hängt im Start-Stack
    /// (`AppRootView+Stacks`) — ohne sichtbaren Start gäbe es dort keinen Konsumenten —, und ein
    /// Titel einer ausgeblendeten Art soll nicht auftauchen. Bewusst nicht `#if os(tvOS)`, damit das
    /// Hosted-Ziel die Regel prüfen kann.
    static func mayOpen(_ link: TopShelfDeepLink, visible: [ContentSection]) -> Bool {
        guard visible.contains(.home) else { return false }
        return visible.contains(ContentSection.section(for: link.kind))
    }

    /// Reine Entscheidungsregel ohne Seiteneffekt (Plan §3, testbar in den Hosted-Tests):
    /// Ein Link wird NUR zu einem Ziel, wenn (a) er auf die AKTIVE Quelle zeigt — Regel 6,
    /// die aktive Quelle ist der einzige sichtbare Inhaltskontext —, (b) der lokale Katalog
    /// den Kanal kennt und (c) dieselbe Routing-Wahrheit wie ein Tap (`ChannelRouting`)
    /// eine Detailseite liefert. `directPlay` (Live, M3U-Episoden) wird verworfen statt
    /// abgespielt — Wiedergabe kann dieser Weg nicht auslösen (Nutzerentscheid 2026-08-31).
    static func destination(
        for link: TopShelfDeepLink,
        activeSource: Source?,
        snapshot: CachedChannelSnapshot?
    ) -> TopShelfDestination? {
        guard let activeSource, activeSource.id == link.sourceID else { return nil }
        guard let snapshot, snapshot.kind == link.kind else { return nil }
        switch ChannelRouting.route(for: snapshot, source: activeSource) {
        case .seriesDetail:
            return .series(snapshot: snapshot, source: SourceSnapshot(copying: activeSource))
        case .movieDetail:
            return .movie(snapshot: snapshot, source: SourceSnapshot(copying: activeSource))
        case .directPlay:
            return nil
        }
    }
}

/// Alles, was ein Auswertungsauftrag liest und schreibt — als Werte und Closures, damit der Auftrag weder die Ansicht noch deren Zustand festhält (kein
/// Haltezyklus, der das Abbrechen beim Abbau des Stacks verhinderte) und die Abläufe ohne Oberfläche prüfbar sind.
struct TopShelfResolutionHands {
    /// Der jetzige Link im Router (Lesen).
    var pendingLink: @MainActor () -> TopShelfDeepLink?
    /// Verbraucht den wartenden Link (Schreiben, Router).
    var consume: @MainActor () -> Void
    /// Die jetzige aktive Quelle.
    var activeSourceID: @MainActor () -> UUID?
    /// Die jetzige Generation des Home-Stacks (`homeRevealGeneration`).
    var stackGeneration: @MainActor () -> Int
    /// Die Katalogabfrage (suspendiert).
    var lookup: @Sendable (TopShelfDeepLink) async -> CachedChannelSnapshot?
    /// Setzt das Ziel (Schreiben, Ansicht).
    var apply: @MainActor (TopShelfDestination?) -> Void
}

enum TopShelfLinkResolver {
    /// **Die Auswertung eines wartenden Links.** Konsumiert erst nach einer Entscheidung; `keepPending` lässt den Link stehen. Beide Wege, die den Router
    /// verändern, gehen durch `TopShelfLinkRouting.mayAct` mit der Identität des Auftrags.
    @MainActor
    static func resolve(
        identity: TopShelfLinkRouting.ResolutionIdentity, sources: [Source], hands: TopShelfResolutionHands
    ) async {
        let link = identity.link
        let (activeSource, keepPending) = TopShelfLinkRouting.resolvePendingLink(
            link: link, sources: sources, activeSourceID: identity.activeSourceID
        )
        guard !keepPending else { return }
        guard let activeSource else {
            // Endgültig gegenstandslos (fremde oder keine aktive Quelle) — verwerfen, ohne den Katalog zu fragen. Auch dieser Verbrauch gehört dem Auftrag
            // seiner Entstehung: Er verbraucht nur den Link seines Auslösers.
            guard mayAct(identity, hands) else { return }
            hands.consume()
            return
        }
        let snapshot = await hands.lookup(link)
        // Erst hinter dem `await` steht fest, ob dieses Ergebnis überhaupt noch jemanden interessiert.
        guard mayAct(identity, hands),
              TopShelfLinkRouting.mayApplyResult(
                  for: link, resolvedSourceID: activeSource.id, pendingLink: hands.pendingLink(),
                  activeSourceID: hands.activeSourceID(), isCancelled: Task.isCancelled
              )
        else { return }
        // Auch ein erfolgloser Lookup ist eine Entscheidung: Der Katalog der aktiven Quelle kennt den Titel nicht — erneutes Versuchen brächte dasselbe Ergebnis.
        hands.apply(TopShelfLinkRouting.destination(for: link, activeSource: activeSource, snapshot: snapshot))
        hands.consume()
    }

    @MainActor
    private static func mayAct(_ identity: TopShelfLinkRouting.ResolutionIdentity, _ hands: TopShelfResolutionHands) -> Bool {
        TopShelfLinkRouting.mayAct(
            identity: identity, pendingLink: hands.pendingLink(), activeSourceID: hands.activeSourceID(),
            stackGeneration: hands.stackGeneration(), isCancelled: Task.isCancelled
        )
    }
}

#if os(tvOS)
/// Hängt die programmatische Detail-Destination an den Home-Stack und konsumiert wartende
/// Links aus dem Router. Muster `pendingSourceEditID`/`SettingsView`: `.task(id:)` statt
/// `.onChange`, damit auch der Fall greift, in dem diese Ansicht wegen des Tab-Wechsels
/// ERST JETZT entsteht (Regelfall bei kaltem App-Start über einen Link).
struct TopShelfLinkNavigationModifier: ViewModifier {
    @Environment(AppRouter.self) private var router
    @Environment(\.modelContext) private var modelContext
    /// Dieselbe Quellen-Abfrage wie `AppRootView` — der Link braucht das `Source`-Model
    /// für die Routing-Entscheidung (Xtream gegen M3U).
    @Query private var sources: [Source]
    /// Der COMMITTED-Stand (derselbe Schlüssel wie `AppRootView`): Während eines laufenden
    /// Quellenwechsels reißt `.id(homeRevealGeneration)` diesen Stack ohnehin ab — ein
    /// wartender Link stirbt dann mit, statt gegen einen halb gewechselten Kontext zu laufen.
    @AppStorage(ActiveSourceStore.defaultsKey) private var activeSourceIDRaw: String = ""
    @Environment(SourceSwitchCoordinator.self) private var coordinator
    @State private var destination: TopShelfDestination?
    @State private var resolution = ResolutionOwner()

    private var activeSourceID: UUID? { UUID(uuidString: activeSourceIDRaw) }

    func body(content: Content) -> some View {
        content
            .navigationDestination(item: $destination) { destination in
                switch destination {
                case .movie(let snapshot, let source):
                    movieEntry(snapshot: snapshot, source: source)
                case .series(let snapshot, let source):
                    // B-908 P4d-2 (TV7): die Hülle der Xtream-Serienseite, damit der Link die Seite mit Fassungswahl öffnet — wie der
                    // Film über `MovieDetailEntry`. Ohne Weiterschauen-Folge (Top Shelf kennt keine bevorzugte Folge).
                    seriesEntry(snapshot: snapshot, source: source)
                }
            }
            // **Die ID trägt Link UND Quellenlage**. Hinge sie nur am
            // Link, liefe die Auswertung genau einmal — beim Kaltstart also, während `@Query`
            // noch leer ist — und ein späteres Eintreffen der Quellen holte nichts nach.
            // Dieselbe Lehre wie beim zweiten Auslöser in `SettingsView`.
            //
            // **Kein `.task(id:)` (B-908 P4d-2, Befund aus UF14):** Dieser Modifier steht am Wurzelinhalt des Stacks. Verdeckt eine gepushte Detailseite die Wurzel,
            // ist sie „verschwunden“; ein `.task` ist an das Erscheinen gebunden und startet bei einer geänderten ID dann **nicht** neu (belegt: zwischen
            // `disappear` und der Rückkehr lief keine Auswertung). Ein zweiter Link bei offener Seite blieb deshalb stehen, bis der Nutzer zurückging.
            // `onChange` meldet Änderungen auch an der verdeckten Wurzel. Den Auftrag hält ein Besitzer, der beim Abbau des Stacks (Quellenwechsel,
            // `.id(homeRevealGeneration)`) abbricht, so wie es das `.task` tat; ein neuer Auslöser ersetzt den alten Auftrag.
            .onChange(of: trigger, initial: true) { _, _ in startResolution() }
    }

    /// Der laufende Auswertungsauftrag. Sein `isolated deinit` bricht ihn ab, wenn der Zustand des Stacks verworfen wird. **Der Auftrag hält den Besitzer nicht** (er fängt
    /// nur Werte und Closures ein, nie den Modifier), sonst verhinderte er genau dieses Abbrechen.
    @MainActor
    private final class ResolutionOwner {
        var task: Task<Void, Never>?
        isolated deinit { task?.cancel() }
    }

    private var trigger: PendingLinkTrigger {
        PendingLinkTrigger(link: router.pendingTopShelfLink, sourceIDs: sources.map(\.id), activeSourceID: activeSourceID)
    }

    /// Ersetzt den laufenden Auftrag durch einen neuen, **gebunden an seinen Auslöser**: Link, aktive Quelle und Stack-Generation werden jetzt festgehalten. Der alte
    /// Auftrag wird abgebrochen; was er trotzdem noch täte, verhindert `TopShelfLinkRouting.mayAct` an jedem Weg, der den Router verändert.
    private func startResolution() {
        resolution.task?.cancel()
        resolution.task = nil
        guard let link = router.pendingTopShelfLink else { return }
        let identity = TopShelfLinkRouting.ResolutionIdentity(link: link, activeSourceID: activeSourceID, stackGeneration: coordinator.homeRevealGeneration)
        let container = modelContext.container
        let router = router
        let coordinator = coordinator
        let destinationBinding = $destination
        let hands = TopShelfResolutionHands(
            pendingLink: { router.pendingTopShelfLink },
            consume: { _ = router.consumeTopShelfLink() },
            activeSourceID: { ActiveSourceStore.storedID() },
            stackGeneration: { coordinator.homeRevealGeneration },
            lookup: { link in
                let repository = ChannelCacheRepository.make(modelContainer: container)
                return (try? await repository.channelSnapshot(sourceID: link.sourceID, streamID: link.streamID, kind: link.kind)) ?? nil
            },
            apply: { destinationBinding.wrappedValue = $0 }
        )
        let sources = sources
        resolution.task = Task { await TopShelfLinkResolver.resolve(identity: identity, sources: sources, hands: hands) }
    }

    /// Die Filmseite hinter dem Link; im Prüfstand (DEBUG) wie bei der Serie über `TopShelfDebugSeams.movieEntry` mit netzfreien Lesern.
    private func movieEntry(snapshot: CachedChannelSnapshot, source: SourceSnapshot) -> MovieDetailEntry {
        #if DEBUG
        if let make = TopShelfDebugSeams.movieEntry { return make(snapshot, source) }
        #endif
        return MovieDetailEntry(snapshot: snapshot, source: source)
    }

    /// Die Serienseite hinter dem Link. Im Prüfstand (DEBUG) kann `TopShelfDebugSeams.seriesEntry` die netzfreien Leser einsetzen; der
    /// Weg bis hierher (Link, Auflösung der Quelle, Katalogsuche, `destination(for:)`) bleibt der echte.
    private func seriesEntry(snapshot: CachedChannelSnapshot, source: SourceSnapshot) -> SeriesDetailEntry {
        #if DEBUG
        if let make = TopShelfDebugSeams.seriesEntry { return make(snapshot, source) }
        #endif
        return SeriesDetailEntry(snapshot: snapshot, source: source)
    }

    /// Auslöser-Identität der Auswertung: jede Änderung an Link, Quellenliste oder aktiver
    /// Quelle startet einen neuen Versuch.
    private struct PendingLinkTrigger: Equatable {
        let link: TopShelfDeepLink?
        let sourceIDs: [UUID]
        let activeSourceID: UUID?
    }
}

#if DEBUG
/// **Prüfnaht des Prüfstands** (B-908 P4d-2, UF14; nur DEBUG): Der Prüfstand `TVVersionHarness` setzt hier eine Fabrik, die die
/// Serienseite mit netzfreien Lesern baut. In der App ist sie immer `nil`.
@MainActor
enum TopShelfDebugSeams {
    static var seriesEntry: ((CachedChannelSnapshot, SourceSnapshot) -> SeriesDetailEntry)?
    static var movieEntry: ((CachedChannelSnapshot, SourceSnapshot) -> MovieDetailEntry)?
}
#endif

extension View {
    /// Nur im Home-Stack anbringen — die Destination gehört zum Inhaltskontext des Home-Tabs,
    /// und `openTopShelfLink` holt diesen Tab vor dem Konsum nach vorn.
    func topShelfLinkNavigation() -> some View {
        modifier(TopShelfLinkNavigationModifier())
    }
}
#endif
