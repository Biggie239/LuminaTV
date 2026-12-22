import Testing
import Foundation
@testable import IPTVModels

/// B-908 P4a: das Lese-Tor (Plan §22.10 K9, §22.11 N7) und der Nutzerschalter (L2).
///
/// Die Suite läuft seriell: Der Debug-Öffner ist ein Wert in den `UserDefaults`, den alle Tests dieser
/// Suite setzen und wieder entfernen.
@Suite(.serialized) struct TitleGroupingReadGateTests {
    #if DEBUG
    private func withDebug<T>(_ value: Bool?, _ body: () throws -> T) rethrows -> T {
        let previous = UserDefaults.standard.object(forKey: TitleGroupingReadGate.debugKey) as? Bool
        defer { TitleGroupingReadGate.setDebugOverride(previous) }
        TitleGroupingReadGate.setDebugOverride(value)
        return try body()
    }
    #endif

    @Test func ohneNahtUndOhneDebugFolgtDasLeseTorDemBuildGate() {
        #if DEBUG
        withDebug(nil) { #expect(TitleGroupingReadGate.isOpen == TitleGroupingReleaseGate.isOpen) }
        #else
        #expect(TitleGroupingReadGate.isOpen == TitleGroupingReleaseGate.isOpen)
        #endif
    }

    @Test func dieTestNahtGehtVorDemBuildGate() {
        TitleGroupingReadGate.$testOverride.withValue(true) { #expect(TitleGroupingReadGate.isOpen) }
        TitleGroupingReadGate.$testOverride.withValue(false) { #expect(!TitleGroupingReadGate.isOpen) }
    }

    @Test func derNutzerSchalterIstAbWerkAnUndNurLesbar() throws {
        let suite = "TitleGroupingUserSettingTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(TitleGroupingUserSetting.defaultValue)
        #expect(TitleGroupingUserSetting.isEnabled(in: defaults), "unbelegt heißt an")
        defaults.set(false, forKey: TitleGroupingUserSetting.key)
        #expect(!TitleGroupingUserSetting.isEnabled(in: defaults))
        defaults.set("kaputt", forKey: TitleGroupingUserSetting.key)
        #expect(TitleGroupingUserSetting.isEnabled(in: defaults), "fremd typisiert heißt Vorgabe")
    }

    #if DEBUG
    /// Jeder Ast der Rangfolge `Naht ?? Debug ?? Build` mit einem Fall, dessen Erwartung vom Build-Wert (und vom darunterliegenden
    /// Ast) abweicht: bei `false` wie bei `true` rot, wenn die Ordnung kippt.
    @Test func derDebugOeffnerOeffnetNurDasLeseTor() {
        let build = TitleGroupingReleaseGate.buildIsOpen
        withDebug(!build) {
            #expect(TitleGroupingReadGate.isOpen == !build, "Debug vor Build")
            #expect(TitleGroupingReleaseGate.isOpen == build, "Build-Gate bleibt beim Build-Wert, auch bei gesetztem Lese-Öffner")
        }
        withDebug(nil) { #expect(TitleGroupingReadGate.isOpen == build, "ungesetzt: Build-Wert") }
    }

    @Test func dieTestNahtGehtVorDebugUndBuildWert() {
        let build = TitleGroupingReleaseGate.buildIsOpen
        withDebug(build) {
            TitleGroupingReadGate.$testOverride.withValue(!build) { #expect(TitleGroupingReadGate.isOpen == !build) }
        }
    }

    @Test func derDebugOeffnerRangiertNachDerTestNahtUndKannAuchSchliessen() {
        withDebug(true) {
            TitleGroupingReadGate.$testOverride.withValue(false) { #expect(!TitleGroupingReadGate.isOpen) }
        }
        TitleGroupingReleaseGate.$testOverride.withValue(true) {
            withDebug(false) { #expect(!TitleGroupingReadGate.isOpen, "ein ausdrückliches Nein gilt") }
        }
    }

    /// Pflichttest (K9): Debug-Leseweg offen, Schreib-Tor ausdrücklich zu — der Trichter schreibt nichts, bei beiden Build-Werten.
    @Test func debugLesewegOffenReleaseGateZuDerTrichterSchreibtNichts() {
        let row = WatchProgress(streamID: "1", sourceID: UUID(), kind: .vod, positionSeconds: 10)
        let favorite = FavoriteChannel(channelStreamID: "1", sourceID: UUID(), kind: .vod)
        TitleGroupingReleaseGate.$testOverride.withValue(false) {
            withDebug(true) {
                #expect(TitleGroupingReadGate.isOpen)
                #expect(!SyncedTitleFields.fill(row, titleKey: "t:1", seasonNumber: 1, episodeNumber: 2, parentSeriesStreamID: "p"))
                #expect(!SyncedTitleFields.fill(favorite, titleKey: "t:1"))
            }
        }
        #expect(row.titleKey == nil && row.seasonNumber == nil && row.episodeNumber == nil && row.parentSeriesStreamID == nil)
        #expect(favorite.titleKey == nil)
    }

    /// Die Generation steigt bei jedem Wechsel des Debug-Werts (auch zu→auf) und bleibt sonst stehen.
    @Test func dieGenerationDesDebugOeffnersSteigtNurBeimUmschalten() {
        withDebug(true) {
            let start = TitleGroupingReadGate.generation
            #expect(TitleGroupingReadGate.generation == start, "ohne Wechsel bleibt sie stehen")
            TitleGroupingReadGate.setDebugOverride(false)
            let closed = TitleGroupingReadGate.generation
            #expect(closed > start)
            TitleGroupingReadGate.setDebugOverride(true)
            let reopened = TitleGroupingReadGate.generation
            #expect(reopened > closed, "zu→auf ist ein eigener Wechsel: derselbe Gate-Wert, andere Generation")
            TitleGroupingReadGate.setDebugOverride(nil)
            #expect(TitleGroupingReadGate.generation > reopened, "auch „nicht gesetzt“ ist ein Wert")
        }
    }

    /// Zweimal unmittelbar hintereinander umgeschaltet, **ohne Lesen dazwischen** — der Wert ist
    /// danach derselbe, die Generation nicht.
    @Test func zuUndAufOhneLesenDazwischenAendertDieGeneration() {
        withDebug(true) {
            let start = TitleGroupingReadGate.snapshot
            TitleGroupingReadGate.setDebugOverride(false)
            TitleGroupingReadGate.setDebugOverride(true)
            let after = TitleGroupingReadGate.snapshot
            #expect(after.isOpen == start.isOpen, "derselbe Torzustand")
            #expect(after.generation != start.generation, "aber eine andere Generation")
            #expect(after.generation >= start.generation + 2)
            #expect(TitleGroupingReadGate.snapshot == after, "ohne Wechsel bleibt der Snapshot stehen")
        }
    }

    /// Ein Startargument (`-debugTitleGroupingReadGate YES`) kommt als Text an, nicht als Wahrheitswert; der Öffner
    /// muss es trotzdem lesen (Sichtprüfung #805: das Tor blieb mit Startargument still zu).
    @Test func derDebugOeffnerLiestAuchTextwerteWieAusDemStartargument() {
        withDebug(nil) {
            let defaults = UserDefaults.standard
            defer { TitleGroupingReadGate.setDebugOverride(nil) }
            defaults.set("YES", forKey: TitleGroupingReadGate.debugKey)
            #expect(TitleGroupingReadGate.debugOverride == true)
            #expect(TitleGroupingReadGate.snapshot.isOpen)
            defaults.set("NO", forKey: TitleGroupingReadGate.debugKey)
            #expect(TitleGroupingReadGate.debugOverride == false)
            #expect(!TitleGroupingReadGate.snapshot.isOpen)
        }
    }
    #endif
}
