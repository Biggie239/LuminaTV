import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// B-898 R5a, Nutzerentscheid 2026-11-22: Leere Meta- und Wertungszeilen werden nur reserviert, solange
/// Angaben noch kommen können — also solange ein Ladeversuch läuft (PR #755).
@Suite("DetailHeadReservation — Reservierung nur solange Angaben kommen können (B-898 R5a)")
struct DetailHeadReservationTests {
    /// (a) lädt → reserviert.
    @Test func whileLoadingBothRowsAreReserved() {
        var reservation = DetailHeadReservation()
        reservation.begin(owner: "film-1")
        #expect(reservation.reservesMeta(hasMeta: false))
        #expect(reservation.reservesRatings(hasRatings: false))
    }

    /// (b) fertig ohne Daten → keine Zeile. Ein neuer Ladeversuch (Netzrückkehr, Sprach- oder Schlüsselwechsel)
    /// reserviert sie erneut — es können wieder Daten kommen; nach seinem Ende entfallen sie wieder.
    @Test func afterASettledLoadWithoutDataTheRowsAreGoneUntilANewAttemptBegins() {
        var reservation = DetailHeadReservation()
        reservation.settle(reservation.begin(owner: "film-1"))
        #expect(!reservation.reservesMeta(hasMeta: false))
        #expect(!reservation.reservesRatings(hasRatings: false))
        let retry = reservation.begin(owner: "film-1")   // erneuter Ladeversuch, derselbe Titel
        #expect(reservation.reservesMeta(hasMeta: false), "neuer Versuch: wieder reserviert")
        #expect(reservation.reservesRatings(hasRatings: false))
        reservation.settle(retry)
        #expect(!reservation.reservesMeta(hasMeta: false), "wieder entfallen, sobald der Versuch endet")
    }

    /// (c) fertig mit Daten → Zeile da; nur die leere Wertungsreihe entfällt.
    @Test func afterASettledLoadWithDataTheRowStays() {
        var reservation = DetailHeadReservation()
        reservation.settle(reservation.begin(owner: "film-1"))
        #expect(reservation.reservesMeta(hasMeta: true))
        #expect(!reservation.reservesRatings(hasRatings: false), "nur die leere Wertungsreihe entfällt")
    }

    /// PR #755: Ob ein Versuch scheiterte oder still leer endete, ist gleich — jeder neue Versuch
    /// reserviert die Zeilen erneut (der automatische Wiederanlauf nach Netzrückkehr). Das Entfallen gilt nur
    /// zwischen den Versuchen.
    @Test func everyNewAttemptReservesTheRowsAgainWhateverTheLastOneEndedWith() {
        var reservation = DetailHeadReservation()
        reservation.settle(reservation.begin(owner: "film-1"))
        #expect(!reservation.reservesMeta(hasMeta: false), "Es läuft keiner mehr: die Zeile entfällt")
        for _ in 0..<3 {
            let attempt = reservation.begin(owner: "film-1")
            #expect(reservation.reservesMeta(hasMeta: false) && reservation.reservesRatings(hasRatings: false))
            reservation.settle(attempt)
            #expect(!reservation.reservesMeta(hasMeta: false) && !reservation.reservesRatings(hasRatings: false))
        }
    }

    /// a: Nach Fehler oder stillem Leerausgang und einem neuen `begin` sind die Zeilen
    /// wieder da — ankommende Daten verschieben den Knopf nicht.
    @Test func dataArrivingDuringANewAttemptDoNotMoveTheButtonRow() {
        var reservation = DetailHeadReservation()
        reservation.settle(reservation.begin(owner: "m3u-1"))
        reservation.begin(owner: "m3u-1")
        func bottom(hasMeta: Bool, hasRatings: Bool) -> CGFloat {
            DetailStageMetrics(
                arrangement: .poster, windowWidth: 393, visibleHeight: 2_000,
                reservesMetaRow: reservation.reservesMeta(hasMeta: hasMeta),
                reservesRatingRow: reservation.reservesRatings(hasRatings: hasRatings)
            ).actionRowBottom
        }
        #expect(bottom(hasMeta: false, hasRatings: false) == bottom(hasMeta: true, hasRatings: true))
    }

    /// Überlappende Versuche: Reserviert bleibt, solange mindestens einer läuft — gleich, welcher zuerst endet
    /// (PR #755: der Abbruch-Nachlauf des älteren nach dem Abschluss des neueren).
    @Test(arguments: [true, false])
    func overlappingAttemptsKeepTheReservationUntilTheLastOneEnds(olderEndsFirst: Bool) {
        var reservation = DetailHeadReservation()
        let older = reservation.begin(owner: "film-1")
        let newer = reservation.begin(owner: "film-1")   // der neuere löst den älteren ab
        reservation.settle(olderEndsFirst ? older : newer)
        #expect(reservation.reservesMeta(hasMeta: false), "einer läuft noch")
        reservation.settle(olderEndsFirst ? newer : older)
        #expect(!reservation.reservesMeta(hasMeta: false) && !reservation.reservesRatings(hasRatings: false))
    }

    /// Ein Ende, das zu einem anderen Titel gehört (veralteter Nachlauf), bleibt wirkungslos.
    @Test func aStaleCompletionOfAnotherTitleIsIgnored() {
        var reservation = DetailHeadReservation()
        let film1 = reservation.begin(owner: "film-1")
        reservation.begin(owner: "film-2")
        reservation.settle(film1)
        #expect(reservation.reservesMeta(hasMeta: false))
    }

    /// PR #755: Dieselbe Ansicht wird wiederverwendet (B-608). A₁, B und A₂ beginnen; das verspätete Ende
    /// von A₁ beendet die Reserve von A₂ nicht, obwohl beide zum selben Titel gehören.
    @Test func aLateEndOfAnEarlierAttemptDoesNotEndTheReservationAfterReturningToTheSameTitle() {
        var reservation = DetailHeadReservation()
        let firstVisit = reservation.begin(owner: "A")
        reservation.begin(owner: "B")
        let secondVisit = reservation.begin(owner: "A")
        reservation.settle(firstVisit)
        #expect(reservation.reservesMeta(hasMeta: false), "A₂ lädt noch")
        reservation.settle(secondVisit)
        #expect(!reservation.reservesMeta(hasMeta: false))
    }

    @Test func aRowFilledLaterStillAppearsAndANewTitleStartsReserved() {
        var reservation = DetailHeadReservation()
        reservation.settle(reservation.begin(owner: "film-1"))
        #expect(reservation.reservesMeta(hasMeta: true), "Angaben, die doch kommen, werden gezeigt")
        reservation.begin(owner: "film-2")
        #expect(reservation.reservesMeta(hasMeta: false) && reservation.reservesRatings(hasRatings: false))
    }

    // MARK: - Maße

    /// Entfallene Zeilen lassen Kopf und Knopf stehen; nur der Text darüber rückt nach.
    @Test func droppedRowsLeaveTheHeadAndTheButtonInPlace() {
        for arrangement in [DetailStageMetrics.Arrangement.scene, .split] {
            for width: CGFloat in [393, 820] {
                let full = DetailStageMetrics(arrangement: arrangement, windowWidth: width, visibleHeight: 1_180)
                let none = DetailStageMetrics(
                    arrangement: arrangement, windowWidth: width, visibleHeight: 1_180, reservesMetaRow: false, reservesRatingRow: false
                )
                #expect(none.headHeight == full.headHeight && none.actionRowBottom == full.actionRowBottom)
            }
        }
    }

    // MARK: - Gehaltener Textblock und ausstehende Wertung (B-972)

    /// Alle Lagen auf einen Blick: Versuch läuft × Textblock gehalten × Wertung steht aus.
    @Test func theRowsFollowTheAttemptTheHoldAndThePendingRating() {
        for runs in [true, false] {
            for isHeld in [true, false] {
                for awaitsRatings in [true, false] {
                    var base = DetailHeadReservation()
                    let attempt = base.begin(owner: "film-1")
                    if !runs { base.settle(attempt) }
                    let shown = base.showing(isHeld: isHeld, awaitsRatings: awaitsRatings)
                    let label = "läuft \(runs), gehalten \(isHeld), Wertung offen \(awaitsRatings)"
                    #expect(shown.reservesMeta(hasMeta: false) == (runs || isHeld), "\(label)")
                    #expect(shown.reservesRatings(hasRatings: false) == (runs || isHeld || awaitsRatings), "\(label)")
                    #expect(shown.reservesRatings(hasRatings: true) && shown.reservesMeta(hasMeta: true))
                }
            }
        }
    }

    /// Die Ergänzung gilt nur für die eine Zeichnung: Der gespeicherte Stand kennt sie nicht.
    @Test func theAdditionDoesNotChangeTheStoredState() {
        var reservation = DetailHeadReservation()
        reservation.settle(reservation.begin(owner: "film-1"))
        _ = reservation.showing(isHeld: true, awaitsRatings: true)
        #expect(!reservation.reservesMeta(hasMeta: false) && !reservation.isLoading)
    }
}
