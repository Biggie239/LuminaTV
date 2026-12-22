import Foundation

/// **Erkennt, dass die Übertragung der laufenden Archivdatei fertig ist** (B-891, Plan 11.2 und
/// 12.1) — Voraussetzung, damit ein zweiter Player die nächste Datei vorausladen darf.
///
/// Fertig heißt nur, wenn **drei unabhängige Zeichen zusammenkommen**:
/// 1. Restlaufzeit im Fenster 40 s … 6 s (beide Grenzen eingeschlossen),
/// 2. die „end of stream"-Meldung der aktuellen Generation liegt vor,
/// 3. über mindestens 3 s wächst der Demux-Zähler, während der Lesezähler steht — bei spielender
///    Wiedergabe ohne Pause und ohne anhängigen Sprung.
///
/// **Was die drei Zeichen sagen (M7, B-930 D2-4):** „Diese Verbindung liest nicht mehr“ — nicht „die Datei ist vollständig
/// da“. Die Zeile „end of stream“ kommt 0,7–1,2 ms nach dem letzten Byte, **auch beim Abriss** (RST/FIN ohne `Error`); erst
/// `Stopping` mit der Position verrät, ob es das Ende war. Die Dreifachbedingung ist beim Abriss ebenfalls erfüllt. Die Zusage
/// gilt der **beobachteten Leseruhe** (A liest nach der Freigabe nicht erneut, M10g), nicht einer allgemeinen Exklusivität
/// der Anbieterverbindung (K6). Ob ein Ende natürlich ist, urteilt allein die Sitzung (`ArchiveTimeline.continuation`):
/// nur ihr Ergebnis `.next` darf eine Übernahme versuchen (Invariante A6).
///
/// Das Verfahren darf nur in eine Richtung irren: zu wenig Vorausladen. Zu frühes Öffnen wären
/// zwei gleichzeitige Übertragungen. Reiner Wert ohne Uhr und ohne Player (Muster
/// `PlaybackStallWatch`); die Engine füttert ihn im Sekundentakt. Es wird nie Text einer
/// Meldung gespeichert, nur ein Ja/Nein.
public struct ArchiveTransferWatch: Sendable, Equatable {
    public static let windowUpperBound: TimeInterval = 40
    public static let windowLowerBound: TimeInterval = 6
    /// So lange muss der Demux-Zähler bei stehendem Lesezähler wachsen.
    public static let counterDuration: TimeInterval = 3
    /// So lange nach einem Sprung zählt keine Meldung, und die Zählerbedingung beginnt erst danach.
    public static let seekLockout: TimeInterval = 3

    /// Eine Probe im Sekundentakt.
    public struct Sample: Sendable, Equatable {
        /// Abschnittslänge minus Engine-Zeit.
        public var remaining: TimeInterval
        /// „end of stream" für die **aktuelle Generation** gemeldet (Zuordnung macht die Engine).
        public var hasEndOfStreamMessage: Bool
        /// Zähler der Bibliothek (`Int32`-Bitmuster; Differenzen modulo 2³²).
        public var readBytes: UInt32
        public var demuxReadBytes: UInt32
        /// Spielt gerade (nicht pausiert, nicht beendet).
        public var isPlaying: Bool
        public var hasPendingSeek: Bool
        /// Sekunden seit dem letzten Sprung, `nil` wenn keiner stattfand.
        public var secondsSinceLastSeek: TimeInterval?

        public init(
            remaining: TimeInterval, hasEndOfStreamMessage: Bool,
            readBytes: UInt32, demuxReadBytes: UInt32,
            isPlaying: Bool, hasPendingSeek: Bool, secondsSinceLastSeek: TimeInterval?
        ) {
            self.remaining = remaining
            self.hasEndOfStreamMessage = hasEndOfStreamMessage
            self.readBytes = readBytes
            self.demuxReadBytes = demuxReadBytes
            self.isPlaying = isPlaying
            self.hasPendingSeek = hasPendingSeek
            self.secondsSinceLastSeek = secondsSinceLastSeek
        }
    }

    private var lastReadBytes: UInt32?
    private var lastDemuxBytes: UInt32?
    private var lastUptime: TimeInterval?
    /// Die vorige Probe durfte zählen. Nur dann liegt das ganze Intervall bis jetzt im erlaubten
    /// Zustand (kein Fenster davor, keine Pause, kein Sprung dazwischen).
    private var lastWasCountable = false
    /// Beginn der laufenden Folge „Demux wächst, Lesen steht".
    private var counterStreakStart: TimeInterval?

    public init() {}

    /// Wertet eine Probe aus. `true` nur, wenn alle drei Zeichen jetzt zusammenstehen.
    public mutating func observe(_ sample: Sample, nowUptime: TimeInterval) -> Bool {
        let inLockout = sample.secondsSinceLastSeek.map { $0 < Self.seekLockout } ?? false
        let inWindow = sample.remaining <= Self.windowUpperBound
            && sample.remaining >= Self.windowLowerBound
        let mayCount = sample.isPlaying && !sample.hasPendingSeek && !inLockout && inWindow

        defer {
            lastReadBytes = sample.readBytes
            lastDemuxBytes = sample.demuxReadBytes
            lastUptime = nowUptime
            lastWasCountable = mayCount
        }

        guard mayCount else {
            counterStreakStart = nil
            return false
        }
        if lastWasCountable, let lastReadBytes, let lastDemuxBytes, let lastUptime {
            let readDelta = sample.readBytes &- lastReadBytes
            let demuxDelta = sample.demuxReadBytes &- lastDemuxBytes
            // Wachstum = kleine positive Differenz; ein „Rückwärtssprung" (Zähler neu) zählt nicht.
            let demuxGrew = demuxDelta > 0 && demuxDelta < 1 << 31
            if readDelta == 0, demuxGrew {
                if counterStreakStart == nil { counterStreakStart = lastUptime }
            } else {
                counterStreakStart = nil
            }
        } else {
            counterStreakStart = nil
        }
        guard sample.hasEndOfStreamMessage, let start = counterStreakStart else { return false }
        return nowUptime - start >= Self.counterDuration
    }

    /// Neuer Titel, neuer Abschnitt oder Übernahme: alles vergessen.
    public mutating func reset() {
        self = ArchiveTransferWatch()
    }
}
