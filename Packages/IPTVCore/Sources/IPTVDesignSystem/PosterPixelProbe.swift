import Foundation
import OSLog

/// **Wie lange die Pixel brauchen, sobald die Adresse steht** (B-711).
///
/// Getrennt von der URL-Auflösung, weil beide auf verschiedenen Wegen liegen und eine gemeinsame
/// Zahl die Ursache wieder verdecken würde. Keine Adressen im Protokoll (ADR 0002).
public enum PosterPixelSource: String, Sendable, CaseIterable {
    /// Der Prozess-Bildspeicher hatte eine ausreichend große Fassung.
    case memory
    /// Die Bytes kamen über das Netz.
    case network
    /// Die Bytes lagen als lokale Datei (Download-Vorschaubild).
    case file
    /// Die Bytes kamen aus dem Poster-Plattenspeicher (B-723).
    ///
    /// **Ein eigener Eimer, kein Anhängsel an `network`.** Sonst läse die nächste Messreihe
    /// „Netz: 6 ms" und schlösse daraus, das Netz sei schnell geworden — während in Wahrheit nur
    /// die Platte falsch etikettiert war. Aus einem Vergleich, in dem zwei Dinge gleichzeitig
    /// anders sind, folgt nichts (B-711, B-661).
    case disk
    /// Netz oder Dekodieren ist gescheitert — der Platzhalter blieb sichtbar.
    case failed
    /// Das Feld wurde weggescrollt, bevor etwas ankam.
    case cancelled

    /// Leeres Decoder-Ergebnis: Abbruch zählt vor Fehlschlag.
    public static func afterEmptyDecode(cancelled: Bool) -> PosterPixelSource {
        cancelled ? .cancelled : .failed
    }
}

public struct PosterPixelReport: Sendable, Equatable {
    public let counts: [PosterPixelSource: Int]
    public let p50Milliseconds: [PosterPixelSource: Int]
    public let generation: UInt64

    public init(
        counts: [PosterPixelSource: Int],
        p50Milliseconds: [PosterPixelSource: Int],
        generation: UInt64 = 0
    ) {
        self.counts = counts
        self.p50Milliseconds = p50Milliseconds
        self.generation = generation
    }

    public var logMessage: String {
        var parts = ["poster-pixels", "pass=\(generation)"]
        for source in PosterPixelSource.allCases {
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

public actor PosterPixelProbe {
    public static let shared = PosterPixelProbe()

    public static let subsystem = "de.lokalwerk.iptv.catalog"
    /// Zeilen sind KUMULATIVE Zwischenstände des Durchgangs (siehe
    /// `PosterResolveProbe`): die letzte Zeile je `pass` zählt.
    public static let defaultFlushCount = 40

    private static let logger = Log.posterPixels

    private let flushCount: Int
    /// Nächste Probenzahl, ab der der laufende Durchgang einen Zwischenstand schreibt.
    private var nextSnapshotCount: Int
    private var generation: UInt64 = 0
    /// Nur tatsächlich offene Durchgänge nehmen Proben an. Beim Schließen verschwindet genau
    /// deren Nummer; versetzte Grenzen können einander dadurch nicht beeinflussen.
    private var openGenerations: Set<UInt64> = [0]
    private var counts: [UInt64: [PosterPixelSource: Int]] = [:]
    private var durations: [UInt64: [PosterPixelSource: [Int]]] = [:]

    public init(flushCount: Int = PosterPixelProbe.defaultFlushCount) {
        self.flushCount = max(1, flushCount)
        self.nextSnapshotCount = self.flushCount
    }

    public var currentGeneration: UInt64 { generation }

    public var sampleCount: Int {
        counts[generation]?.values.reduce(0, +) ?? 0
    }

    /// Öffnet den nächsten Durchgang. Späte Proben des alten tragen weiter seine Nummer.
    public func rotate() -> UInt64 {
        let previous = generation
        generation += 1
        openGenerations.insert(generation)
        nextSnapshotCount = flushCount
        return previous
    }

    public func record(
        _ source: PosterPixelSource, milliseconds: Int, generation requested: UInt64? = nil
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
    public func flush(generation requested: UInt64? = nil) -> PosterPixelReport? {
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
    private func flushLocked(generation gen: UInt64) -> PosterPixelReport? {
        guard let report = makeReport(generation: gen) else { return nil }
        counts[gen] = nil
        durations[gen] = nil
        Self.logger.info("\(report.logMessage, privacy: .public)")
        return report
    }

    private func makeReport(generation gen: UInt64) -> PosterPixelReport? {
        guard let bucket = counts[gen], !bucket.isEmpty else { return nil }
        var p50: [PosterPixelSource: Int] = [:]
        for (source, values) in durations[gen] ?? [:] where !values.isEmpty {
            p50[source] = Self.median(values)
        }
        return PosterPixelReport(counts: bucket, p50Milliseconds: p50, generation: gen)
    }

    private static func median(_ values: [Int]) -> Int {
        let sorted = values.sorted()
        return sorted[sorted.count / 2]
    }
}
