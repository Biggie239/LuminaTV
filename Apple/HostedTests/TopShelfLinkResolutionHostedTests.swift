import Foundation
import Testing
import IPTVModels
import IPTVSync
import IPTVTopShelf
@testable import IPTVPlayer_iOS

/// B-908 P4d-2 (Fehlerklasse „Ein Auftrag wirkt nur unter der Identität seiner Entstehung“): die Auswertung eines wartenden Top-Shelf-Links.
/// Den Modifier selbst gibt es nur auf tvOS; der Ablauf (`TopShelfLinkResolver`) und die Entscheidung (`TopShelfLinkRouting.mayAct`) sind geteilt und werden hier mit
/// einer erfundenen Welt aus Router, Quelle, Stack-Generation und blockierbarer Katalogabfrage geprüft.
///
/// **Alle Wege, die den Link verbrauchen oder das Ziel setzen**, und ihre Prüfung (`mayAct`, dieselbe an jedem):
/// 1. sofortiges Verwerfen ohne Lookup (fremde Quelle): `verwerfenGiltNurFuerDenLinkDesAusloesers`, `einAbgebrochenerAuftragVerwirftNichts`, `derGueltigeAuftragVerwirftDenEigenenLink`
/// 2. Verbrauch nach dem Lookup: `einAltesErgebnisNachStackAbrissVerbrauchtNichts`, `derGueltigeAuftragSetztZielUndVerbraucht`
/// 3. Setzen des Ziels (zusammen mit 2, vor dem Verbrauch): dieselben Tests prüfen `applied`.
@MainActor
@Suite(.serialized) struct TopShelfLinkResolutionHostedTests {
    /// Die erfundene Welt: was der Auftrag liest und schreibt, mit einem blockierbaren Lookup.
    @MainActor final class World {
        var pending: TopShelfDeepLink?
        var activeSourceID: UUID?
        var generation = 1
        private(set) var applied: [TopShelfDestination?] = []
        private(set) var consumed = 0
        private(set) var lookups: [String] = []
        var holdLookup = false
        private var held: [CheckedContinuation<Void, Never>] = []
        private var gate: [CheckedContinuation<Void, Never>] = []

        func hands() -> TopShelfResolutionHands {
            TopShelfResolutionHands(
                pendingLink: { [unowned self] in pending },
                consume: { [unowned self] in pending = nil; consumed += 1 },
                activeSourceID: { [unowned self] in activeSourceID },
                stackGeneration: { [unowned self] in generation },
                lookup: { [unowned self] link in await lookup(link) },
                apply: { [unowned self] in applied.append($0) }
            )
        }

        private func lookup(_ link: TopShelfDeepLink) async -> CachedChannelSnapshot? {
            lookups.append(link.streamID)
            if holdLookup { await withCheckedContinuation { held.append($0) } }
            return CachedChannelSnapshot(streamID: link.streamID, name: "Titel", kind: link.kind, sourceID: link.sourceID)
        }

        var heldCount: Int { held.count }
        func releaseLookups() { holdLookup = false; let waiting = held; held = []; waiting.forEach { $0.resume() } }
        /// Hält einen Auftrag **vor seinem ersten Lauf** an (der Task wartet auf das Tor, bevor er `resolve` ruft).
        func waitAtGate() async { await withCheckedContinuation { gate.append($0) } }
        func openGate() { let waiting = gate; gate = []; waiting.forEach { $0.resume() } }
        var gateWaiting: Int { gate.count }
    }

    private func link(_ kind: ChannelKind = .series, source: UUID, stream: String = "1") -> TopShelfDeepLink {
        TopShelfDeepLink(kind: kind, sourceID: source, streamID: stream)!
    }

    private func settle(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<500 where !condition() { await Task.yield() }
    }

    private func identity(_ link: TopShelfDeepLink, active: UUID?, generation: Int = 1) -> TopShelfLinkRouting.ResolutionIdentity {
        .init(link: link, activeSourceID: active, stackGeneration: generation)
    }

    // MARK: - Reine Entscheidung

    @Test func mayActVerlangtAlleVierBedingungenZugleich() {
        let source = UUID()
        let a = link(source: source, stream: "1")
        let b = link(source: source, stream: "2")
        let id = identity(a, active: source)
        func decide(
            pending: TopShelfDeepLink? = a, active: UUID? = source, generation: Int = 1, cancelled: Bool = false
        ) -> Bool {
            TopShelfLinkRouting.mayAct(identity: id, pendingLink: pending, activeSourceID: active, stackGeneration: generation, isCancelled: cancelled)
        }
        #expect(decide(), "Gegenprobe: alles gleich")
        #expect(!decide(cancelled: true), "abgebrochen")
        #expect(!decide(generation: 2), "anderer Stack, gleiche aktive Quelle")
        #expect(!decide(pending: b), "anderer Link im Router")
        #expect(!decide(pending: nil), "kein Link mehr im Router")
        #expect(!decide(active: UUID()), "andere aktive Quelle")
        #expect(!decide(active: nil), "keine aktive Quelle mehr")
    }

    // MARK: - Weg 1: sofortiges Verwerfen ohne Lookup

    /// Gegenprobe: Der gültige Auftrag verwirft den Link seines Auslösers (fremde Quelle), ohne den Katalog zu fragen.
    @Test func derGueltigeAuftragVerwirftDenEigenenLink() async {
        let aktiv = Source(kind: .xtream, displayName: "Aktiv")
        let fremd = Source(kind: .xtream, displayName: "Fremd")
        let world = World()
        let l = link(source: fremd.id)
        world.pending = l
        world.activeSourceID = aktiv.id
        await TopShelfLinkResolver.resolve(identity: identity(l, active: aktiv.id), sources: [aktiv, fremd], hands: world.hands())
        #expect(world.consumed == 1)
        #expect(world.pending == nil)
        #expect(world.lookups.isEmpty, "ohne Lookup")
        #expect(world.applied.isEmpty)
    }

    /// (b) Ein ersetzter Auftrag vor seinem ersten Lauf mit „endgültig verwerfen“ verbraucht den **neuen** Link nicht.
    @Test func verwerfenGiltNurFuerDenLinkDesAusloesers() async {
        let aktiv = Source(kind: .xtream, displayName: "Aktiv")
        let fremd = Source(kind: .xtream, displayName: "Fremd")
        let world = World()
        let alt = link(source: fremd.id, stream: "alt")
        let neu = link(source: aktiv.id, stream: "neu")
        world.pending = neu // der Router trägt inzwischen den neuen Link
        world.activeSourceID = aktiv.id
        await TopShelfLinkResolver.resolve(identity: identity(alt, active: aktiv.id), sources: [aktiv, fremd], hands: world.hands())
        #expect(world.consumed == 0, "Der ersetzte Auftrag verbraucht den neuen Link nicht")
        #expect(world.pending == neu)
    }

    /// (b) Ein abgebrochener Auftrag, dessen Closure trotzdem läuft, verwirft nichts — auch nicht den Link seines eigenen Auslösers.
    @Test func einAbgebrochenerAuftragVerwirftNichts() async {
        let aktiv = Source(kind: .xtream, displayName: "Aktiv")
        let fremd = Source(kind: .xtream, displayName: "Fremd")
        let world = World()
        let l = link(source: fremd.id)
        world.pending = l
        world.activeSourceID = aktiv.id
        let hands = world.hands()
        let id = identity(l, active: aktiv.id)
        let sources = [aktiv, fremd]
        let task = Task { @MainActor in
            await world.waitAtGate()
            await TopShelfLinkResolver.resolve(identity: id, sources: sources, hands: hands)
        }
        await settle { world.gateWaiting == 1 }
        task.cancel()
        world.openGate()
        await task.value
        #expect(world.consumed == 0, "abgebrochen: kein Verbrauch")
        #expect(world.pending == l)
    }

    // MARK: - Weg 2 und 3: Verbrauch und Ziel nach dem Lookup

    /// Gegenprobe: Der gültige Auftrag setzt das Ziel und verbraucht seinen Link.
    @Test func derGueltigeAuftragSetztZielUndVerbraucht() async {
        let source = Source(kind: .xtream, displayName: "Aktiv")
        let world = World()
        let l = link(source: source.id)
        world.pending = l
        world.activeSourceID = source.id
        await TopShelfLinkResolver.resolve(identity: identity(l, active: source.id), sources: [source], hands: world.hands())
        #expect(world.lookups == ["1"])
        #expect(world.applied.count == 1)
        if case .series? = world.applied.first ?? nil {} else { Issue.record("erwartet .series") }
        #expect(world.consumed == 1)
        #expect(world.pending == nil)
    }

    /// (a) Angehaltener Lookup, dann Stack-Abriss bei **gleicher** aktiver Quell-ID, dann Freigabe des alten Rücklaufs: kein Verbrauch, kein Ziel. Der neue Stack
    /// öffnet den Link.
    @Test func einAltesErgebnisNachStackAbrissVerbrauchtNichts() async {
        let source = Source(kind: .xtream, displayName: "Aktiv")
        let world = World()
        let l = link(source: source.id)
        world.pending = l
        world.activeSourceID = source.id
        world.holdLookup = true
        let hands = world.hands()
        let alt = identity(l, active: source.id, generation: 1)
        let old = Task { @MainActor in await TopShelfLinkResolver.resolve(identity: alt, sources: [source], hands: hands) }
        await settle { world.heldCount == 1 }
        // Der alte Stack wird abgebaut, ein neuer entsteht (Generation steigt), die aktive Quelle bleibt dieselbe.
        world.generation = 2
        world.releaseLookups()
        await old.value
        #expect(world.applied.isEmpty, "Der alte Stack setzt kein Ziel")
        #expect(world.consumed == 0, "und verbraucht den Link nicht")
        #expect(world.pending == l)
        // Der neue Stack übernimmt den noch wartenden Link.
        await TopShelfLinkResolver.resolve(identity: identity(l, active: source.id, generation: 2), sources: [source], hands: world.hands())
        #expect(world.applied.count == 1)
        #expect(world.consumed == 1)
        #expect(world.pending == nil)
    }

    /// Ein zweiter Link trifft während des Lookups ein: Das alte Ergebnis darf weder navigieren noch den neuen Link verbrauchen (bleibt gültig, Bestandsregel).
    @Test func einAltesErgebnisUeberschreibtKeinenNeuerenLink() async {
        let source = Source(kind: .xtream, displayName: "Aktiv")
        let world = World()
        let alt = link(source: source.id, stream: "alt")
        let neu = link(source: source.id, stream: "neu")
        world.pending = alt
        world.activeSourceID = source.id
        world.holdLookup = true
        let hands = world.hands()
        let id = identity(alt, active: source.id)
        let task = Task { @MainActor in await TopShelfLinkResolver.resolve(identity: id, sources: [source], hands: hands) }
        await settle { world.heldCount == 1 }
        world.pending = neu
        world.releaseLookups()
        await task.value
        #expect(world.applied.isEmpty)
        #expect(world.consumed == 0)
        #expect(world.pending == neu)
    }
}
