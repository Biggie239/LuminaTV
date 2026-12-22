import Foundation

/// **Die Kennungsliste je Bestand als reine Werttypen** (B-905 Stufe 2, Plan §21.2, §21.12).
///
/// Vier Teile, alle ohne SwiftData und ohne Zustand außerhalb ihrer selbst:
/// - `EPGChannelListHash`: der Prüfwert einer Senderkennung (eine Funktion für Schreiben und Lesen),
/// - `EPGChannelListCollector`: sammelt beim Einfügen je Prüfwert das späteste Sendungsende,
/// - `EPGChannelListPayload`: die kodierte Fassung (Formatversion, Anzahl, Bytes),
/// - `EPGChannelList`: der Leser mit der Frage `mayHaveRows(_:after:)`.
///
/// **Die Liste ist eine Obermenge, nie eine Antwort.** Ein gleicher Prüfwert zweier Kennungen ist
/// unschädlich — der Eintrag trägt das spätere Ende, und „ja" beweist ohnehin nichts. Vergröberung ist
/// die sichere Richtung; „nein" muss dagegen immer wahr sein.
enum EPGChannelListHash {
    /// FNV-1a, 64 Bit, über die UTF-8-Bytes der **NFC-Form** der Kennung. Die Normalform steht hier und
    /// nicht beim Aufrufer, damit Schreiber und Leser dieselbe Zeichenform erzwingen (Fehlerklasse
    /// C31). Reines ASCII ist schon NFC und geht ohne Umweg durch.
    static func value(of identifier: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        func mix(_ bytes: some Sequence<UInt8>) {
            for byte in bytes {
                hash ^= UInt64(byte)
                hash = hash &* 0x0000_0100_0000_01b3
            }
        }
        if identifier.utf8.allSatisfy({ $0 < 0x80 }) {
            mix(identifier.utf8)
        } else {
            mix(identifier.precomposedStringWithCanonicalMapping.utf8)
        }
        return hash
    }
}

/// Die kodierte Liste: das, was in die Zeile `CachedEPGChannelList` geschrieben wird.
struct EPGChannelListPayload: Equatable {
    /// Die Fassung des Eintragsformats, die dieser Kodierer schreibt.
    static let formatVersion = 1
    /// Bytes je Eintrag: Prüfwert (8) und spätestes Ende (8).
    static let entrySize = 16
    /// Obergrenze der Einträge. Darüber entsteht keine Liste (nie eine gekürzte).
    static let entryLimit = 20_000

    let formatVersion: Int
    let entryCount: Int
    let entries: Data
}

/// **Der Sammler** — lebt über alle Feeds desselben Umschwenks und wird an der einen Einfügestelle
/// gefüttert (W1). Gesammelt wird der **geschriebene** `stop`-Wert.
///
/// - Je Prüfwert zählt das **Maximum** der Enden, unabhängig von der Reihenfolge der Sendungen.
/// - Schnellweg: Folgt auf eine Kennung dieselbe wie zuvor (der Normalfall im gruppierten Feed),
///   entfallen die Berechnung des Prüfwerts und die Normalisierung. Der Vergleich ist der
///   Swift-Stringvergleich (kanonische Äquivalenz) und führt damit zum selben Prüfwert.
/// - Deckel: Der 20.001. verschiedene Prüfwert lässt die Liste **überlaufen**. Ein Überlauf heißt
///   „keine Liste" (W7); der Sammler gibt dann seinen Speicher frei und nimmt nichts mehr auf.
struct EPGChannelListCollector {
    private(set) var overflowed = false
    let limit: Int

    private var latestEnd: [UInt64: Double] = [:]
    private var lastIdentifier: String?
    private var lastHash: UInt64 = 0

    init(limit: Int = EPGChannelListPayload.entryLimit) {
        self.limit = limit
    }

    /// Anzahl verschiedener Prüfwerte bisher (0 nach einem Überlauf).
    var entryCount: Int { latestEnd.count }

    /// Nimmt eine geschriebene Sendung auf: ihre Kennung und ihr geschriebenes Ende.
    mutating func note(_ identifier: String, stop: Date) {
        guard !overflowed else { return }
        // Ein nicht endliches Ende ließe sich nicht kodieren und wäre als Grenze unbrauchbar. Es wird
        // auf den größten endlichen Wert vergröbert: Die Liste sagt dann „ja", nie ein falsches „nein".
        let end = stop.timeIntervalSinceReferenceDate
        let seconds = end.isFinite ? end : Double.greatestFiniteMagnitude

        let hash: UInt64
        if let lastIdentifier, lastIdentifier == identifier {
            hash = lastHash
        } else {
            hash = EPGChannelListHash.value(of: identifier)
            lastIdentifier = identifier
            lastHash = hash
        }
        record(hash: hash, seconds: seconds)
    }

    /// Nimmt ein Ende unter einem fertigen Prüfwert auf. Eigene Stufe, damit ein Test eine Kollision
    /// zweier Kennungen erzwingen kann, ohne ein echtes Kollisionspaar zu brauchen.
    mutating func note(hash: UInt64, stop: Date) {
        guard !overflowed else { return }
        let end = stop.timeIntervalSinceReferenceDate
        record(hash: hash, seconds: end.isFinite ? end : Double.greatestFiniteMagnitude)
    }

    private mutating func record(hash: UInt64, seconds: Double) {
        if let known = latestEnd[hash] {
            if seconds > known { latestEnd[hash] = seconds }
            return
        }
        guard latestEnd.count < limit else {
            overflowed = true
            latestEnd = [:]
            lastIdentifier = nil
            return
        }
        latestEnd[hash] = seconds
    }

    /// Die kodierte Liste, oder `nil` nach einem Überlauf („keine Liste"). Ohne Sendungen ergibt
    /// sich eine gültige leere Liste mit `entryCount` 0.
    func payload() -> EPGChannelListPayload? {
        guard !overflowed else { return nil }
        var data = Data(capacity: latestEnd.count * EPGChannelListPayload.entrySize)
        for hash in latestEnd.keys.sorted() {
            Self.append(hash.littleEndian, to: &data)
            Self.append((latestEnd[hash] ?? 0).bitPattern.littleEndian, to: &data)
        }
        return EPGChannelListPayload(
            formatVersion: EPGChannelListPayload.formatVersion, entryCount: latestEnd.count, entries: data
        )
    }

    private static func append(_ value: UInt64, to data: inout Data) {
        withUnsafeBytes(of: value) { data.append(contentsOf: $0) }
    }
}

/// **Der Leser** einer gespeicherten Liste. Der Initialisierer **validiert** (Plan §21.12): Anzahl 0
/// bis 20.000, exakte Länge, bekannte Formatfassung, streng aufsteigende und damit eindeutige
/// Prüfwerte, endliche Endzeiten. Jede Verletzung heißt „keine Liste" (`nil`) — nie „leer".
///
/// **Blockweise dekodiert (B-905 PR 3b, Messung):** Die Einträge werden einmal in zwei Felder
/// übertragen, je 8 Byte mit einem unausgerichteten Ladevorgang und ausdrücklicher Umwandlung aus
/// little-endian. Eine Schleife Byte für Byte kostete ohne Optimierung (Debug) rund 1 µs je Eintrag
/// und war der Hauptposten der Seitenzeit; Format und Prüfung sind unverändert.
struct EPGChannelList {
    private let hashes: [UInt64]
    private let ends: [Double]
    var entryCount: Int { hashes.count }

    init?(formatVersion: Int, entryCount: Int, entries: Data) {
        let size = EPGChannelListPayload.entrySize
        guard formatVersion == EPGChannelListPayload.formatVersion,
              (0...EPGChannelListPayload.entryLimit).contains(entryCount),
              entries.count == entryCount * size
        else { return nil }
        var hashes = [UInt64](repeating: 0, count: entryCount)
        var ends = [Double](repeating: 0, count: entryCount)
        let valid = entries.withUnsafeBytes { raw -> Bool in
            var previous: UInt64?
            for index in 0..<entryCount {
                let offset = index * size
                let hash = UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
                let end = Double(bitPattern: UInt64(littleEndian: raw.loadUnaligned(fromByteOffset: offset + 8, as: UInt64.self)))
                if let previous, hash <= previous { return false }
                guard end.isFinite else { return false }
                previous = hash
                hashes[index] = hash
                ends[index] = end
            }
            return true
        }
        guard valid else { return nil }
        self.hashes = hashes
        self.ends = ends
    }

    /// Kann der Bestand eine Zeile dieser Kennung mit Ende **nach** der Grenze haben? Wahr genau dann,
    /// wenn der Eintrag existiert und sein spätestes Ende streng größer als die Grenze ist (Ende
    /// gleich Grenze: nein — die Sendungsabfrage verlangt `stop > Grenze`). Binäre Suche, ohne Abfrage.
    func mayHaveRows(_ identifier: String, after boundary: Date) -> Bool {
        let wanted = EPGChannelListHash.value(of: identifier)
        var low = 0
        var high = hashes.count - 1
        while low <= high {
            let middle = low + (high - low) / 2
            let hash = hashes[middle]
            if hash == wanted {
                let limit = boundary.timeIntervalSinceReferenceDate
                // Eine unbrauchbare Grenze beweist kein „nein".
                return limit.isNaN || ends[middle] > limit
            }
            if hash < wanted { low = middle + 1 } else { high = middle - 1 }
        }
        return false
    }
}
