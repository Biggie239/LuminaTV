import Foundation
import Testing
import IPTVModels
@testable import IPTVPlayback

/// B-811: gemerkte Serien-Tonspur finden und speichern.
@Suite struct SeriesAudioTrackMemoryTests {

    @Test func schluesselBrauchtQuelleUndTitel() {
        #expect(SeriesAudioTrackMemory.key(sourceID: nil, seriesTitle: "Serie") == nil)
        #expect(SeriesAudioTrackMemory.key(sourceID: UUID(), seriesTitle: nil) == nil)
        #expect(SeriesAudioTrackMemory.key(sourceID: UUID(), seriesTitle: "  ") == nil)
        let id = UUID()
        #expect(SeriesAudioTrackMemory.key(sourceID: id, seriesTitle: "Northern Lights")
            == "\(id.uuidString)|Northern Lights")
    }

    @Test func merktUndLiestSpurename() {
        let key = "b811-test-\(UUID().uuidString)|Demo"
        SeriesAudioTrackMemory.remember(seriesKey: key, trackName: "  Deutsch  ")
        #expect(SeriesAudioTrackMemory.rememberedName(for: key) == "Deutsch")
    }

    @Test func leererNameWirdIgnoriert() {
        let key = "b811-test-\(UUID().uuidString)|Leer"
        SeriesAudioTrackMemory.remember(seriesKey: key, trackName: "   ")
        #expect(SeriesAudioTrackMemory.rememberedName(for: key) == nil)
    }

    @Test func findetExaktenSpurennamen() {
        let tracks = [
            MediaTrackChoice(id: "0", name: "English"),
            MediaTrackChoice(id: "1", name: "Deutsch"),
        ]
        #expect(SeriesAudioTrackMemory.matchingTrack(named: "deutsch", among: tracks)?.id == "1")
    }

    @Test func findetLangenNamenAlsTeilstring() {
        let tracks = [MediaTrackChoice(id: "3", name: "Audio - Deutsche Fassung")]
        #expect(SeriesAudioTrackMemory.matchingTrack(named: "Deutsche Fassung", among: tracks)?.id == "3")
    }

    @Test func kurzerHaystackTrifftNichtLangenNeedle() {
        // „German".contains("man") wäre true — deshalb nur hay.contains(needle) (PR #529).
        let tracks = [MediaTrackChoice(id: "1", name: "Man")]
        #expect(SeriesAudioTrackMemory.matchingTrack(named: "German", among: tracks) == nil)
    }

    @Test func fehlenderNameLiefertNil() {
        let tracks = [MediaTrackChoice(id: "0", name: "English")]
        #expect(SeriesAudioTrackMemory.matchingTrack(named: "Deutsch", among: tracks) == nil)
    }
}
