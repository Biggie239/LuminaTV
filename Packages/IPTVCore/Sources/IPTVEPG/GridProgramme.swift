import Foundation

/// Eine Sendung im Raster (B-878) — **ohne Beschreibung**.
///
/// Das Raster liest je Sender bis zu einige hundert Sendungen; `desc` kann lang sein und wird nur
/// für die eine angetippte Sendung gebraucht. Sie wird deshalb gesondert nachgeladen
/// (`ProgrammeStore.programmeDescription`), nicht in jeder Zelle vorgehalten.
public struct GridProgramme: Sendable, Equatable, Hashable {
    public let title: String
    public let start: Date
    public let stop: Date

    public init(title: String, start: Date, stop: Date) {
        self.title = title
        self.start = start
        self.stop = stop
    }

    /// Dieselbe Sendung um `seconds` verschoben (EPG-Zeitversatz, B-893 PR 2).
    public func shifted(bySeconds seconds: Int) -> GridProgramme {
        guard seconds != 0 else { return self }
        let offset = TimeInterval(seconds)
        return GridProgramme(title: title, start: start.addingTimeInterval(offset), stop: stop.addingTimeInterval(offset))
    }
}
