import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Die Deutung einer Antwort in der Vorauflösung der Weiterleitung (B-676, PR B).
///
/// **Warum die Fälle typisiert sind und nicht optional:** Sie ziehen Verschiedenes nach sich.
/// `refused` darf nie wiederholt werden — die B-654-Lehre: Der Anbieter, um den es hier geht,
/// sperrt nachweislich IP-bezogen, und ein zweiter Anlauf gegen eine ablehnende Gegenstelle kostet
/// Budget und kann eine Sperre auslösen. `noRedirect` heißt „hier gibt es nichts zu heilen".
@Suite struct DownloadRedirectPlanTests {

    private let origin = URL(string: "http://provider.invalid:8880/movie/1.mkv")!

    // MARK: - Der Fall, für den es den ganzen Heilweg gibt

    @Test func aRedirectToAnAbsoluteTargetIsFollowed() {
        let step = DownloadRedirectPlan.step(
            statusCode: 302, location: "http://203.0.113.7:15001/stream/1.mkv", from: origin
        )
        #expect(step == .follow(URL(string: "http://203.0.113.7:15001/stream/1.mkv")!))
    }

    @Test func aRelativeLocationIsResolvedAgainstTheRequestedAddress() {
        // Eine relative Location ist erlaubt und kommt in der Praxis vor. Ohne die Auflösung
        // entstünde daraus eine unbrauchbare Adresse — und der Heilweg endete grundlos im
        // Rückfall, obwohl das Ziel bekannt war.
        let step = DownloadRedirectPlan.step(
            statusCode: 302, location: "/stream/1.mkv", from: origin
        )
        #expect(step == .follow(URL(string: "http://provider.invalid:8880/stream/1.mkv")!))
    }

    @Test func everyRedirectStatusCounts() {
        // Anbieter verwenden 301, 302, 303, 307 und 308 durcheinander. Eine Liste einzelner Codes
        // hätte hier über kurz oder lang eine Lücke.
        for statusCode in [301, 302, 303, 307, 308] {
            let step = DownloadRedirectPlan.step(
                statusCode: statusCode, location: "http://203.0.113.7:15001/f.mkv", from: origin
            )
            #expect(step == .follow(URL(string: "http://203.0.113.7:15001/f.mkv")!))
        }
    }

    // MARK: - Die Fehlerpfade, die alle im Rückfall enden

    @Test func aRefusingProviderIsNeverRetried() {
        for statusCode in [401, 403] {
            #expect(DownloadRedirectPlan.step(
                statusCode: statusCode, location: nil, from: origin
            ) == .refused)
        }
    }

    @Test func aDirectAnswerLeavesNothingToHeal() {
        // Ohne Weiterleitung gibt es kein Literal, das übersetzt werden könnte. Der Heilweg hat
        // hier nichts zu tun — und das ist ein Ergebnis, kein Fehler.
        for statusCode in [200, 206] {
            #expect(DownloadRedirectPlan.step(
                statusCode: statusCode, location: nil, from: origin
            ) == .noRedirect)
        }
    }

    @Test func aBrokenOrMissingLocationIsUnusable() {
        // **Der Leerraum-Fall ist rot-zuerst gelernt:** Eine Location aus Leerzeichen löst sich
        // gegen die angefragte Adresse zu genau dieser Adresse auf — ohne Trimmen wäre daraus ein
        // Sprung auf sich selbst geworden.
        //
        // Nicht in dieser Liste, weil es ehrlicherweise ein gültiger relativer Verweis ist:
        // eine merkwürdige Zeichenkette ohne Schema. Sie wird verfolgt, scheitert am Ziel, und der
        // Heilweg endet dort im Rückfall — das ist der richtige Weg, nicht dieser hier.
        for location in [nil, "", "   ", "\n", "ftp://203.0.113.7/f.mkv", "http://"] {
            #expect(
                DownloadRedirectPlan.step(
                    statusCode: 302, location: location, from: origin
                ) == .unusable,
                "Location \(location ?? "nil") darf keinen Sprung ergeben"
            )
        }
    }

    @Test func aSelfRedirectIsNotAHop() {
        // Der Hop-Deckel fängt eine Schleife ohnehin, aber sie hier zu erkennen spart zwei
        // Anfragen gegen eine Gegenstelle, die ohnehin nichts Neues liefert (B-664).
        #expect(DownloadRedirectPlan.step(
            statusCode: 302, location: origin.absoluteString, from: origin
        ) == .unusable)
    }

    @Test func anUnexpectedStatusIsUnusable() {
        for statusCode in [404, 429, 500, 503, 0] {
            #expect(DownloadRedirectPlan.step(
                statusCode: statusCode, location: nil, from: origin
            ) == .unusable)
        }
    }

    // MARK: - Die Deckel

    @Test func theHopLimitAndTimeoutStayWithinTheirBudget() {
        // Der Hop-Deckel begrenzt, was eine fehlkonfigurierte Gegenstelle an Anfragen auslösen kann
        // (B-664). Die Frist je Sprung liegt deutlich unter der Erste-Byte-Frist: Dieser Weg läuft
        // im App-Prozess, wo dieselben Ziele in der Messung in Millisekunden geantwortet haben.
        #expect(DownloadRedirectPlan.hopLimit == 3)
        #expect(DownloadRedirectPlan.hopTimeout == 15)
        #expect(DownloadRedirectPlan.hopTimeout < DownloadPolicy.firstByteTimeout)
    }
}
