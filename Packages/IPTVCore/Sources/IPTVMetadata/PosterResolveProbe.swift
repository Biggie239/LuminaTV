import Foundation
import OSLog

/// **Wo die Wartezeit auf ein Poster-URL wirklich entsteht** (B-711).
///
/// Vier Eimer, die das Backlog unterscheidet — ohne Titel, Adressen oder Schlüssel (ADR 0002):
///
/// * `sessionCache` — der app-weite Anzeige-Speicher (B-660) hatte die Adresse schon.
/// * `enrichmentCache` — der lokale Anreicherungs-Cache (SwiftData) hatte sie.
/// * `enrichmentCacheMiss` — der lokale Cache wurde gelesen, hatte aber keinen Treffer.
/// * `throttle` — gewartet auf einen Platz der TMDB-Drossel.
/// * `network` — eine echte Titel-Suche (nur der Transport).
/// * `networkTail` — Dekodieren und Cache-Schreiben NACH dem letzten Netz-Roundtrip, bis die
///   Adresse beim Aufrufer ist — sonst bliebe langsame lokale Arbeit unsichtbar.
/// * `singleFlight` — gewartet, bis ein anderer Aufruf denselben Titel aufgelöst hat.
///
/// `cooldown` und `miss` sind keine Wartezeit, sondern erklärte Leerstände. `cancelled` ist ein
/// weggescrolltes Feld, kein Fehlschlag.
///
/// **Eine Zeile für viele Karten.** Ein Eintrag je sichtbarer Karte würde das Protokoll fluten
/// und die Messung selbst zur Last machen. Stattdessen sammelt die Sonde und schreibt genau eine
/// verdichtete Zeile, sobald genug Proben da sind — oder der Test sie ausdrücklich ausgibt.
public enum PosterResolveSource: String, Sendable, CaseIterable {
    case sessionCache
    case enrichmentCache
    case enrichmentCacheMiss
    case throttle
    case network
    case networkTail
    case singleFlight
    case cooldown
    case miss
    case cancelled
}

/// Messergebnis eines Mitwartenden. Die Dauer ist die Single-Flight-Wartezeit, nicht
/// der Pfad des Eigentümers — deshalb ein eigener Eimer statt `.network`.
///
/// **Bewusste Grenze (dokumentiert statt gefixt):** `cancelled` ist in zwei
/// seltenen Randpfaden nicht exakt einmalig — ein Abbruch VOR dem Flug-Beitritt erzeugt kein
/// Sample, ein Abbruch WÄHREND der Ersatzarbeit eines Übernehmers deren zwei (Loader + hier).
/// `cancelled` ist erklärtermaßen kein Warte-Eimer und geht in die B-711-Kernauswertung
/// (Datenbank vs. Netz) nicht ein; die exakte Einmal-Buchführung wäre weitere
/// Koordinationslogik ohne Einfluss auf die Messfrage.
public enum PosterResolveJoin {
    public static func source(didWait: Bool, cancelled: Bool) -> PosterResolveSource? {
        if !didWait { return nil }
        return cancelled ? .cancelled : .singleFlight
    }
}

/// Verdichteter Stand einer Ernte. Fehlende Perzentile bleiben `nil` — kein Eimer, keine Zahl.
public struct PosterResolveReport: Sendable, Equatable {
    public let counts: [PosterResolveSource: Int]
    public let p50Milliseconds: [PosterResolveSource: Int]
    public let generation: UInt64

    public init(
        counts: [PosterResolveSource: Int],
        p50Milliseconds: [PosterResolveSource: Int],
        generation: UInt64 = 0
    ) {
        self.counts = counts
        self.p50Milliseconds = p50Milliseconds
        self.generation = generation
    }

    /// Maschinenlesbar in `schlüssel=wert`. Quellen ohne Proben erscheinen nicht.
    public var logMessage: String {
        var parts = ["poster-resolve", "pass=\(generation)"]
        for source in PosterResolveSource.allCases {
            if let count = counts[source], count > 0 {
                parts.append("\(source.rawValue)=\(count)")
            }
            if let p50 = p50Milliseconds[source] {
                parts.append("\(source.rawValue)P50=\(p50)")
            }
        }
        return parts.joined(separator: " ")
    }
}

/// Sammelt Proben und gibt sie gebündelt aus.
///
/// Bewusst ein Aktor, nicht der Hauptakteur: Die heißen Pfade liegen schon auf dem Loader-Aktor
/// bzw. kommen vom Hauptakteur nur für den Sitzungs-Treffer. Ein Sprung auf den Hauptakteur je
/// Karte wäre genau die Last, die B-660 vom Zeichen-Thread fernhalten wollte.
public actor PosterResolveProbe {
    public static let shared = PosterResolveProbe()

    public static let subsystem = "de.lokalwerk.iptv.catalog"

    /// Nach so vielen Proben eine Zeile — klein genug für eine Rasterseite, groß genug, dass
    /// ein flottes Scrollen nicht dauernd schreibt. Die Zeile ist ein KUMULATIVER Zwischenstand
    /// des Durchgangs: Perzentile mehrerer 40er-Häppchen ließen sich nachträglich
    /// nicht zu einem Durchgangs-P50 zusammensetzen — die letzte Zeile je `pass` zählt.
    public static let defaultFlushCount = 40

    private static let logger = Log.posterResolve

    private let flushCount: Int
    /// Nächste Probenzahl, ab der der laufende Durchgang einen Zwischenstand schreibt.
    private var nextSnapshotCount: Int
    private var generation: UInt64 = 0
    /// Nur tatsächlich offene Durchgänge nehmen Proben an. Beim Schließen verschwindet genau
    /// deren Nummer; versetzte Grenzen können einander dadurch weder öffnen noch vorzeitig sperren.
    private var openGenerations: Set<UInt64> = [0]
    private var counts: [UInt64: [PosterResolveSource: Int]] = [:]
    private var durations: [UInt64: [PosterResolveSource: [Int]]] = [:]

    public init(flushCount: Int = PosterResolveProbe.defaultFlushCount) {
        self.flushCount = max(1, flushCount)
        self.nextSnapshotCount = self.flushCount
    }

    public var currentGeneration: UInt64 { generation }

    public var sampleCount: Int {
        counts[generation]?.values.reduce(0, +) ?? 0
    }

    /// Öffnet den nächsten Durchgang. Späte Proben des alten tragen weiter seine Nummer, bis
    /// `flush(generation:)` ihn beim Hintergrundwechsel ausgibt.
    public func rotate() -> UInt64 {
        let previous = generation
        generation += 1
        openGenerations.insert(generation)
        nextSnapshotCount = flushCount
        return previous
    }

    public func record(
        _ source: PosterResolveSource, milliseconds: Int, generation requested: UInt64? = nil
    ) {
        let gen = requested ?? generation
        guard openGenerations.contains(gen) else { return }
        counts[gen, default: [:]][source, default: 0] += 1
        if milliseconds >= 0 {
            durations[gen, default: [:]][source, default: []].append(milliseconds)
        }
        // Zwischenstand OHNE Leeren: Die Rohdauern bleiben bis zum Durchgangs-
        // Flush erhalten, damit die letzte Zeile das echte Durchgangs-P50 trägt.
        if gen == generation, sampleCount >= nextSnapshotCount {
            if let report = makeReport(generation: gen) {
                Self.logger.info("\(report.logMessage, privacy: .public)")
            }
            nextSnapshotCount += flushCount
        }
    }

    @discardableResult
    public func flush(generation requested: UInt64? = nil) -> PosterResolveReport? {
        let gen = requested ?? generation
        if gen != generation {
            openGenerations.remove(gen)
        } else {
            nextSnapshotCount = flushCount
        }
        return flushLocked(generation: gen)
    }

    public func reset() {
        generation = 0
        openGenerations = [0]
        nextSnapshotCount = flushCount
        counts = [:]
        durations = [:]
    }

    @discardableResult
    private func flushLocked(generation gen: UInt64) -> PosterResolveReport? {
        guard let report = makeReport(generation: gen) else { return nil }
        counts[gen] = nil
        durations[gen] = nil
        Self.logger.info("\(report.logMessage, privacy: .public)")
        return report
    }

    /// **Bewusste Grenze (dokumentiert statt gefixt):** Jeder Zwischenstand
    /// sortiert die kumulierten Dauern des Durchgangs neu. Das sind Int-Arrays in
    /// Tausender-Größe auf einem eigenen Aktor — Mikrosekunden je Schnappschuss, gedeckelt
    /// durch die 40er-Schwelle. Ein Streaming-Quantil-Schätzer wäre für ein temporäres
    /// Messwerkzeug (B-711) mehr Code als die gesamte Sonde.
    private func makeReport(generation gen: UInt64) -> PosterResolveReport? {
        guard let bucket = counts[gen], !bucket.isEmpty else { return nil }
        var p50: [PosterResolveSource: Int] = [:]
        for (source, values) in durations[gen] ?? [:] where !values.isEmpty {
            p50[source] = Self.median(values)
        }
        return PosterResolveReport(counts: bucket, p50Milliseconds: p50, generation: gen)
    }

    private static func median(_ values: [Int]) -> Int {
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }
}

public enum PosterResolveClock {
    public static func milliseconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Int {
        let duration = start.duration(to: end)
        return Int(duration.components.seconds * 1_000
            + duration.components.attoseconds / 1_000_000_000_000_000)
    }
}
