import Foundation
import Testing
@testable import IPTVPlayback

/// B-930 D1: Spurkennungen sind Text, „aus", „keine Spur bekannt" und „Spur noch nicht
/// erschienen" sind verschiedene Antworten — und die Spur mit dem Index 0 ist eine echte Spur.
@Suite("Spurwahl: Kennung als Text")
struct TrackSelectionTests {
    @Test("Spur 0 ist eine echte Spur, kein „keine Spur“")
    func spurNullIstEineSpur() {
        #expect(TrackSelection(playerIndex: 0, noneMeans: .unknown) == .track("0"))
        #expect(TrackSelection(playerIndex: 0, noneMeans: .off) == .track("0"))
        #expect(TrackSelection.track("0").trackID == "0")
        #expect(TrackSelection.track("0").playerIndex == 0)
    }

    @Test("Nur der Sonderwert −1 bedeutet „keine Spur“: bei Untertiteln „aus“, bei Ton „unbekannt“")
    func keineSpurHatZweiBedeutungen() {
        #expect(TrackSelection(playerIndex: -1, noneMeans: .off) == .off)
        #expect(TrackSelection(playerIndex: -1, noneMeans: .unknown) == .unknown)
        #expect(TrackSelection.off != TrackSelection.unknown)
    }

    /// Verhaltensneutralität: Bisher schloss nur −1 eine Spur aus der Liste aus. Ein
    /// anderer, auch negativer oder sehr großer Index ist eine wählbare Spur und muss beim Lesen,
    /// Anzeigen und Wiederherstellen dieselbe Kennung behalten — hin und zurück.
    @Test("Rundlauf: Indizes außerhalb des üblichen Bereichs bleiben eine Spur", arguments: [Int32(0), 1, 4711, -5, -2, Int32.max, Int32.min])
    func rundlaufAusserhalbDesUeblichenBereichs(_ index: Int32) {
        let selection = TrackSelection(playerIndex: index, noneMeans: .unknown)
        #expect(selection == .track(TrackSelection.trackID(forPlayerIndex: index)))
        #expect(selection.playerIndex == index)
        // Dieselbe Kennung wie in der Spurliste des Adapters: Die Anzeige erkennt die Wahl wieder.
        #expect(TrackSelection.trackID(forPlayerIndex: index) == String(index))
    }

    @Test("Die Rückwärtsrichtung: −1 bleibt „aus“, unbekannt setzt nichts")
    func sonderwertRundlauf() {
        #expect(TrackSelection.off.playerIndex == TrackSelection.noPlayerIndex)
        #expect(TrackSelection(playerIndex: TrackSelection.noPlayerIndex, noneMeans: .off).playerIndex == -1)
        #expect(TrackSelection(playerIndex: TrackSelection.noPlayerIndex, noneMeans: .unknown).playerIndex == nil)
    }

    @Test("Zurück an die Grenze: aus wird −1, unbekannt setzt nichts, eine nichtnumerische Kennung auch nicht")
    func zurueckAnDieGrenze() {
        #expect(TrackSelection.off.playerIndex == -1)
        #expect(TrackSelection.unknown.playerIndex == nil)
        #expect(TrackSelection.track("7").playerIndex == 7)
        #expect(TrackSelection.track("deu").playerIndex == nil)
    }

    @Test("Abgeschaltete Untertitel bleiben von einer noch nicht bekannten Tonspur unterscheidbar")
    func abgeschalteteUntertitelNichtMitUnbekanntemTonVerwechseln() {
        let untertitel = TrackSelection(playerIndex: -1, noneMeans: .off)
        let ton = TrackSelection(playerIndex: -1, noneMeans: .unknown)
        #expect(untertitel != ton)
        #expect(untertitel.trackID == nil)
        #expect(ton.trackID == nil)
    }

    @Test("Verspätet erscheinende Spur: Erst wartet die Wahl, dann greift sie mit der Kennung als Text")
    func verspaeteterSpurWirdGewartetUndDannGewaehlt() {
        // Spur ist noch nicht in der Liste: warten, nichts verbrauchen.
        #expect(
            PreferredAudioApplyPolicy.decide(rememberedName: "Deutsch", preference: .automatic, tracks: [])
                == .wait
        )
        // Sie erscheint — mit Kennung "0": eine echte Spur, die gewählt wird.
        #expect(
            PreferredAudioApplyPolicy.decide(
                rememberedName: "Deutsch", preference: .automatic,
                tracks: [MediaTrackChoice(id: "0", name: "Deutsch")]
            ) == .apply("0")
        )
    }
}
