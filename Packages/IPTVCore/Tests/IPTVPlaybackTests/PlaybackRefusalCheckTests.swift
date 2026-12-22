import Foundation
import Testing
@testable import IPTVPlayback

/// Die Einordnung der Nachfrage nach einem gescheiterten Start (B-662).
///
/// **Was hier wirklich abgesichert wird:** nicht die Erkennung — die ist ein Nachschlagen in einer
/// kurzen Liste —, sondern die **Zurückhaltung**. Diese Prüfung darf nur dann behaupten „der
/// Anbieter gibt diesen Titel nicht her", wenn die Antwort sich auf **die angefragte Ressource**
/// bezieht. Eine falsche Erklärung ist schlimmer als keine: Sie führt die Nutzerin von der echten
/// Ursache weg.
@Suite struct PlaybackRefusalCheckTests {

    @Test func theMeasuredCaseIsRecognised() {
        // Der Befund aus der Nachmessung vom 2026-08-07: Titel 1 der Playlist antwortete
        // reproduzierbar mit 406, während Titel 2 sauber Video lieferte.
        #expect(PlaybackRefusalCheck.verdict(statusCode: 406) == .providerRefusesTitle)
    }

    @Test func onlyResourceSpecificStatusesBlameTheTitle() {
        for status in [404, 406, 410, 451] {
            #expect(
                PlaybackRefusalCheck.verdict(statusCode: status) == .providerRefusesTitle,
                "\(status) bezieht sich auf die angefragte Ressource"
            )
        }
    }

    @Test func throttlingNeverBlamesTheTitle() {
        // **Die wichtigste Zeile dieser Suite**: Unter Drosselung antwortet der
        // Anbieter für JEDEN Titel mit 429. Die erste Fassung hätte damit den halben Katalog als
        // „nicht verfügbar" gemeldet — ausgerechnet unter den Bedingungen, wegen derer es das
        // Anfragebudget überhaupt gibt (B-664).
        #expect(PlaybackRefusalCheck.verdict(statusCode: 429) == .inconclusive)
        // 408 beschreibt die Anfrage, nicht den Titel.
        #expect(PlaybackRefusalCheck.verdict(statusCode: 408) == .inconclusive)
    }

    @Test func accessProblemsAreNeverBlamedOnTheTitle() {
        // 401 und 403 sagen etwas über den Zugang: abgelaufene Zugangsdaten, gesperrtes Konto, an
        // die IP gebundener Zugang (B-661). Wer hier „Titel nicht verfügbar" läse, käme nie auf
        // seine Zugangsdaten.
        #expect(PlaybackRefusalCheck.verdict(statusCode: 401) == .inconclusive)
        #expect(PlaybackRefusalCheck.verdict(statusCode: 403) == .inconclusive)
    }

    @Test func aFriendlyAnswerIsNoProof() {
        // **Status 200 zählt bewusst NICHT mehr**: Eine Fehlerseite mit 200 kann ebenso
        // gut eine abgelaufene Sitzung sein — `DownloadPayloadCheck` dokumentiert genau diesen
        // Fall. Der Medientyp belegt nur „kein Medium", nicht „dieser Titel fehlt". Die erste
        // Fassung hat hier über die Messung hinaus verallgemeinert.
        #expect(PlaybackRefusalCheck.verdict(statusCode: 200) == .inconclusive)
        #expect(PlaybackRefusalCheck.verdict(statusCode: 206) == .inconclusive)
    }

    @Test func aServerProblemIsNoJudgementAboutTheTitle() {
        // 5xx ist ein Zustand des Servers — morgen kann derselbe Titel laufen.
        for status in [500, 502, 503, 504] {
            #expect(
                PlaybackRefusalCheck.verdict(statusCode: status) == .inconclusive,
                "Serverfehler \(status) darf nicht dem Titel angelastet werden"
            )
        }
    }

    @Test func measuredProviderCodesGetTheirOwnVerdicts() {
        // B-966, Mitschnitt vom 2026-12-15: Film ohne Datei → 400 (nach Weiterleitung), belegter
        // Einzelzugang nach Netzwechsel → 458. Keines von beiden ist allgemein ein Titel-Urteil.
        #expect(PlaybackRefusalCheck.verdict(statusCode: 400) == .badRequest)
        #expect(PlaybackRefusalCheck.verdict(statusCode: 458) == .accountBusy)
        #expect(PlaybackRefusalCheck.verdict(statusCode: 400) != .providerRefusesTitle)
    }

    @Test func theListStaysNarrowByConstruction() {
        // Gegenprobe gegen ein Zurückrutschen zur Negativliste: Von allen 4xx-Codes dürfen NUR die
        // vier ressourcenbezogenen anschlagen. Kommt später einer dazu, muss er hier bewusst
        // eingetragen werden — genau das ist der Zweck der Positivliste.
        // 400 hat seit B-966 ein eigenes Urteil (`.badRequest`), das nur die Wartekarte als toten Titel liest.
        let erlaubt: Set<Int> = [400, 404, 406, 410, 451]
        for status in 400...451 where !erlaubt.contains(status) {
            #expect(
                PlaybackRefusalCheck.verdict(statusCode: status) == .inconclusive,
                "\(status) ist nicht ressourcenbezogen und darf nichts behaupten"
            )
        }
    }
}
