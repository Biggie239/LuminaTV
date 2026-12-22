import Testing
@testable import IPTVDesignSystem

/// B-898 R8a-2: Die Zeilenhöhe folgt einer Quelle, nämlich der Bedingung, nach der der
/// Jetzt/Gleich-Speicher läuft. Jeder Weg, auf dem Höhenwahl und Ladeentscheidung auseinanderlaufen könnten, ist eine Zeile.
@Suite struct ChannelRowLayoutModeTests {
    private struct ReadFailure: Error {}

    private static let allSignals: [SourceProgrammeSignal] = [.unknown, .available, .absent, .unreadable]

    /// Weg 1–3: Quellsignal anfangs unbekannt, Lesefehler und „vorhanden" — der Speicher lädt, die Höhe ist reserviert.
    @Test(arguments: [SourceProgrammeSignal.unknown, .available, .unreadable])
    func theStoreLoadsSoTheBlockIsReserved(signal: SourceProgrammeSignal) {
        #expect(ChannelRowLayoutMode.resolve(showsProgramme: true, signal: signal) == .programmeBlock)
    }

    /// Weg 4: Nachweislich kein Programm — kompakt.
    @Test func confirmedAbsenceIsCompact() {
        #expect(ChannelRowLayoutMode.resolve(showsProgramme: true, signal: .absent) == .compact)
    }

    /// Weg 5: „EPG aus" ist kompakt, egal was die Quelle meldet (der Speicher ist dort aus).
    @Test(arguments: allSignals)
    func programmeOffIsAlwaysCompact(signal: SourceProgrammeSignal) {
        #expect(ChannelRowLayoutMode.resolve(showsProgramme: false, signal: signal) == .compact)
    }

    /// Weg 6 und 7: Wechsel Liste ↔ „EPG aus" und Rückkehr nach einem Import/einer Sperr-Epoche sind reine Funktionen
    /// von (Programm an/aus, Quellsignal). Das Signal wird neu gelesen; der Modus folgt ihm ohne Zwischenzustand.
    @Test func theModeFollowsTheSignalAfterAReread() {
        #expect(ChannelRowLayoutMode.resolve(showsProgramme: true, signal: .absent) == .compact)
        // Nach einem Import hat die Quelle Programm: neu gelesen, der Block wird reserviert.
        #expect(ChannelRowLayoutMode.resolve(showsProgramme: true, signal: .available) == .programmeBlock)
        // Zurück auf „EPG aus" und wieder auf die Liste.
        #expect(ChannelRowLayoutMode.resolve(showsProgramme: false, signal: .available) == .compact)
        #expect(ChannelRowLayoutMode.resolve(showsProgramme: true, signal: .available) == .programmeBlock)
    }

    /// Die Höhenwahl und die Ladeentscheidung stimmen überein: Nur wo nachweislich nichts kommt (`.absent`) oder die Liste
    /// gar nicht lädt, ist die Zeile kompakt.
    @Test(arguments: allSignals, [true, false])
    func heightChoiceAgreesWithTheLoadDecision(signal: SourceProgrammeSignal, showsProgramme: Bool) {
        let storeMayDeliver = showsProgramme && signal != .absent
        let mode = ChannelRowLayoutMode.resolve(showsProgramme: showsProgramme, signal: signal)
        #expect((mode == .programmeBlock) == storeMayDeliver)
    }

    @Test func aFailedReadIsNeverConfirmedAbsence() {
        #expect(SourceProgrammeSignal(readResult: .success(true)) == .available)
        #expect(SourceProgrammeSignal(readResult: .success(false)) == .absent)
        #expect(SourceProgrammeSignal(readResult: .failure(ReadFailure())) == .unreadable)
    }

    /// Das grobe Signal für Raster und Umschalter bleibt wie vorher: Fehler und „kein Programm" bieten kein Raster an.
    @Test func theCoarseSignalKeepsTheGridRule() {
        #expect(SourceProgrammeSignal.unknown.hasProgrammes == nil)
        #expect(SourceProgrammeSignal.available.hasProgrammes == true)
        #expect(SourceProgrammeSignal.absent.hasProgrammes == false)
        #expect(SourceProgrammeSignal.unreadable.hasProgrammes == false)
    }
}
