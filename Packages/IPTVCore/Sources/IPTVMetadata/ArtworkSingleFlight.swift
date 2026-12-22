import Foundation

public struct ArtworkSingleFlightResult: Sendable, Equatable {
    public let didWork: Bool
    public let didWait: Bool
    /// Ende der Wartephase — nur gesetzt, wenn gewartet wurde. Bis hierher reicht die sichtbare
    /// Single-Flight-Wartezeit des Aufrufers; übernimmt er danach die Arbeit selbst, misst der
    /// Loader diese Ersatzphasen bereits einzeln, und sie dürfen nicht noch einmal als Warten
    /// zählen (B-711).
    public let waitEnded: ContinuousClock.Instant?

    public init(didWork: Bool, didWait: Bool, waitEnded: ContinuousClock.Instant? = nil) {
        self.didWork = didWork
        self.didWait = didWait
        self.waitEnded = waitEnded
    }
}

/// **Ein laufender Nachschlag je Schlüssel — und wer dazukommt, wartet auf sein Ergebnis**
/// (B-660).
///
/// **Warum es das braucht.** Vorher stand hier ein `Set` laufender Schlüssel, und ein zweiter
/// Aufrufer kehrte bei einem Treffer **sofort** zurück. Solange jeder Bildschirm seinen eigenen
/// Speicher hatte, traf das nur den eigenen Aufruf. Mit dem app-weiten Speicher trifft es fremde:
/// Der Download-Weg fragt nach einem Poster, findet den Schlüssel besetzt, bekommt sofort `nil` —
/// und schreibt daraufhin das Anbieterbild dauerhaft fest.
///
/// **Die Arbeit läuft beim Eigentümer, nicht in einem eigenen Auftrag**. Ein
/// unstrukturierter `Task` erbt keinen Abbruch: Ein weggescrolltes Raster-Feld hätte seinen
/// Nachschlag weiterlaufen lassen und dabei einen Platz der TMDB-Drossel belegt — genau die
/// Anfragenflut, gegen die `CardArtworkLoader` wartende Aufrufe beim Abbruch aus der Warteschlange
/// nimmt. Weil `work()` hier direkt im Aufrufer läuft, gilt dessen Abbruch unverändert weiter.
///
/// **Der Preis dieser Entscheidung, offen benannt:** Wird der Eigentümer abgebrochen, während
/// jemand wartet, führt der Wartende die Arbeit selbst noch einmal aus, statt ein laufendes
/// Ergebnis zu übernehmen. Das kostet im seltenen Fall einen zweiten Nachschlag. Die Alternative
/// wäre ein eigener Auftrag mit Zählwerk über alle Wartenden — mehr Buchführung an einer Stelle, an
/// der eine falsche Zahl genau den Fehler zurückbrächte, den dieser Typ verhindern soll.
@MainActor
public final class ArtworkSingleFlight<Key: Hashable & Sendable> {

    /// Der Anker eines laufenden Durchgangs. `open(completed:)` weckt alle Wartenden und sagt
    /// ihnen, **ob die Arbeit wirklich getan wurde** — ein abgebrochener Eigentümer kehrt genauso
    /// zurück wie ein erfolgreicher, und ohne diese Auskunft läse der Wartende ein leeres Ergebnis.
    @MainActor
    private final class Flight {
        /// Je Wartendem ein Zettel, damit ein Abgebrochener **seinen** herausnehmen kann und nicht
        /// irgendeinen.
        private var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
        private var outcome: Bool?

        func wait(token: UUID) async -> Bool {
            if let outcome { return outcome }
            return await withCheckedContinuation { waiters[token] = $0 }
        }

        /// Weckt einen abgebrochenen Wartenden sofort — mit „nichts getan", damit er nicht glaubt,
        /// das Ergebnis liege vor. Zweimaliges Aufwecken ist ausgeschlossen: Der Zettel ist nach
        /// dem ersten Mal weg.
        func abandon(token: UUID) {
            waiters.removeValue(forKey: token)?.resume(returning: false)
        }

        func open(completed: Bool) {
            outcome = completed
            let pending = waiters
            waiters = [:]
            for waiter in pending.values { waiter.resume(returning: completed) }
        }
    }

    private var flights: [Key: Flight] = [:]

    public init() {}

    /// Wie viele Durchgänge gerade laufen — für Tests und Diagnose, nicht für Entscheidungen.
    public var runningCount: Int { flights.count }

    /// Führt `work` für `key` aus, falls dafür nichts läuft; sonst wartet dieser Aufruf auf den
    /// bereits laufenden Durchgang. Das Ergebnis hält beide unabhängigen Tatsachen fest: ob der
    /// Aufruf warten musste und ob er die Arbeit anschließend selbst ausgeführt hat.
    ///
    /// **Nach der Rückkehr ist die Arbeit für diesen Schlüssel getan** — entweder von diesem Aufruf
    /// oder von dem, auf den er gewartet hat. Endete jener ohne Ergebnis, weil er abgebrochen
    /// wurde, übernimmt dieser Aufruf sie selbst.
    @discardableResult
    public func run(_ key: Key, work: () async -> Void) async -> ArtworkSingleFlightResult {
        let token = UUID()
        let clock = ContinuousClock()
        var didWait = false
        while let running = flights[key] {
            didWait = true
            // **Auch das Warten muss abbrechbar sein**. Ohne den Griff hier
            // hinge ein weggescrolltes Raster-Feld bis zum Ende des fremden Durchgangs — und
            // könnte danach sogar selbst Eigentümer werden und einen noch lebenden Wartenden
            // aufhalten.
            let completed = await withTaskCancellationHandler {
                await running.wait(token: token)
            } onCancel: {
                Task { @MainActor in running.abandon(token: token) }
            }
            if completed {
                return ArtworkSingleFlightResult(didWork: false, didWait: true, waitEnded: clock.now)
            }
            // Der Eigentümer wurde abgebrochen und hat nichts hinterlassen. Nächster Durchlauf:
            // Entweder steht inzwischen ein neuer Eigentümer da, oder dieser Aufruf wird es selbst
            // — es sei denn, er ist selbst schon abgebrochen.
            if Task.isCancelled {
                return ArtworkSingleFlightResult(didWork: false, didWait: true, waitEnded: clock.now)
            }
        }
        // Ab hier ist die Wartephase vorbei — was noch folgt, ist eigene Arbeit, keine Wartezeit.
        let waitEnded = didWait ? clock.now : nil
        // **Ein abgebrochener Aufrufer wird nicht Eigentümer.** Er käme ohnehin nicht zum Ergebnis
        // und hielte die Wartenden nur eine Runde länger auf.
        if Task.isCancelled {
            return ArtworkSingleFlightResult(didWork: false, didWait: didWait, waitEnded: waitEnded)
        }
        let flight = Flight()
        flights[key] = flight
        await work()
        flights[key] = nil
        // `Task.isCancelled` NACH der Arbeit gelesen: Ein abgebrochener Durchgang kehrt normal
        // zurück, nur eben ohne Ergebnis. Ohne diese Unterscheidung glaubten die Wartenden ihm.
        flight.open(completed: !Task.isCancelled)
        return ArtworkSingleFlightResult(didWork: true, didWait: didWait, waitEnded: waitEnded)
    }
}

extension ArtworkSingleFlight {
    /// Gemessener Flight-Aufruf für die Poster-Sonde (B-711): Sitzungs-Treffer,
    /// Warten und Übernahme zählen für JEDEN Pfad, der hierüber läuft — Poster wie Backdrop.
    /// Sonst enthielte der erste Messdurchgang Arbeit, die im warmen zweiten in keinem Eimer
    /// auftauchte. Der Mitwartende zählt nur seine sichtbare Wartezeit; die
    /// Ersatzarbeit nach einer Übernahme misst der Loader bereits einzeln.
    public func runMeasured(
        _ key: Key,
        probe: PosterResolveProbe = .shared,
        hasStoredValue: () -> Bool,
        work: () async -> Void
    ) async {
        let clock = ContinuousClock()
        let began = clock.now
        let generation = await probe.currentGeneration
        if hasStoredValue() {
            await probe.record(.sessionCache, milliseconds: 0, generation: generation)
            return
        }
        let flightResult = await run(key, work: work)
        guard let source = PosterResolveJoin.source(
            didWait: flightResult.didWait, cancelled: Task.isCancelled
        ) else { return }
        let waitEnd = flightResult.waitEnded ?? clock.now
        await probe.record(
            source, milliseconds: PosterResolveClock.milliseconds(from: began, to: waitEnd),
            generation: generation
        )
    }
}
