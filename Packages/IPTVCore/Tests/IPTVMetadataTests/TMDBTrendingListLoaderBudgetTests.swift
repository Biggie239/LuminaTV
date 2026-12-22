import Foundation
import Testing
import IPTVSync
@testable import IPTVMetadata

/// Das gerätelokale Abrufbudget der Trendliste (B-902 PR 6, Plan 10.3): ein Lauf je Tag nach Erfolg,
/// nach Fehlschlag frühestens nach sechs Stunden, neuer Stempelname, Uhr rückwärts.
extension TMDBTrendingListLoaderTests {
    /// Router, dessen Serienliste mit `kaputt` scheitert (`nil` = gesund). Ein vollständiger Lauf kostet
    /// bei gesundem Router zwei Anfragen, bei kaputter Serienliste ebenfalls zwei (die zweite scheitert).
    func routerMitKaputterSerienliste(kaputt: Int?) -> TMDBRoutedTransport {
        let router = healthyRouter()
        if let kaputt {
            router.route("/3/trending/tv/week") { _ in TMDBTransport.Response(statusCode: kaputt, data: Data()) }
        }
        return router
    }

    // MARK: - Erfolg: ein Lauf je Kalendertag

    @Test func einErfolgSperrtBisZumNaechstenKalendertag() async throws {
        let defaults = try freshDefaults()
        let router = healthyRouter()
        let abends = now.addingTimeInterval(5 * 3600) // 22:46 UTC, derselbe Kalendertag

        #expect(await loader(router, defaults: defaults).fetch(now: now) != nil)
        #expect(await loader(router, defaults: defaults).fetch(now: abends) == nil)
        #expect(router.urls.count == 2, "am selben Tag, auch mit neuem Lader, kein zweiter Lauf")

        let naechsterTag = now.addingTimeInterval(24 * 3600)
        #expect(await loader(router, defaults: defaults).fetch(now: naechsterTag) != nil)
        #expect(router.urls.count == 4)
    }

    // MARK: - Fehlschlag: sechs Stunden Pause

    @Test func nachEinemFehlschlagHaeltDieHaltePauseUeberNeustartUndKalender() async throws {
        let defaults = try freshDefaults()
        let router = routerMitKaputterSerienliste(kaputt: 500)
        let first = loader(router, defaults: defaults)

        #expect(await first.fetch(now: now) == nil)
        let nachErstem = router.urls.count

        #expect(await first.fetch(now: now.addingTimeInterval(16 * 60)) == nil)
        let restarted = loader(router, defaults: defaults)
        #expect(await restarted.fetch(now: now.addingTimeInterval(5 * 3600)) == nil)
        #expect(router.urls.count == nachErstem, "innerhalb der sechs Stunden kein neuer Lauf")
    }

    @Test func nachDerPauseIstGenauEinNeuerLaufErlaubt() async throws {
        let defaults = try freshDefaults()
        #expect(await loader(routerMitKaputterSerienliste(kaputt: 500), defaults: defaults).fetch(now: now) == nil)

        let gesund = healthyRouter()
        let spaeter = now.addingTimeInterval(TMDBTrendingListLoader.retryPause + 60)
        #expect(await loader(gesund, defaults: defaults).fetch(now: spaeter) != nil)
        #expect(gesund.urls.count == 2, "genau ein Lauf")
        // Nach dem Erfolg gilt der Kalendertag.
        #expect(await loader(gesund, defaults: defaults).fetch(now: spaeter.addingTimeInterval(600)) == nil)
        #expect(gesund.urls.count == 2)
    }

    @Test func nachDerPauseScheitertErneutUndDieNaechstePauseBeginnt() async throws {
        let defaults = try freshDefaults()
        let router = routerMitKaputterSerienliste(kaputt: 500)
        let spaeter = now.addingTimeInterval(TMDBTrendingListLoader.retryPause + 60)

        _ = await loader(router, defaults: defaults).fetch(now: now)
        let nachErstem = router.urls.count
        _ = await loader(router, defaults: defaults).fetch(now: spaeter)
        _ = await loader(router, defaults: defaults).fetch(now: spaeter.addingTimeInterval(600))

        #expect(router.urls.count == nachErstem * 2, "zwei Läufe, der dritte fällt in die neue Pause")
    }

    @Test func eineNetzstoerungWirdWieJederFehlschlagBehandelt() async throws {
        let defaults = try freshDefaults()
        let router = TMDBRoutedTransport()
        router.fail("/3/", with: URLError(.notConnectedToInternet))

        #expect(await loader(router, defaults: defaults).fetch(now: now) == nil)
        let nachErstem = router.urls.count
        #expect(await loader(router, defaults: defaults).fetch(now: now.addingTimeInterval(60)) == nil)
        #expect(router.urls.count == nachErstem)
        _ = await loader(router, defaults: defaults).fetch(now: now.addingTimeInterval(7 * 3600))
        #expect(router.urls.count > nachErstem, "nach der Pause wird erneut versucht")
    }

    /// Eine 401 ist ein Fehlschlag wie jeder andere; gemeldet wird sie an den Abholweg. Es gibt keine
    /// Ausnahme für einen erneuerten Schlüssel.
    @Test func eine401SperrtWieJederFehlschlagAuchBeiErneuertemSchluessel() async throws {
        let defaults = try freshDefaults()
        let router = TMDBRoutedTransport()
        router.respond("/3/", status: 401, data: Data())
        let recorder = TMDBRejectionRecorder()

        #expect(await loader(router, recorder: recorder, defaults: defaults, fingerprint: "alt").fetch(now: now) == nil)
        #expect(recorder.fingerprints == ["alt"], "der Abdruck geht an den Abholweg")
        #expect(router.urls.count == 1, "der Lauf bricht beim ersten 401 ab")

        #expect(await loader(router, defaults: defaults, fingerprint: "neu").fetch(now: now.addingTimeInterval(120)) == nil)
        #expect(router.urls.count == 1, "auch ein erneuerter Schlüssel hebt die Pause nicht auf")

        let nachPause = now.addingTimeInterval(TMDBTrendingListLoader.retryPause + 60)
        #expect(await loader(router, defaults: defaults, fingerprint: "neu").fetch(now: nachPause) == nil)
        #expect(router.urls.count == 2, "nach der Pause genau ein neuer Lauf")
    }

    @Test func eine429SperrtWieJederFehlschlag() async throws {
        let defaults = try freshDefaults()
        let router = TMDBRoutedTransport()
        router.respond("/3/", status: 429, data: Data(), retryAfter: 1)

        #expect(await loader(router, defaults: defaults).fetch(now: now) == nil)
        #expect(await loader(router, defaults: defaults).fetch(now: now.addingTimeInterval(120)) == nil)
        #expect(router.urls.count == 1)
    }

    // MARK: - Uhr rückwärts

    /// Uhr vor dem Stempel: kein Lauf, der Stempel wird auf `now` neu verankert (Fehlschlag, volle Pause).
    @Test func eineZurueckgestellteUhrOeffnetKeinenLauf() async throws {
        let defaults = try freshDefaults()
        let router = routerMitKaputterSerienliste(kaputt: 500)
        _ = await loader(router, defaults: defaults).fetch(now: now.addingTimeInterval(3 * 24 * 3600))
        let nachErstem = router.urls.count

        _ = await loader(router, defaults: defaults).fetch(now: now)
        #expect(router.urls.count == nachErstem, "ein Stempel aus der Zukunft öffnet nichts")
        _ = await loader(router, defaults: defaults).fetch(now: now.addingTimeInterval(60))
        #expect(router.urls.count == nachErstem, "danach gilt die volle Pause ab dem neuen Anker")

        _ = await loader(router, defaults: defaults).fetch(now: now.addingTimeInterval(TMDBTrendingListLoader.retryPause + 60))
        #expect(router.urls.count == nachErstem * 2, "nach der Pause genau ein Lauf")
    }

    @Test func wiederholteRuecksprueengeDerUhrErzeugenKeineLaeufe() async throws {
        let defaults = try freshDefaults()
        let router = routerMitKaputterSerienliste(kaputt: 500)
        let start = now.addingTimeInterval(24 * 3600)
        _ = await loader(router, defaults: defaults).fetch(now: start)
        let nachErstem = router.urls.count

        for sekunden in 1...20 {
            _ = await loader(router, defaults: defaults).fetch(now: start.addingTimeInterval(-Double(sekunden)))
        }
        #expect(router.urls.count == nachErstem, "kein einziger zusätzlicher Lauf")

        // Auch nach einem Erfolg: ein Rücksprung öffnet nichts.
        let router2 = healthyRouter()
        let defaults2 = try freshDefaults()
        #expect(await loader(router2, defaults: defaults2).fetch(now: start) != nil)
        for sekunden in 1...5 {
            _ = await loader(router2, defaults: defaults2).fetch(now: start.addingTimeInterval(-Double(sekunden)))
        }
        #expect(router2.urls.count == 2)
    }

    // MARK: - Ohne Zugang, Stempelname, Reset

    @Test func ohneZugangKeinNetzUndNichtsWirdVerbucht() async throws {
        let name = "TMDBTrendingListLoaderBudgetTests.\(UUID().uuidString)"
        let loader = TMDBTrendingListLoader(
            makeAccess: { nil }, calendar: utc, defaults: UserDefaults(suiteName: name) ?? UserDefaults()
        )

        #expect(await loader.fetch(now: now) == nil)
        let defaults = try #require(UserDefaults(suiteName: name))
        #expect(defaults.dictionary(forKey: TMDBTrendingListLoader.attemptStampKey) == nil)
    }

    @Test func derStempelHatEinenNeuenNamenUndUeberlebtDenQuellenbezogenenReset() {
        let key = TMDBTrendingListLoader.attemptStampKey
        #expect(key == "tmdbTrendingListAttempt")
        #expect(key != "tvdbPopularListAttempt", "nicht der Merker des TheTVDB-Ladens")
        #expect(!LegacyTMDBKeychain.legacyDefaultsKeys.contains(key), "den löscht sonst jeder Start")
        #expect(SourceScopedDefaultsReset.preservedKeys.contains(key))
        #expect(!SourceScopedDefaultsReset.matches(key))
    }

    @Test func derStartRaeumtDenNeuenStempelNichtWeg() throws {
        let defaults = try #require(UserDefaults(suiteName: try freshDefaults()))
        TrendingAttemptStamp(at: now, succeeded: true).write(to: defaults, key: TMDBTrendingListLoader.attemptStampKey)

        LegacyTMDBKeychain.removeLegacyDefaults(defaults: defaults)

        #expect(TrendingAttemptStamp.read(from: defaults, key: TMDBTrendingListLoader.attemptStampKey) != nil)
    }
}

// MARK: - B-828: Erfolg heute, aber keine anzeigbare Liste (auch nach Sprachwechsel)

extension TMDBTrendingListLoaderTests {
    /// Der Wiederherstellungslauf ist ein **Erfolg** und gilt je Tag einmal. Fehlt die
    /// Liste danach erneut, gibt es auch nach sechs Stunden keinen dritten Lauf — erst am nächsten Tag.
    @Test func erfolgHeuteOhneListeLaeuftSofortEinmalUndSperrtDanachBisMorgen() async throws {
        let defaults = try freshDefaults()
        let router = healthyRouter()
        #expect(await loader(router, defaults: defaults).fetch(now: now) != nil)
        #expect(router.urls.count == 2)

        let kurzDanach = now.addingTimeInterval(60)
        #expect(await loader(router, defaults: defaults).fetch(now: kurzDanach, hasDisplayableList: false) != nil)
        #expect(router.urls.count == 4, "sofort ein Wiederherstellungslauf")

        let spaetere: [TimeInterval] = [60, TMDBTrendingListLoader.retryPause - 60, TMDBTrendingListLoader.retryPause + 60, 4 * 3600]
        for spaeter in spaetere {
            let zeit = kurzDanach.addingTimeInterval(spaeter)
            #expect(await loader(router, defaults: defaults).fetch(now: zeit, hasDisplayableList: false) == nil)
        }
        #expect(router.urls.count == 4, "kein dritter Lauf am selben Kalendertag")

        let naechsterTag = now.addingTimeInterval(24 * 3600)
        #expect(await loader(router, defaults: defaults).fetch(now: naechsterTag, hasDisplayableList: false) != nil)
        #expect(router.urls.count == 6, "am nächsten Tag wieder ein regulärer Lauf")
    }

    /// Scheitert der Wiederherstellungslauf, ist die Wiederherstellung des Tages verbraucht und das Konto
    /// (ein Erfolg, zwei Läufe) lässt heute nichts mehr zu — auch nicht nach der Pause. Morgen wieder.
    @Test func einGescheiterterWiederherstellungslaufVerbrauchtDenTagUndSperrtBisMorgen() async throws {
        let defaults = try freshDefaults()
        let gesund = healthyRouter()
        #expect(await loader(gesund, defaults: defaults).fetch(now: now) != nil)

        let kaputt = routerMitKaputterSerienliste(kaputt: 500)
        let kurzDanach = now.addingTimeInterval(60)
        #expect(await loader(kaputt, defaults: defaults).fetch(now: kurzDanach, hasDisplayableList: false) == nil)
        let nachFehlschlag = kaputt.urls.count
        #expect(await loader(kaputt, defaults: defaults).fetch(now: kurzDanach.addingTimeInterval(600), hasDisplayableList: false) == nil)
        #expect(kaputt.urls.count == nachFehlschlag, "Pause nach Fehlschlag")

        let nachPause = kurzDanach.addingTimeInterval(TMDBTrendingListLoader.retryPause)
        #expect(await loader(gesund, defaults: defaults).fetch(now: nachPause, hasDisplayableList: false) == nil)
        #expect(gesund.urls.count == 2, "heute keine weitere Wiederherstellung")
        let morgen = now.addingTimeInterval(24 * 3600)
        #expect(await loader(gesund, defaults: defaults).fetch(now: morgen, hasDisplayableList: false) != nil)
    }

    /// Zwei Erfolge um 08:00 und 08:01, danach die Uhr auf 07:59 zurückgestellt. Der Rücksprung
    /// verankert nur die Fehlerpause neu; auch nach sechs Stunden gibt es keinen dritten Erfolg am selben Tag.
    @Test func einUhrRuecksprungNachZweiErfolgenOeffnetKeinenDrittenErfolg() async throws {
        let defaults = try freshDefaults()
        let router = healthyRouter()
        let acht = now.addingTimeInterval(-(17 * 3600 + 46 * 60 + 40) + 8 * 3600) // 08:00 UTC
        #expect(await loader(router, defaults: defaults).fetch(now: acht, hasDisplayableList: false) != nil)
        #expect(await loader(router, defaults: defaults).fetch(now: acht.addingTimeInterval(60), hasDisplayableList: false) != nil)
        #expect(router.urls.count == 4)

        let zurueck: [TimeInterval] = [-60, 6 * 3600 - 120, 6 * 3600 - 60, 7 * 3600]
        for versatz in zurueck {
            #expect(await loader(router, defaults: defaults).fetch(now: acht.addingTimeInterval(versatz), hasDisplayableList: false) == nil)
        }
        #expect(router.urls.count == 4, "kein dritter Erfolg am selben Kalendertag")
        #expect(await loader(router, defaults: defaults).fetch(now: acht.addingTimeInterval(24 * 3600), hasDisplayableList: false) != nil)
    }

    /// Der 25-Stunden-Tag der Zeitumstellung (Europe/Berlin, 25. Oktober 2026). Vier Fehlläufe nach
    /// 0, 6, 12 und 18 Stunden, bei Stunde 24 ein Erfolg — die sofortige Wiederherstellung wäre der sechste
    /// Lauf desselben Kalendertags und bleibt aus. Am nächsten Kalendertag gibt es wieder Budget.
    @Test func einFuenfundzwanzigStundenTagErlaubtHoechstensFuenfLaeufe() async throws {
        var berlin = Calendar(identifier: .gregorian)
        berlin.timeZone = TimeZone(identifier: "Europe/Berlin") ?? .gmt
        let tagesanfang = try #require(berlin.date(from: DateComponents(year: 2026, month: 10, day: 25)))
        let defaults = try freshDefaults()
        let kaputt = routerMitKaputterSerienliste(kaputt: 500)
        let gesund = healthyRouter()
        func loaderMitBerlin(_ router: TMDBRoutedTransport) -> TMDBTrendingListLoader {
            TMDBTrendingListLoader(
                makeAccess: { .test(router) }, calendar: berlin,
                defaults: UserDefaults(suiteName: defaults) ?? UserDefaults()
            )
        }

        let fehlstunden: [TimeInterval] = [0, 6, 12, 18]
        for stunde in fehlstunden {
            #expect(await loaderMitBerlin(kaputt).fetch(now: tagesanfang.addingTimeInterval(stunde * 3600)) == nil)
        }
        #expect(kaputt.urls.count == 8, "vier Fehlläufe zu je zwei Anfragen")

        let stunde24 = tagesanfang.addingTimeInterval(24 * 3600) // 23:00 Ortszeit, noch derselbe Kalendertag
        #expect(berlin.isDate(stunde24, inSameDayAs: tagesanfang))
        #expect(await loaderMitBerlin(gesund).fetch(now: stunde24, hasDisplayableList: false) != nil, "der fünfte Lauf")
        #expect(await loaderMitBerlin(gesund).fetch(now: stunde24.addingTimeInterval(60), hasDisplayableList: false) == nil)
        #expect(gesund.urls.count == 2, "keine Wiederherstellung als sechster Lauf")

        let naechsterTag = tagesanfang.addingTimeInterval(26 * 3600)
        #expect(await loaderMitBerlin(gesund).fetch(now: naechsterTag, hasDisplayableList: false) != nil)
    }

    /// Obergrenze je Kalendertag (Plan 10.3): Über einen ganzen Tag im Minutentakt, ohne je eine Liste
    /// zu haben, gibt es höchstens zwei erfolgreiche Läufe (Tageslauf plus Wiederherstellung).
    @Test func ueberEinenTagGibtEsHoechstensZweiErfolgreicheLaeufe() async throws {
        let defaults = try freshDefaults()
        let router = healthyRouter()
        let tagesanfang = Date(timeIntervalSince1970: 1_792_000_000 - 17 * 3600 - 46 * 60 - 40) // 00:00 UTC
        var erfolge = 0
        for minute in stride(from: 0, to: 24 * 60, by: 10) {
            let zeit = tagesanfang.addingTimeInterval(Double(minute) * 60)
            if await loader(router, defaults: defaults).fetch(now: zeit, hasDisplayableList: false) != nil { erfolge += 1 }
        }
        #expect(erfolge == 2)
        #expect(router.urls.count == 4)
    }

    /// Scheitert jeder Lauf, bleibt es bei vier Läufen je Kalendertag (alle sechs Stunden einer).
    @Test func ueberEinenTagGibtEsBeiDauerhaftemFehlerHoechstensVierLaeufe() async throws {
        let defaults = try freshDefaults()
        let router = routerMitKaputterSerienliste(kaputt: 500)
        let tagesanfang = Date(timeIntervalSince1970: 1_792_000_000 - 17 * 3600 - 46 * 60 - 40)
        var laeufe = 0
        for minute in stride(from: 0, to: 24 * 60, by: 10) {
            let vorher = router.urls.count
            _ = await loader(router, defaults: defaults)
                .fetch(now: tagesanfang.addingTimeInterval(Double(minute) * 60), hasDisplayableList: false)
            if router.urls.count > vorher { laeufe += 1 }
        }
        #expect(laeufe == 4)
    }

    @Test func erfolgHeuteMitListeBleibtGesperrt() async throws {
        let defaults = try freshDefaults()
        let router = healthyRouter()
        #expect(await loader(router, defaults: defaults).fetch(now: now) != nil)
        let spaeter = now.addingTimeInterval(TMDBTrendingListLoader.retryPause)
        #expect(await loader(router, defaults: defaults).fetch(now: spaeter, hasDisplayableList: true) == nil)
        #expect(router.urls.count == 2)
    }
}
