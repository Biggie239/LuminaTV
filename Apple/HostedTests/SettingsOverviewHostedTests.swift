import Foundation
import Testing
import IPTVDesignSystem
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-837: Die neue Logik der Einstellungs-Übersicht, ohne eine View zu hosten — die Regeln sind
/// reine Funktionen bzw. Werte. Die Navigation selbst (Tipp, Push, Einsprung) bleibt Sache der
/// Sichtprüfung.
@Suite @MainActor struct SettingsOverviewHostedTests {
    // MARK: - Seitenaufteilung

    /// Gegen „neuer Fall fehlt still": Jede Seite steht in genau einer Gruppe, und die Gruppen
    /// zusammen ergeben genau `allCases` — ohne Doppelung, ohne Verlust. Der Jugendschutz (B-876)
    /// gehört nur dazu, wenn der Build ihn anbietet; sonst fehlt genau er.
    @Test func everyPageAppearsInTheOverviewExactlyOnce() {
        // B-905 PR 6: „TV-Programm“ gehört nur dazu, wenn der Build die Quellen-Liste anbietet — hier ausdrücklich angeboten.
        let shown = SettingsPage.pages(in: .content, parentalControlOffered: true, epgSourcesOffered: true)
            + SettingsPage.pages(in: .system, parentalControlOffered: true, epgSourcesOffered: true)
        #expect(shown.count == SettingsPage.allCases.count)
        #expect(Set(shown) == Set(SettingsPage.allCases))
        for page in SettingsPage.allCases {
            #expect(shown.filter { $0 == page }.count == 1, "\(page) steht nicht genau einmal in der Übersicht.")
        }
    }

    /// Die Reihenfolge ist Teil des Produkts: „Quellen" zuerst, „TV-Programm" dahinter, „Über LuminaTV" zuletzt.
    @Test func theOverviewKeepsTheAgreedOrder() {
        #expect(SettingsPage.pages(in: .content, parentalControlOffered: false)
            == [.sources, .tvProgramme, .library, .search, .playback, .appearance, .storage])
        #expect(SettingsPage.pages(in: .content, parentalControlOffered: true)
            == [.sources, .tvProgramme, .library, .search, .playback, .appearance, .storage, .parentalControl])
        #expect(SettingsPage.pages(in: .system, parentalControlOffered: false) == [.iCloudAndData, .about])
        #expect(SettingsPage.pages(in: .system, parentalControlOffered: true) == [.iCloudAndData, .about])
    }

    /// B-876: Ohne Schalter des Builds bleibt die Übersicht exakt wie zuvor.
    @Test func parentalControlPageIsHiddenWhileTheBuildDoesNotOfferIt() {
        // B-905 PR 6: Die Zählung gilt bei angebotener Quellen-Liste, damit sie nur den Jugendschutz ausnimmt.
        let shown = SettingsPage.pages(in: .content, parentalControlOffered: false, epgSourcesOffered: true)
            + SettingsPage.pages(in: .system, parentalControlOffered: false, epgSourcesOffered: true)
        #expect(!shown.contains(.parentalControl))
        #expect(shown.count == SettingsPage.allCases.count - 1)
    }

    /// B-898 R10a-1 (ersetzt `everyPageHasItsOwnTileTint`, N1): Das Symbolfeld ist neutral, die Seiten unterscheiden
    /// sich über ihr Symbol — zwei gleiche Symbole wären nur Rauschen, und ein leeres fiele in der Übersicht auf.
    @Test func everyPageHasItsOwnSymbol() {
        let symbols = SettingsPage.allCases.map(\.systemImage)
        #expect(symbols.allSatisfy { !$0.isEmpty })
        #expect(Set(symbols).count == symbols.count)
    }

    // MARK: - Kurzwerte

    private func values(posterCacheBytes: Int? = 2048) -> SettingsOverviewValues {
        SettingsOverviewValues(
            sourceCount: 3,
            appearance: .dark,
            posterCacheBytes: posterCacheBytes,
            version: "1.2.2 (25)"
        )
    }

    @Test func eachPageReportsItsShortValue() {
        let values = values()
        #expect(values.value(for: .sources) == .count(3))
        #expect(values.value(for: .appearance) == .appearance(.dark))
        #expect(values.value(for: .storage) == .bytes(2048))
        #expect(values.value(for: .about) == .version("1.2.2 (25)"))
        // `.tvProgramme` trägt erst mit einer gelesenen Zahl einen Kurzwert (EPGSourcesHostedTests).
        for page in [SettingsPage.tvProgramme, .library, .search, .playback, .parentalControl, .iCloudAndData] {
            #expect(values.value(for: page) == nil, "\(page) trägt keinen Kurzwert.")
        }
    }

    /// B-882: Ohne angebotenen Wähler (`artworkPresentation == nil`) bleibt der Kurzwert der
    /// Darstellung exakt der bisherige; mit Wähler kommt die Wahl dazu.
    @Test func theAppearanceValueCarriesThePresentationOnlyWhenOffered() {
        var values = values()
        #expect(values.value(for: .appearance) == .appearance(.dark))
        values.artworkPresentation = .poster
        #expect(values.value(for: .appearance) == .appearanceAndPresentation(.dark, .poster))
        values.artworkPresentation = .backdrop
        #expect(values.value(for: .appearance) == .appearanceAndPresentation(.dark, .backdrop))
        // B-898 R3b: Die Zeile zeigt die Wahl „Automatisch“, nicht deren Ergebnis.
        values.artworkPresentation = .automatic
        #expect(values.value(for: .appearance) == .appearanceAndPresentation(.dark, .automatic))
    }

    /// Ein noch nicht gemessener Poster-Speicher behauptet nichts — keine Null, die es nie gab.
    @Test func anUnmeasuredPosterCacheShowsNoValue() {
        #expect(values(posterCacheBytes: nil).value(for: .storage) == nil)
    }

    /// Eine gemessene Null ist dagegen ein Wert: leer ist eine Auskunft, „unbekannt" keine.
    @Test func aMeasuredEmptyPosterCacheStillShowsAValue() {
        #expect(values(posterCacheBytes: 0).value(for: .storage) == .bytes(0))
    }

    // MARK: - Einsprung auf „Quellen"

    private func source(_ name: String = "Quelle") -> Source {
        Source(kind: .m3uURL, displayName: name)
    }

    @Test func anAddRequestAlwaysWantsTheSourcesPage() {
        #expect(SettingsView.wantsSourcesPage(isAddSourceRequested: true, pendingSourceEditID: nil, sources: []))
    }

    @Test func noRequestDoesNotWantTheSourcesPage() {
        #expect(!SettingsView.wantsSourcesPage(isAddSourceRequested: false, pendingSourceEditID: nil, sources: [source()]))
    }

    /// Eine Kennung ohne passende Quelle (inzwischen gelöscht) darf die Einstellungen nicht bei
    /// jedem Öffnen auf die Quellen-Seite zwingen.
    @Test func anEditRequestForAnUnknownSourceDoesNotWantTheSourcesPage() {
        #expect(!SettingsView.wantsSourcesPage(isAddSourceRequested: false, pendingSourceEditID: UUID(), sources: [source()]))
    }

    @Test func anEditRequestForAKnownSourceWantsTheSourcesPage() {
        let target = source("Ziel")
        #expect(SettingsView.wantsSourcesPage(isAddSourceRequested: false, pendingSourceEditID: target.id, sources: [target]))
    }

    /// Direkt nach einem Import liefert `@Query` oft noch eine leere Liste: erst `false`, mit der
    /// befüllten Liste dann `true` — der Wert wechselt, und `.task(id:)` löst die Navigation aus.
    @Test func anEditRequestBecomesWantedOnceTheSourceArrives() {
        let target = source("Ziel")
        #expect(!SettingsView.wantsSourcesPage(isAddSourceRequested: false, pendingSourceEditID: target.id, sources: []))
        #expect(SettingsView.wantsSourcesPage(isAddSourceRequested: false, pendingSourceEditID: target.id, sources: [target]))
    }

    // MARK: - B-953: Mehr-Tab beim Sperren abräumen

    /// Sperrt das Tor der offenen Einstellungsseite, beginnt der Mehr-Tab neu; sonst bleiben über ihr gepushte Unterseiten
    /// (Senderliste, Bearbeiten mit Zugangsdaten) nach der Rückkehr aus dem Hintergrund offen sichtbar. Die Gegenprobe im
    /// Simulator steht im PR.
    @Test func moreStackResetsOnlyWhenTheOpenSettingsPageLocks() {
        let all = Set(ParentalSensitiveArea.allCases)
        let sourcesLocked = all.subtracting([.sourceManagement])
        #expect(AppRootView.resetsMoreStackOnLock(openSettingsArea: .sourceManagement, openAreas: sourcesLocked))
        #expect(AppRootView.resetsMoreStackOnLock(openSettingsArea: .sourceManagement, openAreas: []))
        // Tor offen, ungeschützte Seite oder keine offene Seite: nichts abräumen.
        #expect(!AppRootView.resetsMoreStackOnLock(openSettingsArea: .sourceManagement, openAreas: all))
        #expect(!AppRootView.resetsMoreStackOnLock(openSettingsArea: nil, openAreas: []))
        // Ein anderes Tor sperrt, das der offenen Seite bleibt offen.
        #expect(!AppRootView.resetsMoreStackOnLock(openSettingsArea: .sourceManagement, openAreas: [.sourceManagement]))
    }

    /// Die Route liegt an einer Stelle; der gemeldete Bereich ist aus ihr abgeleitet, nie eine Kopie.
    /// Schließen die Einstellungen (auch per System-Pop über das Binding), schließt ihre Seite mit, und kein alter
    /// Bereich bleibt stehen.
    @Test func theOpenGatedAreaFollowsTheSettingsRoute() {
        let router = AppRouter()
        var area = router.settingsOpenGatedArea
        #expect(area == nil)
        router.settingsSelectedPage = .sources
        area = router.settingsOpenGatedArea
        #expect(area == nil, "Seite ohne offene Einstellungen meldet nichts")
        router.moreShowsSettings = true
        area = router.settingsOpenGatedArea
        #expect(area == .sourceManagement)
        router.settingsSelectedPage = .appearance
        area = router.settingsOpenGatedArea
        #expect(area == nil, "Zurück auf eine freie Seite")
        router.settingsSelectedPage = .sources
        router.moreShowsSettings = false
        let page = router.settingsSelectedPage
        area = router.settingsOpenGatedArea
        #expect(page == nil, "Mit den Einstellungen schließt ihre Seite")
        #expect(area == nil)
    }

    /// Eine Öffnungsanfrage bei schon offenen Einstellungen merkt nichts vor; das Abräumen beim Sperren
    /// verwirft einen noch offenen Merker, und eine neue Anfrage danach öffnet wieder (Weg zur PIN-Seite bleibt).
    @Test func lockResetDoesNotReopenSettingsFromAStaleRequest() {
        let router = AppRouter()
        router.moreShowsSettings = true
        router.settingsSelectedPage = .sources
        router.openAddSource()
        var pending = router.shouldOpenSettingsFromMore
        #expect(!pending, "Einstellungen offen: nur Tab-Wahl, kein Merker")
        let addRequested = router.isAddSourceRequested
        #expect(addRequested, "Der Auftrag selbst bleibt liegen")

        router.shouldOpenSettingsFromMore = true // ein vor dem Öffnen gesetzter, noch nicht verbrauchter Merker
        router.closeSettingsRouteForLock()
        pending = router.shouldOpenSettingsFromMore
        let shown = router.moreShowsSettings
        let page = router.settingsSelectedPage
        #expect(!pending && !shown && page == nil)

        router.openSettings()
        pending = router.shouldOpenSettingsFromMore
        #expect(pending, "Neue Anfrage nach dem Abräumen öffnet wieder")
    }

    /// Die QR-Übertragung sendet nur bei offenem Tor „Quellen“ an der Sendestelle.
    @Test func pairingSendsOnlyThroughAnOpenSourceGate() {
        #expect(PairingSendPermission.permitsSend(.open))
        #expect(!PairingSendPermission.permitsSend(.locked))
        #expect(!PairingSendPermission.permitsSend(.loading))
        #expect(!PairingSendPermission.permitsSend(.unavailable))
    }

    /// Nur „Quellen" und „TV-Programm" tragen ein Tor in der Übersicht; ihre Seite meldet genau diesen Bereich an den Mehr-Tab.
    @Test func onlyTheSourcesPageReportsAGatedArea() {
        for page in SettingsPage.allCases {
            // B-905 PR 6 (N-4): „TV-Programm“ liegt hinter demselben Tor wie „Quellen“.
            #expect(page.gatedArea == ([.sources, .tvProgramme].contains(page) ? .sourceManagement : nil), "\(page)")
        }
    }
}

/// B-898 R5a (vorher B-882 PR 3: „Wann läuft der Programmheft-Kopf"): Die **gespeicherte Bildwahl wirkt auf
/// die Detailansicht** — über die Freigabe-Regel der App (`ArtworkPresentation.style(raw:context:)`, Schalter
/// und Vorschau-Argument), die die reine Paketfunktion nicht sieht. Entschieden wird nach Fensterbreite und
/// Fensterform, nicht mehr nach Gerät (Nutzerentscheid 2026-11-22). B-898 R3b: dazu „Automatisch“ nach der
/// Fensterform des Fensters.
@Suite @MainActor struct DetailArrangementActivationHostedTests {
    private func arrangement(
        raw: String, width: CGFloat, height: CGFloat, context: ArtworkPresentation.Context = .fixed
    ) -> DetailStageMetrics.Arrangement {
        DetailStageMetrics(
            arrangement: DetailStageMetrics.arrangement(for: ArtworkPresentation.style(raw: raw, context: context)),
            windowWidth: width, visibleHeight: height
        ).arrangement
    }

    /// B-898 R3b: „Automatisch“ — hohes Fenster ergibt die Plakat-Familie, breites das Szenenbild; die gespeicherte
    /// Wahl „Plakat“ wirkt weiter, auch im breiten Fenster. Ohne Angebot zählt „automatic“ wie „nie gewählt“.
    @Test func automaticFollowsTheWindowShapeAndAStoredChoiceStillWins() throws {
        try #require(ArtworkPresentation.isOffered, "Der Test setzt den eingeschalteten Schalter voraus.")
        let tall = ArtworkPresentation.Context(offersAutomatic: true, defaultsToAutomatic: true, windowShape: .tall)
        let wide = ArtworkPresentation.Context(offersAutomatic: true, defaultsToAutomatic: true, windowShape: .wide)
        for raw in ["", "automatic"] {
            #expect(arrangement(raw: raw, width: 820, height: 1_180, context: tall) == .split)
            #expect(arrangement(raw: raw, width: 1_180, height: 820, context: wide) == .scene)
        }
        #expect(arrangement(raw: "poster", width: 1_180, height: 820, context: wide) == .split)
        #expect(arrangement(raw: "backdrop", width: 820, height: 1_180, context: tall) == .scene)
        #expect(arrangement(raw: "automatic", width: 820, height: 1_180, context: .fixed) == .split)
    }

    /// Seit PR 6 ist der Schalter an: Im schmalen Fenster läuft der Plakat-Kopf bei „Plakat" und ohne eigene
    /// Wahl (Standard: Plakat), bei „Szenenbild" der Szenenbild-Kopf.
    @Test func thePosterHeadRunsInTheNarrowWindowUnlessBackdropIsChosen() throws {
        try #require(ArtworkPresentation.isOffered, "Der Test setzt den eingeschalteten Schalter voraus.")
        for raw in ["", "poster"] {
            #expect(arrangement(raw: raw, width: 393, height: 852) == .poster)
        }
        #expect(arrangement(raw: "backdrop", width: 393, height: 852) == .scene)
    }

    /// Das Gerät entscheidet nicht mehr: Auch ein hohes breites Fenster (iPad, Duo aufgeklappt) folgt der
    /// Wahl, ein breites niedriges genauso (Kinobühne: Plakat immer rechts). Der Testhost ist
    /// ein iPhone — früher blieb dessen breite Größenklasse (Max quer) deshalb ohne Plakat-Kopf.
    @Test func theWideWindowFollowsTheStoredChoiceRegardlessOfTheDevice() throws {
        try #require(ArtworkPresentation.isOffered, "Der Test setzt den eingeschalteten Schalter voraus.")
        #expect(arrangement(raw: "poster", width: 820, height: 1_180) == .split)
        #expect(arrangement(raw: "poster", width: 820, height: 500) == .split)
        #expect(arrangement(raw: "backdrop", width: 820, height: 1_180) == .scene)
        #expect(arrangement(raw: "backdrop", width: 820, height: 500) == .scene)
    }
}

/// Nutzerbefund 2026-11-14: Der orange Knopf teilt eine zu lange Beschriftung am Trenner „ · " in
/// Haupt- und Zusatzzeile, statt sie abzuschneiden.
@Suite struct CTAButtonLabelHostedTests {
    @Test func splitsAtTheFirstSeparator() {
        let parts = CTAButtonLabel.parts(of: "Fortsetzen · 10 Min übrig")
        #expect(parts.main == "Fortsetzen")
        #expect(parts.detail == "10 Min übrig")
        let episode = CTAButtonLabel.parts(of: "S01 E02 · noch 12 Min")
        #expect(episode.main == "S01 E02")
        #expect(episode.detail == "noch 12 Min")
    }

    @Test func withoutSeparatorThereIsNoDetail() {
        let parts = CTAButtonLabel.parts(of: "Abspielen")
        #expect(parts.main == "Abspielen")
        #expect(parts.detail == nil)
        #expect(CTAButtonLabel.parts(of: "Weiter · ").detail == nil)
    }
}
