import Foundation
import IPTVProviders

/// Messkontext eines Artwork-Aufrufs im `CardArtworkLoader` (B-711): gelesenes Feld, eine Uhr,
/// ein Durchgang. Eigene Datei, damit die Messverdrahtung den Loader nicht sprengt.
struct ArtworkCacheMeasurement {
    let pathFrom: KeyPath<TMDBTitleDetails, String?>
    let clock: ContinuousClock
    let generation: UInt64?
}

/// Merkt sich das Ende des letzten erfolgreichen Netz-Roundtrips — der `networkTail`-Eimer
/// (Dekodieren + Cache-Schreiben bis zur Rückgabe) beginnt genau dort.
actor PosterTransportEndMark {
    private(set) var last: ContinuousClock.Instant?

    /// Behält das **späteste** Ende: Ein volles TMDB-Nachschlagen schickt mehrere Anfragen
    /// gleichzeitig, und eine früher beendete darf die Marke nach dem Actor-Sprung nicht
    /// zurückdrehen.
    func mark(_ instant: ContinuousClock.Instant) {
        if let last, last >= instant { return }
        last = instant
    }
}

/// Misst jeden tatsächlichen `HTTPTransport`-Aufruf als `network` (Abbruch bleibt Abbruch) und
/// setzt bei Erfolg die Marke für den `networkTail`-Eimer.
func posterNetworkMeasuredTransport(
    base: HTTPTransport,
    probe: PosterResolveProbe?,
    clock: ContinuousClock,
    generation: UInt64?,
    endMark: PosterTransportEndMark
) -> HTTPTransport {
    guard let probe else { return base }
    return HTTPTransport { url in
        let started = clock.now
        do {
            let data = try await base.data(url)
            // EIN Antwort-Ende für beide Eimer: Der Actor-Sprung des `record`
            // selbst darf weder in `network` noch aus `networkTail` herausfallen.
            let ended = clock.now
            await probe.record(
                Task.isCancelled ? .cancelled : .network,
                milliseconds: PosterResolveClock.milliseconds(from: started, to: ended),
                generation: generation
            )
            await endMark.mark(ended)
            return data
        } catch {
            await probe.record(
                Task.isCancelled ? .cancelled : .network,
                milliseconds: PosterResolveClock.milliseconds(from: started, to: clock.now),
                generation: generation
            )
            throw error
        }
    }
}

/// Gegenstück für TMDB (B-902 PR 4a): Jeder tatsächliche Aufruf zählt als `network`, ein Abbruch
/// bleibt Abbruch, ein Erfolg setzt die Marke für den `networkTail`-Eimer.
func posterNetworkMeasuredTMDBTransport(
    base: TMDBTransport,
    probe: PosterResolveProbe?,
    clock: ContinuousClock,
    generation: UInt64?,
    endMark: PosterTransportEndMark
) -> TMDBTransport {
    guard let probe else { return base }
    return TMDBTransport { url in
        let started = clock.now
        do {
            let response = try await base.send(url)
            let ended = clock.now
            await probe.record(
                Task.isCancelled ? .cancelled : .network,
                milliseconds: PosterResolveClock.milliseconds(from: started, to: ended),
                generation: generation
            )
            await endMark.mark(ended)
            return response
        } catch {
            await probe.record(
                Task.isCancelled ? .cancelled : .network,
                milliseconds: PosterResolveClock.milliseconds(from: started, to: clock.now),
                generation: generation
            )
            throw error
        }
    }
}
