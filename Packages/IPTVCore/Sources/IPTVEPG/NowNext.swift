import Foundation

/// Leichter Sendungs-Schnappschuss für die UI — bewusst ohne SwiftData-Bezug (pur testbar).
public struct ProgrammeInfo: Sendable, Equatable {
    public let title: String
    public let start: Date
    public let stop: Date
    public let desc: String?

    public init(title: String, start: Date, stop: Date, desc: String? = nil) {
        self.title = title
        self.start = start
        self.stop = stop
        self.desc = desc
    }

    /// Dieselbe Sendung um `seconds` verschoben (EPG-Zeitversatz, B-893 PR 2).
    public func shifted(bySeconds seconds: Int) -> ProgrammeInfo {
        guard seconds != 0 else { return self }
        let offset = TimeInterval(seconds)
        return ProgrammeInfo(
            title: title, start: start.addingTimeInterval(offset), stop: stop.addingTimeInterval(offset), desc: desc
        )
    }
}

/// Ergebnis der Now/Next-Auswahl für einen Kanal.
public struct NowNext: Sendable, Equatable {
    public let now: ProgrammeInfo?
    public let next: ProgrammeInfo?

    public init(now: ProgrammeInfo?, next: ProgrammeInfo?) {
        self.now = now
        self.next = next
    }

    /// Dasselbe Ergebnis mit beiden Sendungen um `seconds` verschoben (EPG-Zeitversatz, B-893 PR 2).
    public func shifted(bySeconds seconds: Int) -> NowNext {
        NowNext(now: now?.shifted(bySeconds: seconds), next: next?.shifted(bySeconds: seconds))
    }

    /// Wählt aus einer (nicht notwendig sortierten) Liste von Sendungen die gerade laufende
    /// (`start <= at < stop`) und die danach folgende aus. Bei mehreren überlappenden laufenden
    /// Sendungen greift die früheste (nach `start` sortiert). Bei einer Programmlücke ist `now`
    /// `nil` und `next` die früheste kommende Sendung (`start >= at`).
    public static func select(from programmes: [ProgrammeInfo], at: Date) -> NowNext {
        let chosen = selectedIndices(from: programmes, at: at)
        return NowNext(now: chosen.now.map { programmes[$0] }, next: chosen.next.map { programmes[$0] })
    }

    /// **Dieselbe Auswahl als Positionen** (B-890): Wer zur gewählten Sendung noch etwas aus der
    /// Ursprungszeile braucht (die Beschreibung), bekommt hier ihre Stelle in `programmes` — und
    /// muss sie nicht über Titel oder Zeiten wiederfinden, die bei Doppelungen nicht eindeutig
    /// sind. Bei gleichem Beginn gewinnt die frühere Stelle (stabil); `select` baut auf dieser
    /// Funktion auf, es gibt also genau eine Auswahlregel.
    public static func selectedIndices(
        from programmes: [ProgrammeInfo], at: Date
    ) -> (now: Int?, next: Int?) {
        let order = programmes.indices.sorted {
            (programmes[$0].start, $0) < (programmes[$1].start, $1)
        }
        let now = order.first { programmes[$0].start <= at && at < programmes[$0].stop }
        let nextThreshold = now.map { programmes[$0].stop } ?? at
        let next = order.first { programmes[$0].start >= nextThreshold }
        return (now, next)
    }
}
