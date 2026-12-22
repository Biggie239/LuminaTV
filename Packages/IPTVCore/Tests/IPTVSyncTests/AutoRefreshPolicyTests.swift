import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// Jede Regel aus Plan §3.2 (B-773/B-774) als eigener Fall, mit festem `now`.
@Suite struct AutoRefreshPolicyTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)
    private let ancientStamp = Date(timeIntervalSince1970: 0)

    private func plan(
        sourceKind: SourceKind = .m3uURL,
        channelCount: Int = 100,
        lastRefreshedAt: Date?,
        threshold: AutoRefreshThreshold = .hours24,
        network: NetworkState = .unmetered
    ) -> AutoRefreshPlan {
        AutoRefreshPolicy.plan(
            sourceKind: sourceKind, channelCount: channelCount, lastRefreshedAt: lastRefreshedAt,
            threshold: threshold, network: network, now: now
        )
    }

    @Test func stalkerSourceNeverGetsAnAutomaticStart() {
        // Stalker hat keinen Import-Pfad (`SourceImporter.runImport` wirft `.invalidURL`) — ein
        // Start erzeugte nur ein Fehler-Vollbild, uralt, WLAN, sonst alles frei.
        #expect(plan(sourceKind: .stalker, lastRefreshedAt: ancientStamp) == .none(.unsupportedSourceKind))
    }

    @Test func disabledThresholdSkipsEvenAnAncientSource() {
        #expect(plan(lastRefreshedAt: ancientStamp, threshold: .off) == .none(.thresholdDisabled))
    }

    @Test func emptySourceOffersEvenWithThresholdOff() {
        // Die Leerheitsprüfung (B-720) hat Vorrang vor der Schwelle — sie fragt nicht, ob
        // aktualisiert werden SOLL, sondern ob überhaupt schon etwas lokal liegt.
        #expect(plan(channelCount: 0, lastRefreshedAt: ancientStamp, threshold: .off) == .offerEmptyRefresh)
    }

    @Test func emptyAndAncientStillOffersInsteadOfRefreshing() {
        // Vorrang B-720: leer UND zu alt bleibt die Rückfrage, nie der stille Start.
        #expect(plan(channelCount: 0, lastRefreshedAt: ancientStamp) == .offerEmptyRefresh)
    }

    @Test func exactlyAtTheThresholdCountsAsStale() throws {
        let interval = try #require(AutoRefreshThreshold.hours24.interval)
        let stamp = now.addingTimeInterval(-interval)
        #expect(plan(lastRefreshedAt: stamp) == .refresh(.thresholdExceeded))
    }

    @Test func oneSecondYoungerThanTheThresholdStaysFresh() throws {
        let interval = try #require(AutoRefreshThreshold.hours24.interval)
        let stamp = now.addingTimeInterval(-interval + 1)
        #expect(plan(lastRefreshedAt: stamp) == .none(.stillFresh))
    }

    @Test func missingStampCountsAsStale() {
        // `lastRefreshed(sourceID:)` bildet den Platzhalter `neverRefreshed` bereits auf `nil` ab
        // (`ChannelCacheRepository+SourceMeta.swift:278-282`) — hier kommt nur noch `nil` an.
        #expect(plan(lastRefreshedAt: nil) == .refresh(.neverRefreshed))
    }

    @Test func aTimestampInTheFutureCountsAsStale() {
        // Uhr rückwärts gestellt: Ein Stempel, den die Uhr nicht mehr erklären kann, ist kein
        // Beleg für Frische — der nächste Erfolg schreibt einen gültigen.
        let stampInTheFuture = now.addingTimeInterval(60)
        #expect(plan(lastRefreshedAt: stampInTheFuture) == .refresh(.clockRolledBack))
    }

    @Test func daylightSavingUsesAbsoluteTimeNotWallClock() throws {
        // Sommerzeitbeginn Europa 2026: 29. März, 02:00 → 03:00 Uhr Ortszeit (eine Stunde wird
        // übersprungen). Stempel 23h (Wanduhr) vor der Umstellung, `now` einen Kalendertag später
        // zur selben Wanduhrzeit — wegen der übersprungenen Stunde liegen dazwischen in Wirklichkeit
        // nur 23 Stunden. Eine Kalendertag-Rechnung zählte das fälschlich als volle 24h und damit
        // als zu alt; die absolute Differenz aus `Date` (kein `Calendar`) entscheidet richtig: noch
        // frisch.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let stamp = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 28, hour: 3)))
        let oneCalendarDayLater = try #require(calendar.date(byAdding: .day, value: 1, to: stamp))

        // Beleg, dass hier wirklich nur 23 reale Stunden liegen, nicht 24.
        #expect(oneCalendarDayLater.timeIntervalSince(stamp) == 23 * 3_600)

        let result = AutoRefreshPolicy.plan(
            sourceKind: .m3uURL, channelCount: 100, lastRefreshedAt: stamp,
            threshold: .hours24, network: .unmetered, now: oneCalendarDayLater
        )
        #expect(result == .none(.stillFresh))
    }

    @Test func offlineNetworkSkipsEvenAnAncientSource() {
        #expect(plan(lastRefreshedAt: ancientStamp, network: .offline) == .none(.network(.offline)))
    }

    @Test func meteredNetworkSkipsAnAncientSource() {
        #expect(plan(lastRefreshedAt: ancientStamp, network: .metered) == .none(.network(.metered)))
    }

    @Test func constrainedNetworkSkipsAnAncientSource() {
        #expect(plan(lastRefreshedAt: ancientStamp, network: .constrained) == .none(.network(.constrained)))
    }

    @Test func unmeteredNetworkAllowsTheRefresh() {
        #expect(plan(lastRefreshedAt: ancientStamp, network: .unmetered) == .refresh(.thresholdExceeded))
    }

    // MARK: - Netzfreie Vorstufe (Regressionsfund an PR #458)
    //
    // Die B-720-Rückfrage für eine leere Quelle darf nie auf die Netzerkennung warten — dieselbe
    // Regel gilt für jeden anderen netzunabhängigen Fall. Diese Tests rufen ausschließlich
    // `planIgnoringNetwork` auf und übergeben absichtlich gar keine Netzklasse.

    private func preliminary(
        sourceKind: SourceKind = .m3uURL,
        channelCount: Int = 100,
        lastRefreshedAt: Date?,
        threshold: AutoRefreshThreshold = .hours24
    ) -> AutoRefreshPreliminaryPlan {
        AutoRefreshPolicy.planIgnoringNetwork(
            sourceKind: sourceKind, channelCount: channelCount, lastRefreshedAt: lastRefreshedAt,
            threshold: threshold, now: now
        )
    }

    @Test func emptySourcePreliminaryOffersTheB720DialogWithoutNetwork() {
        #expect(preliminary(channelCount: 0, lastRefreshedAt: ancientStamp) == .offerEmptyRefresh)
    }

    @Test func disabledThresholdPreliminaryIsNoneWithoutNetwork() {
        #expect(preliminary(lastRefreshedAt: ancientStamp, threshold: .off) == .none(.thresholdDisabled))
    }

    @Test func stalkerSourcePreliminaryIsNoneWithoutNetwork() {
        #expect(preliminary(sourceKind: .stalker, lastRefreshedAt: ancientStamp) == .none(.unsupportedSourceKind))
    }

    @Test func freshSourcePreliminaryIsNoneWithoutNetwork() throws {
        let interval = try #require(AutoRefreshThreshold.hours24.interval)
        let stamp = now.addingTimeInterval(-interval + 1)
        #expect(preliminary(lastRefreshedAt: stamp) == .none(.stillFresh))
    }

    @Test func staleSourceWithContentPreliminaryOnlyStillNeedsTheNetwork() {
        // Das ist der einzige Fall, der wirklich auf die Netzklasse wartet — hier liefert die
        // Vorstufe den Auslösegrund, den `plan(...)` später gegen das Netz prüft.
        #expect(preliminary(lastRefreshedAt: ancientStamp) == .pendingNetwork(.thresholdExceeded))
    }

    @Test func planEqualsPreliminaryPlanWithNetworkAppliedAfterward() throws {
        // Äquivalenznachweis: Für eine repräsentative Menge von Eingaben liefert `plan(...)`
        // dasselbe wie „Vorstufe berechnen und danach das Netz anwenden". Das belegt, dass die
        // Aufteilung in `planIgnoringNetwork` + `plan` nichts an der Reihenfolge Stalker → Leerheit
        // → Schwelle → Alter verschoben hat.
        let interval = try #require(AutoRefreshThreshold.hours24.interval)
        let lastRefreshedDates: [Date?] = [
            nil,
            ancientStamp,
            now.addingTimeInterval(-interval),
            now.addingTimeInterval(-interval + 1),
            now.addingTimeInterval(60)
        ]
        let channelCounts = [0, 100]
        let thresholds: [AutoRefreshThreshold] = AutoRefreshThreshold.allCases
        let networks: [NetworkState] = [.offline, .metered, .constrained, .unmetered]

        for sourceKind in SourceKind.allCases {
            for channelCount in channelCounts {
                for lastRefreshedAt in lastRefreshedDates {
                    for threshold in thresholds {
                        let preliminaryResult = AutoRefreshPolicy.planIgnoringNetwork(
                            sourceKind: sourceKind, channelCount: channelCount,
                            lastRefreshedAt: lastRefreshedAt, threshold: threshold, now: now
                        )
                        for network in networks {
                            let fullResult = AutoRefreshPolicy.plan(
                                sourceKind: sourceKind, channelCount: channelCount,
                                lastRefreshedAt: lastRefreshedAt, threshold: threshold,
                                network: network, now: now
                            )
                            let derivedResult: AutoRefreshPlan
                            switch preliminaryResult {
                            case .none(let reason):
                                derivedResult = .none(reason)
                            case .offerEmptyRefresh:
                                derivedResult = .offerEmptyRefresh
                            case .pendingNetwork(let trigger):
                                derivedResult = network == .unmetered
                                    ? .refresh(trigger)
                                    : .none(.network(network))
                            }
                            #expect(fullResult == derivedResult)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Netz nur fragen, wenn es zählt (Regression, PR #458)

    /// Zählt, wie oft die Netzklasse tatsächlich geholt wurde. Auf dem Gerät kostet dieser Griff
    /// beim ersten Mal bis zu zwei Sekunden — für die B-720-Rückfrage darf er deshalb gar nicht
    /// erst passieren.
    private actor NetworkProviderSpy {
        private(set) var callCount = 0
        let state: NetworkState

        init(state: NetworkState = .unmetered) { self.state = state }

        func provide() -> NetworkState {
            callCount += 1
            return state
        }
    }

    @Test func anEmptySourceIsOfferedWithoutEverAskingForTheNetwork() async {
        let spy = NetworkProviderSpy()
        let preliminary = AutoRefreshPolicy.planIgnoringNetwork(
            sourceKind: .m3uURL, channelCount: 0, lastRefreshedAt: ancientStamp,
            threshold: .hours24, now: now
        )

        let result = await AutoRefreshPolicy.resolve(preliminary) { await spy.provide() }

        #expect(result == .offerEmptyRefresh)
        #expect(await spy.callCount == 0, "B-720 hat Vorrang und braucht die Netzklasse nie")
    }

    @Test func theNetworkIsNotAskedWhenTheAnswerIsAlreadyFixed() async {
        // Schwelle aus, Stalker und frische Quelle stehen ohne Netz fest — der Monitor bleibt
        // unangetastet, auch wenn die Quelle uralt ist.
        struct Fall {
            let sourceKind: SourceKind
            let threshold: AutoRefreshThreshold
            let lastRefreshedAt: Date?
        }
        let faelle = [
            Fall(sourceKind: .m3uURL, threshold: .off, lastRefreshedAt: ancientStamp),
            Fall(sourceKind: .stalker, threshold: .hours24, lastRefreshedAt: ancientStamp),
            Fall(sourceKind: .m3uURL, threshold: .hours24, lastRefreshedAt: now)
        ]

        for fall in faelle {
            let spy = NetworkProviderSpy()
            let preliminary = AutoRefreshPolicy.planIgnoringNetwork(
                sourceKind: fall.sourceKind, channelCount: 100, lastRefreshedAt: fall.lastRefreshedAt,
                threshold: fall.threshold, now: now
            )

            _ = await AutoRefreshPolicy.resolve(preliminary) { await spy.provide() }

            #expect(await spy.callCount == 0)
        }
    }

    @Test func aStaleSourceAsksForTheNetworkExactlyOnce() async {
        let spy = NetworkProviderSpy(state: .metered)
        let preliminary = AutoRefreshPolicy.planIgnoringNetwork(
            sourceKind: .m3uURL, channelCount: 100, lastRefreshedAt: ancientStamp,
            threshold: .hours24, now: now
        )

        let result = await AutoRefreshPolicy.resolve(preliminary) { await spy.provide() }

        #expect(result == .none(.network(.metered)))
        #expect(await spy.callCount == 1)
    }
}
