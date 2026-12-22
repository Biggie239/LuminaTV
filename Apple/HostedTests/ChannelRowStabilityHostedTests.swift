import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVEPG
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-898 R8a-2 (Fassung 2, F5): **Die Senderzeile springt nicht, wenn Jetzt/Gleich eintrifft.**
///
/// Dieselbe sichtbare Zeile wird zweimal vermessen: zuerst ohne Programmdaten (die Antwort des Lesers ist
/// zurückgehalten), dann nach dem nachträglichen Einspeisen von Jetzt/Gleich mit **langem Titel**. Verglichen werden
/// Höhe der Zeile und **Position der Folgezeile** je Schriftstufe — bei Bedienungshilfe-Größen mit zweizeiligem Titel.
///
/// **Deterministisch:** feste Fensterbreite, eigener Speicher im Arbeitsspeicher (kein Host-Zustand), eigener
/// Leser, dessen Antwort das Tor freigibt; die Programmzeiten hängen an der aktuellen Zeit.
///
/// **Grüne Ausgangsstufen sind zulässig, wenn benannt:** Wo schon vor dem Umbau das Logofeld die Höhe bestimmte,
/// bleibt die Zeile auch vorher stabil. Welche Stufen das waren, steht im Bericht des PRs.
@Suite @MainActor struct ChannelRowStabilityHostedTests {
    private final class Sink {
        var frames: [String: CGRect] = [:]
    }

    /// Hält die Antwort des Lesers zurück, bis der Test das Tor öffnet.
    private actor Gate {
        private var isOpen = false
        func wait() async {
            while !isOpen { try? await Task.sleep(for: .milliseconds(10)) }
        }
        func open() { isOpen = true }
    }

    private struct GatedReader: NowNextReading {
        let gate: Gate
        let result: NowNext
        func nowNext(
            _ lookup: LiveProgrammeLayout.ChannelLookup, sourceID: UUID, at: Date
        ) async throws -> NowNext {
            await gate.wait()
            return result
        }
    }

    static let longTitle =
        "Ein außergewöhnlich langer Sendungstitel, der in jeder Schriftstufe über die Zeilenbreite hinausläuft"

    private let sourceID = UUID()

    /// Setzt die Ansicht in ein eigenes Fenster der Test-Szene (Muster der übrigen Messtests).
    private func present<Root: View>(
        _ root: Root, size: CGSize
    ) throws -> (UIHostingController<Root>, UIWindow) {
        let host = UIHostingController(rootView: root)
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
            "keine Fenster-Szene im Test-Host"
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.rootViewController = host
        window.makeKeyAndVisible()
        return (host, window)
    }

    private func programme(at now: Date) -> NowNext {
        NowNext(
            now: ProgrammeInfo(
                title: Self.longTitle, start: now.addingTimeInterval(-1_800), stop: now.addingTimeInterval(1_800)
            ),
            next: ProgrammeInfo(
                title: Self.longTitle, start: now.addingTimeInterval(1_800), stop: now.addingTimeInterval(5_400)
            )
        )
    }

    /// Die Zeilen eines Satzes: Zeile A mit Speicher (bekommt später das Programm), darunter Zeile B als Folgezeile.
    private struct Measurement {
        let heightA: CGFloat
        let minYB: CGFloat
    }

    private struct Result {
        let before: Measurement
        let after: Measurement
    }

    /// - Parameters:
    ///   - mode: Der Layoutmodus der Liste, wie ihn der Bildschirm aus (Programm an/aus, Quellsignal) bildet.
    ///   - kind: Inhaltsart der Zeile A (die Zeile mit Speicher); Folgezeile B ist immer ein Live-Sender ohne Speicher.
    private func measure(
        width: CGFloat, type: DynamicTypeSize, height: CGFloat = 1_200,
        mode: ChannelRowLayoutMode = .programmeBlock, kind: ChannelKind = .live
    ) async throws -> Result {
        let gate = Gate()
        let store = NowNextViewStore(reader: GatedReader(gate: gate, result: programme(at: .now)), sourceID: sourceID)
        let channelA = CachedChannelSnapshot(streamID: "a", name: "Erster Sender", kind: kind, sourceID: sourceID)
        let channelB = CachedChannelSnapshot(streamID: "b", name: "Zweiter Sender", kind: .live, sourceID: sourceID)
        let sink = Sink()
        let root = VStack(spacing: 0) {
            ChannelRow(channel: channelA, nowNextStore: store, layoutMode: mode).designMeasured("row-a")
            ChannelRow(channel: channelB, nowNextStore: nil, layoutMode: mode).designMeasured("row-b")
            Spacer(minLength: 0)
        }
        .environment(\.horizontalSizeClass, .compact)
        .environment(\.dynamicTypeSize, type)
        .frame(width: width, height: height, alignment: .topLeading)
        .measuredLogoFieldClass()
        .coordinateSpace(.named(DesignMeasure.space))
        .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
        .ignoresSafeArea()
        let (host, window) = try present(root, size: CGSize(width: width, height: height))
        defer { window.isHidden = true }
        host.view.layoutIfNeeded()

        func settled(_ isReady: () -> Bool) async -> Bool {
            var stable = 0
            var previous: [String: CGRect]?
            for _ in 0..<150 {
                try? await Task.sleep(for: .milliseconds(40))
                host.view.layoutIfNeeded()
                let current = sink.frames
                stable = (isReady() && current == previous && current["row-a"] != nil && current["row-b"] != nil)
                    ? stable + 1 : 0
                previous = current
                if stable >= 3 { return true }
            }
            return false
        }

        // Vorher: Der Leser hält die Antwort zurück, Zeile A steht ohne Programm da.
        try #require(await settled { true }, "Zeilen vor dem Programm nicht ausgelegt")
        let rowA0 = try #require(sink.frames["row-a"])
        let rowB0 = try #require(sink.frames["row-b"])

        // Nachher: Tor auf, Jetzt/Gleich trifft ein, die Zeile baut sich neu auf.
        await gate.open()
        let lookup = try #require(
            LiveProgrammeLayout.channelLookup(tvgID: nil, name: channelA.name, epgName: nil, shiftSeconds: nil)
        )
        try #require(await settled { store.entry(for: lookup) != nil }, "Zeile nach dem Programm nicht ausgelegt")
        try #require(store.entry(for: lookup)?.now?.title == Self.longTitle, "Programm nicht eingetroffen")
        let afterFrames = sink.frames
        let rowA1 = try #require(afterFrames["row-a"])
        let rowB1 = try #require(afterFrames["row-b"])
        return Result(
            before: Measurement(heightA: rowA0.height, minYB: rowB0.minY),
            after: Measurement(heightA: rowA1.height, minYB: rowB1.minY)
        )
    }

    private nonisolated static let steps: [DynamicTypeSize] = [
        .xSmall, .large, .xxxLarge, .accessibility1, .accessibility2, .accessibility3, .accessibility5
    ]

    @Test(arguments: steps)
    func rowDoesNotMoveWhenTheProgrammeArrives(type: DynamicTypeSize) async throws {
        let result = try await measure(width: 393, type: type)
        #expect(
            abs(result.before.heightA - result.after.heightA) < 0.5,
            "Zeilenhöhe \(result.before.heightA) → \(result.after.heightA) bei \(type)"
        )
        #expect(
            abs(result.before.minYB - result.after.minYB) < 0.5,
            "Folgezeile \(result.before.minYB) → \(result.after.minYB) bei \(type)"
        )
    }

    @Test(arguments: [393.0, 820.0] as [CGFloat])
    func rowDoesNotMoveAtTheWidthsOfPhoneAndPad(width: CGFloat) async throws {
        let result = try await measure(width: width, type: .large)
        #expect(abs(result.before.heightA - result.after.heightA) < 0.5, "Zeilenhöhe bei \(width) pt")
        #expect(abs(result.before.minYB - result.after.minYB) < 0.5, "Folgezeile bei \(width) pt")
    }

    private struct SourceQueryFailed: Error {}

    /// Die Wege, auf denen die Höhenwahl von der Ladeentscheidung abweichen könnte — jeder mit dem Modus, den der
    /// Bildschirm daraus bildet (`ChannelGroupScreen.rowLayoutMode` ruft `ChannelRowLayoutMode.resolve`). Programm trifft
    /// danach ein (Speicher läuft, oder — bei „nachweislich kein Programm“ — trifft doch Programm ein, etwa durch einen
    /// Import mitten im Betrachten). Die Zeile darf sich in **keinem** Fall bewegen.
    ///
    /// Weg „Quellsignal anfangs unbekannt“, „Quellabfrage fehlgeschlagen“, „vorhanden“ und
    /// „nachweislich kein Programm“. „EPG aus“ hat keinen Speicher (kein Programm kann eintreffen) und steht in
    /// `compactRowsHaveOneHeightPerTextSize`.
    private nonisolated static let sourceSignals: [(String, SourceProgrammeSignal)] = [
        ("unbekannt", .unknown),
        ("Abfrage fehlgeschlagen", SourceProgrammeSignal(readResult: .failure(SourceQueryFailed()))),
        ("vorhanden", .available),
        ("nachweislich kein Programm", .absent)
    ]

    @Test(arguments: sourceSignals.map(\.0), [DynamicTypeSize.large, .accessibility3])
    func rowDoesNotMoveForAnySourceSignalWhenTheProgrammeArrives(name: String, type: DynamicTypeSize) async throws {
        let signal = try #require(Self.sourceSignals.first { $0.0 == name }?.1)
        let mode = ChannelRowLayoutMode.resolve(showsProgramme: true, signal: signal)
        let result = try await measure(width: 393, type: type, mode: mode)
        #expect(
            abs(result.before.heightA - result.after.heightA) < 0.5,
            "Quellsignal \(name), \(type): Höhe \(result.before.heightA) → \(result.after.heightA)"
        )
        #expect(
            abs(result.before.minYB - result.after.minYB) < 0.5,
            "Quellsignal \(name), \(type): Folgezeile \(result.before.minYB) → \(result.after.minYB)"
        )
    }

    /// Film und Serie (Weg „Film-/Serienlisten“): Auch wenn der Speicher unter dem Namen ein Programm findet, bleibt die
    /// Zeile kompakt und ruhig — gleiche Höhe vorher/nachher, Folgezeile an derselben Stelle.
    @Test(arguments: [ChannelKind.vod, .series], [DynamicTypeSize.large, .accessibility3])
    func moviesAndSeriesRowsStayCompactWhenAProgrammeArrivesUnderTheirName(kind: ChannelKind, type: DynamicTypeSize) async throws {
        let result = try await measure(width: 393, type: type, mode: .programmeBlock, kind: kind)
        #expect(abs(result.before.heightA - result.after.heightA) < 0.5, "\(kind): Höhe \(result.before.heightA) → \(result.after.heightA)")
        #expect(abs(result.before.minYB - result.after.minYB) < 0.5, "\(kind): Folgezeile")
    }

    /// F5 / N8: Die Ansage vor und nach dem Eintreffen. Vorher nur der Sendername; nachher laufende Sendung, Ende und
    /// „Danach um HH:mm: Titel“ — aus derselben Quelle (`LiveProgrammePresentation`) wie die sichtbare Zeile.
    @Test func announcementBeforeAndAfterTheProgramme() async throws {
        let gate = Gate()
        let now = Date.now
        let result = programme(at: now)
        let store = NowNextViewStore(reader: GatedReader(gate: gate, result: result), sourceID: sourceID)
        let channel = CachedChannelSnapshot(streamID: "a", name: "Erster Sender", kind: .live, sourceID: sourceID)
        let row = ChannelRow(channel: channel, nowNextStore: store)
        #expect(row.announcementParts == ["Erster Sender"])

        await gate.open()
        let lookup = try #require(
            LiveProgrammeLayout.channelLookup(tvgID: nil, name: channel.name, epgName: nil, shiftSeconds: nil)
        )
        await store.rowAppeared(lookup, at: now)
        let time = try #require(result.next?.start).formatted(date: .omitted, time: .shortened)
        let parts = row.announcementParts
        #expect(parts.first == "Erster Sender")
        let title = Self.longTitle
        // Gleiche Schlüssel wie die Zeile, in der Sprache des Hosts (kein fester deutscher Text).
        #expect(parts.contains(String(localized: "läuft: \(String(title))")), "laufende Sendung fehlt: \(parts)")
        #expect(
            parts.contains(String(localized: "Danach um \(String(time)): \(String(title))")), "Danach-Ansage fehlt: \(parts)"
        )
        #expect(
            !parts.contains(String(localized: "Gleich: \(String(title))")), "alte Gleich-Ansage steht noch: \(parts)"
        )
    }

    /// N7, kompakte Liste („Programm aus“, Quelle ohne Programmdaten): feste Höhe je Schriftstufe — ein kurzer und ein
    /// sehr langer Sendername (bei Bedienungshilfe-Größen zweizeilig) stehen gleich hoch.
    @Test(arguments: [DynamicTypeSize.large, .accessibility1, .accessibility3])
    func compactRowsHaveOneHeightPerTextSize(type: DynamicTypeSize) async throws {
        let sink = Sink()
        let short = CachedChannelSnapshot(streamID: "a", name: "Eins", kind: .live, sourceID: sourceID)
        let long = CachedChannelSnapshot(
            streamID: "b", name: String(repeating: "Sehr langer Sendername ", count: 6), kind: .live, sourceID: sourceID
        )
        let root = VStack(spacing: 0) {
            ChannelRow(channel: short, nowNextStore: nil, layoutMode: .compact).designMeasured("row-a")
            ChannelRow(channel: long, nowNextStore: nil, layoutMode: .compact).designMeasured("row-b")
            Spacer(minLength: 0)
        }
        .environment(\.horizontalSizeClass, .compact)
        .environment(\.dynamicTypeSize, type)
        .frame(width: 393, height: 1_200, alignment: .topLeading)
        .measuredLogoFieldClass()
        .coordinateSpace(.named(DesignMeasure.space))
        .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
        .ignoresSafeArea()
        let host = UIHostingController(rootView: root)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 393, height: 1_200)
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(40))
            host.view.layoutIfNeeded()
        }
        let rowA = try #require(sink.frames["row-a"])
        let rowB = try #require(sink.frames["row-b"])
        #expect(abs(rowA.height - rowB.height) < 0.5, "kurzer Name \(rowA.height), langer Name \(rowB.height) bei \(type)")
    }
}

/// Roter Punkt (N2) und Ansage im kompakten Modus — als Erweiterung, damit der Typ unter der
/// SwiftLint-Grenze `type_body_length` bleibt.
extension ChannelRowStabilityHostedTests {
    private func frames(of root: some View) async throws -> [String: CGRect] {
        let sink = Sink()
        let wrapped = root
            .environment(\.horizontalSizeClass, .compact)
            .frame(width: 393, height: 600, alignment: .topLeading)
            .measuredLogoFieldClass()
            .coordinateSpace(.named(DesignMeasure.space))
            .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
            .ignoresSafeArea()
        let (host, window) = try present(wrapped, size: CGSize(width: 393, height: 600))
        defer { window.isHidden = true }
        for _ in 0..<15 {
            try? await Task.sleep(for: .milliseconds(40))
            host.view.layoutIfNeeded()
        }
        return sink.frames
    }

    /// Der rote Punkt (N2) folgt der **Inhaltsart**, nicht dem Layoutmodus: Film und Serie tragen ihn in jedem Modus nicht.
    @Test(arguments: [ChannelKind.vod, .series], [ChannelRowLayoutMode.compact, .programmeBlock])
    func noLiveDotOnMoviesAndSeries(kind: ChannelKind, mode: ChannelRowLayoutMode) async throws {
        let channel = CachedChannelSnapshot(streamID: "m", name: "Film", kind: kind, sourceID: sourceID)
        let found = try await frames(of: ChannelRow(channel: channel, nowNextStore: nil, layoutMode: mode))
        #expect(found[ChannelRowLogoMetrics.liveDotMeasureID] == nil, "roter Punkt an \(kind) im Modus \(mode)")
        #expect(found[ChannelRowLogoMetrics.textMeasureID] != nil, "Zeile nicht gemessen")
    }

    /// Live behält den Punkt: mit „EPG aus“ (kompakt) wie in der Liste mit Programm (Block, ohne Programm in der Hauptzeile).
    @Test(arguments: [ChannelRowLayoutMode.compact, .programmeBlock])
    func liveDotStaysOnLive(mode: ChannelRowLayoutMode) async throws {
        let channel = CachedChannelSnapshot(streamID: "l", name: "Sender", kind: .live, sourceID: sourceID)
        let found = try await frames(of: ChannelRow(channel: channel, nowNextStore: nil, layoutMode: mode))
        #expect(found[ChannelRowLogoMetrics.liveDotMeasureID] != nil, "Punkt fehlt bei Live im Modus \(mode)")
    }

    /// Die Ansage folgt der sichtbaren Zeile: Im kompakten Modus (Film, Serie, nachweislich kein Programm) sagt die Zeile
    /// kein Programm an, auch wenn der Speicher eins hält — sichtbar und ansagbar aus derselben Quelle.
    @Test(arguments: [ChannelKind.vod, .series])
    func compactRowsAnnounceNoProgramme(kind: ChannelKind) async throws {
        let now = Date.now
        let channel = CachedChannelSnapshot(streamID: "m", name: "Erster Sender", kind: kind, sourceID: sourceID)
        let lookup = try #require(
            LiveProgrammeLayout.channelLookup(tvgID: nil, name: channel.name, epgName: nil, shiftSeconds: nil)
        )
        let gate = Gate()
        await gate.open()
        let openStore = NowNextViewStore(reader: GatedReader(gate: gate, result: programme(at: now)), sourceID: sourceID)
        await openStore.rowAppeared(lookup, at: now)
        try #require(openStore.entry(for: lookup)?.now != nil, "Programm nicht eingetroffen")
        let row = ChannelRow(channel: channel, nowNextStore: openStore, layoutMode: .programmeBlock)
        #expect(row.announcementParts == ["Erster Sender"], "Ansage trägt Programm: \(row.announcementParts)")
    }
}

/// B-898 R8a-2: **Ein überholter Lebenszyklusauftrag verdrängt den Nachfolger nicht.**
///
/// Auftrag A (Import-Ende, Sperr-Epoche) wartet auf die Quellabfrage und wird währenddessen durch B ersetzt, also
/// abgebrochen. Kehrt A danach zurück — nach Erfolg oder nach Fehler der Abfrage —, darf er weder das Signal schreiben
/// noch das Raster invalidieren noch `loadInitial()` starten (das erhöht die Ladeepoche und leert die Zeilen von B).
/// Geprüft wird die echte Ablaufentscheidung des Bildschirms (`runLifecycleReload`, `readSourceSignal`), die
/// `ChannelGroupScreen` so aufruft; Kontrollfälle belegen, dass ein gültiger Auftrag weiterhin alles tut.
@Suite @MainActor struct ChannelGroupLifecycleCancelHostedTests {
    private struct ReadFailure: Error {}

    /// Hält die Antwort zurück; wartet ohne Poll-Schleife und läuft auch nach einem Abbruch ordentlich weiter.
    private actor Latch {
        private var isOpen = false
        private var waiter: CheckedContinuation<Void, Never>?
        func wait() async {
            if isOpen { return }
            await withCheckedContinuation { waiter = $0 }
        }
        func open() {
            isOpen = true
            waiter?.resume()
            waiter = nil
        }
    }

    private final class Recorder {
        var signal: SourceProgrammeSignal = .unknown
        var invalidations = 0
        var loads = 0
        var failuresLogged = 0
    }

    /// Bildet den Bildschirm nach: dieselbe Zusammensetzung wie `refreshSourceProgrammeSignal` + Lebenszyklus.
    private func runLifecycle(
        _ recorder: Recorder, latch: Latch, readFails: Bool, cancelWhileReading: Bool
    ) async {
        let task = Task { @MainActor in
            await ChannelGroupScreen.runLifecycleReload(
                refreshSignal: {
                    let signal = await ChannelGroupScreen.readSourceSignal(
                        {
                            await latch.wait()
                            if readFails { throw ReadFailure() }
                            return true
                        },
                        onFailure: { _ in recorder.failuresLogged += 1 }
                    )
                    if let signal { recorder.signal = signal }
                },
                invalidateGrid: { recorder.invalidations += 1 },
                loadList: { recorder.loads += 1 }
            )
        }
        if cancelWhileReading { task.cancel() }
        await latch.open()
        await task.value
    }

    @Test func supersededRunAfterSuccessWritesNothingAndLoadsNothing() async {
        let recorder = Recorder()
        await runLifecycle(recorder, latch: Latch(), readFails: false, cancelWhileReading: true)
        #expect(recorder.signal == .unknown, "abgebrochener Auftrag schrieb das Signal")
        #expect(recorder.invalidations == 0, "abgebrochener Auftrag invalidierte das Raster")
        #expect(recorder.loads == 0, "abgebrochener Auftrag startete loadInitial")
    }

    @Test func supersededRunAfterFailureWritesNothingAndLoadsNothing() async {
        let recorder = Recorder()
        await runLifecycle(recorder, latch: Latch(), readFails: true, cancelWhileReading: true)
        #expect(recorder.signal == .unknown, "abgebrochener Auftrag schrieb „nicht lesbar“")
        #expect(recorder.invalidations == 0, "abgebrochener Auftrag invalidierte das Raster")
        #expect(recorder.loads == 0, "abgebrochener Auftrag startete loadInitial")
    }

    @Test func currentRunAfterSuccessWritesSignalAndLoadsOnce() async {
        let recorder = Recorder()
        await runLifecycle(recorder, latch: Latch(), readFails: false, cancelWhileReading: false)
        #expect(recorder.signal == .available)
        #expect(recorder.invalidations == 1)
        #expect(recorder.loads == 1)
    }

    @Test func currentRunAfterFailureWritesUnreadableAndStillLoads() async {
        let recorder = Recorder()
        await runLifecycle(recorder, latch: Latch(), readFails: true, cancelWhileReading: false)
        #expect(recorder.signal == .unreadable)
        #expect(recorder.failuresLogged == 1)
        #expect(recorder.invalidations == 1)
        #expect(recorder.loads == 1, "ein Lesefehler darf den Listenaufbau nicht verhindern")
    }
}

#endif

#if DEBUG
/// B-904 PR 3: **Verdrahtung der Senderlogos aus der Programmdatei** und die Gleichheit der Zeile.
///
/// Arbeitet am geteilten Logo-Speicher der Test-App; `stop()` im `defer` löst Leser und Abo wieder.
@Suite(.serialized) @MainActor struct ChannelLogoIconWiringHostedTests {
    @Test func aReaderIsInstalledOncePerContainer() throws {
        let wiring = ChannelLogoIconWiring(store: .shared)
        defer { wiring.stop() }
        let first = try ModelContainerFactory.makeInMemoryContainer()
        wiring.install(container: first)
        let reader = try #require(wiring.reader)

        wiring.install(container: first)
        #expect(wiring.reader === reader, "derselbe Container setzt keinen neuen Leser")

        let second = try ModelContainerFactory.makeInMemoryContainer()
        wiring.install(container: second)
        #expect(wiring.reader !== reader, "ein neuer Container (Neuaufbau, Reset) bekommt einen neuen Leser")
    }

    /// B-905 PR 5d (V-17): Bei offenem Schalter räumt jedes Ereignis die Merker aller Playlists; geschlossen nur die genannte Quelle.
    @Test func anEventOfAnotherStoreInvalidatesEveryPlaylistWhenTheGateIsOpen() {
        let source = UUID()
        #expect(ChannelLogoIconWiring.invalidationTarget(
            forEventSource: source, consumerGuard: EPGConsumerGuard(isEnforced: true)
        ) == nil)
        #expect(ChannelLogoIconWiring.invalidationTarget(
            forEventSource: nil, consumerGuard: EPGConsumerGuard(isEnforced: true)
        ) == nil)
    }

    @Test func closedGateInvalidatesOnlyTheNamedSource() {
        let source = UUID()
        let closed = EPGConsumerGuard(isEnforced: false)
        #expect(ChannelLogoIconWiring.invalidationTarget(forEventSource: source, consumerGuard: closed) == source)
        #expect(ChannelLogoIconWiring.invalidationTarget(forEventSource: nil, consumerGuard: closed) == nil)
    }

    @Test func stopReleasesTheReader() throws {
        let wiring = ChannelLogoIconWiring(store: .shared)
        wiring.install(container: try ModelContainerFactory.makeInMemoryContainer())
        wiring.stop()
        #expect(wiring.reader == nil)
    }

    /// Favoriten und Suche zeigen Sender mehrerer Quellen: Der Schlüssel trägt die Quelle der Zeile,
    /// also unterscheidet die Zeilengleichheit gleiche Sender verschiedener Quellen.
    @Test func channelRowEqualityFollowsTheSource() {
        func row(_ source: UUID) -> ChannelRow<CachedChannelSnapshot> {
            ChannelRow(
                channel: CachedChannelSnapshot(streamID: "s", name: "Sport", kind: .live, sourceID: source),
                nowNextStore: nil
            )
        }
        let source = UUID()
        #expect(row(source) == row(source))
        #expect(row(source) != row(UUID()))
        #expect(row(source).channel.epgIconKey != nil)
    }
}
#endif
