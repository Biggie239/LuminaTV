import Foundation
import SwiftData
import Testing
import IPTVMetadata
@testable import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908: Die **echte Kette** des Betriebs für den Abschluss der Titelkennungs-Reparatur — Koordinator
/// (`SeriesDirectoryHealCoordinator`), Reparaturlauf (`TitleKeyReheal`, schreibt den Stempel), Beobachter und Ankündigung
/// (`TitleKeyRehealAnnouncement`, Reparaturstand) —, nur mit eigenem Koordinator statt des gemeinsamen. Nichts davon ist ersetzt.
@MainActor enum TitleKeyRehealHosted {
    // Nur der Reparaturabschluss soll die Fläche wecken. Der Hintergrundauftrag erbt die
    // lokale Sperre für den anschließenden, unabhängigen Schreibvorgang auf Favoriten.
    /// Startet die Reparatur der Quelle und kehrt zurück, sobald der Reparaturstand der Quelle gestiegen ist (Quittung, keine Frist; die
    /// Obergrenze zählt Runden und schlägt als Fehler an, statt den Lauf am Wächter zu verlieren).
    static func complete(container: ModelContainer, sourceID: UUID) async {
        let coordinator = SeriesDirectoryHealCoordinator()
        await TitleKeyRehealAnnouncement.install(on: coordinator, stand: .shared)
        let before = TitleKeyRehealStand.shared.stand(for: sourceID)
        await TitleStampingReleaseGate.$testOverride.withValue(false) {
            await coordinator.ensureHealed(container: container, sourceID: sourceID)
        }
        await waitForStand(above: before, sourceID: sourceID)
        await coordinator.cancelInFlightWork()
    }

    /// Wie `complete`, aber der Beobachter wird **erst nach dem gespeicherten Abschluss** angemeldet (Startverlust): Der Lauf
    /// ist fertig, bevor jemand zuhört; die Anmeldung muss den Abschluss nachgeliefert bekommen.
    static func completeBeforeTheObserverListens(container: ModelContainer, sourceID: UUID) async {
        let coordinator = SeriesDirectoryHealCoordinator()
        let before = TitleKeyRehealStand.shared.stand(for: sourceID)
        await TitleStampingReleaseGate.$testOverride.withValue(false) {
            await coordinator.ensureHealed(container: container, sourceID: sourceID)
        }
        var rounds = 0
        while !(await coordinator.stampedSourcesForTest.contains(sourceID)), rounds < 3_000 {
            try? await Task.sleep(for: .milliseconds(2))
            rounds += 1
        }
        #expect(TitleKeyRehealStand.shared.stand(for: sourceID) == before, "Voraussetzung: bisher hörte niemand zu")
        await TitleKeyRehealAnnouncement.install(on: coordinator, stand: .shared)
        await waitForStand(above: before, sourceID: sourceID)
        await coordinator.cancelInFlightWork()
    }

    /// Die Reparatur speichert ihren Stempel, dann **öffnet und schließt ein Import** (er scheitert: kein Katalogwechsel), und die App gibt ihre
    /// Reservierung frei, bevor die Zustellung wirkt. Das nachgelieferte Signal wird erst nach dieser Freigabe an der
    /// Schreibstelle angewendet; die Fläche muss gebündelt neu lesen. Echte Reparatur, echter Koordinator, echte Registry.
    static func completeAcrossAFailedImport(container: ModelContainer, sourceID: UUID) async {
        let inbox = SignalInbox()
        let coordinator = SeriesDirectoryHealCoordinator(titleHeal: { container, sourceID, onStamped in
            let cache = ChannelCacheRepository.make(modelContainer: container)
            try? await cache.rehealTitleKeysIfNeeded(sourceID: sourceID, onStamped: onStamped)
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(1)) }
        })
        await coordinator.observeTitleKeyStamps { inbox.add($0) }
        let reservation = ImportActivityRegistry.shared.reserve(sourceID: sourceID, owner: UUID())
        #expect(reservation != nil, "Voraussetzung: die App reserviert den Import")
        let before = TitleKeyRehealStand.shared.stand(for: sourceID)
        await coordinator.ensureHealed(container: container, sourceID: sourceID)
        // Der Stempel ist gespeichert (die Reparatur lief durch); der Auftrag hängt danach bis zum Abbruch durch den Import.
        func stamp() -> Int { (try? ModelContext(container).fetch(FetchDescriptor<CachedSourceMeta>()).first?.vodTitleKeyVersion) ?? -1 }
        var rounds = 0
        while stamp() != TitleIdentity.ruleVersion, rounds < 3_000 {
            try? await Task.sleep(for: .milliseconds(2))
            rounds += 1
        }
        #expect(stamp() == TitleIdentity.ruleVersion, "der Stempel ist gespeichert")
        await coordinator.beginImport(sourceID: sourceID)
        await coordinator.endImport(sourceID: sourceID)
        if let reservation { ImportActivityRegistry.shared.release(reservation) }
        let signal = inbox.signals.last
        #expect(signal != nil, "das Ende des Imports stellt den Abschluss nach")
        if let signal { #expect(TitleKeyRehealStand.shared.note(signal), "gültig trotz freigegebener Reservierung") }
        #expect(TitleKeyRehealStand.shared.stand(for: sourceID) == before + 1)
        await coordinator.cancelInFlightWork()
    }

    final class SignalInbox: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [TitleKeyStampSignal] = []
        var signals: [TitleKeyStampSignal] { lock.withLock { list } }
        func add(_ signal: TitleKeyStampSignal) { lock.withLock { list.append(signal) } }
    }

    static func waitForStand(above before: Int, sourceID: UUID) async {
        var rounds = 0
        while TitleKeyRehealStand.shared.stand(for: sourceID) == before, rounds < 3_000 {
            try? await Task.sleep(for: .milliseconds(2))
            rounds += 1
        }
        #expect(TitleKeyRehealStand.shared.stand(for: sourceID) > before, "der Abschluss der Reparatur hat den Reparaturstand nicht gehoben")
    }

    /// Das Serienraster startet beim Öffnen die gemeinsame Wartung. Bis zur ersten Anzeige hält
    /// ein Importfenster nur dieser Testquelle sie zurück: Sonst trägt sie die künstliche Kennung
    /// t:7 am Stern nach, die der später aus Name und Jahr berechneten Kennung widerspricht.
    static func grid(screen: GridBed.Screen, own: String, ready: (GridBed) async -> Void) async throws -> GridBed {
        let sourceID = UUID()
        if screen == .m3uSeries { ImportActivityRegistry.shared.begin(sourceID: sourceID) }
        defer { if screen == .m3uSeries { ImportActivityRegistry.shared.end(sourceID: sourceID) } }
        let bed = try await GridBed(screen: screen, writeGateOpen: true, stars: [own], sourceID: sourceID)
        await ready(bed)
        return bed
    }

    /// Macht aus dem Katalog einen Bestand von vor B-908: Stempel ungültig (Filme bzw. M3U-Serienverzeichnis), Kennungen leer. Damit die Reparatur
    /// danach **dieselben** Titel zusammenfasst, bekommen die Fassungen eine Zuordnung, aus der sie ihre Kennung rechnet: Filme eine TMDB-Nummer je
    /// Titel („Moonlit …“ 1, „Quiet …“ 2), M3U-Serien ein Jahr im Titel (Namen ohne Jahr haben keine Kennung).
    static func makeStale(container: ModelContainer, directory: Bool = false) throws {
        let context = container.mainContext
        let meta = try #require(try context.fetch(FetchDescriptor<CachedSourceMeta>()).first)
        // Die Serien-Ableitung steht aktuell: Sonst baut der Koordinator das Verzeichnis vorher neu auf und hebt dabei die Serien-Revision,
        // ein zweiter, **früherer** Auslöser, der den Nachlauf des Abschlusses verdecken würde.
        if try context.fetch(FetchDescriptor<CachedSeriesDerivation>()).isEmpty {
            context.insert(CachedSeriesDerivation(sourceID: meta.sourceID, version: SeriesGrouping.derivationVersion))
        }
        if directory { meta.seriesDirectoryTitleKeyVersion = 0 } else { meta.setTitleKeyVersion(0, for: .vod) }
        for row in try context.fetch(FetchDescriptor<CachedChannel>()) {
            row.titleKey = ""
            row.providerTMDBID = row.name.hasPrefix("Moonlit") ? 1 : (row.name.hasPrefix("Quiet") ? 2 : row.providerTMDBID)
        }
        for row in try context.fetch(FetchDescriptor<CachedSeries>()) {
            row.titleKey = ""
            if !row.displayTitle.hasSuffix(")") { row.displayTitle += " (2020)" }
        }
        try context.save()
    }
}
#endif
