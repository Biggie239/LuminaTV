import Testing
import IPTVModels
@testable import IPTVPlayback

/// B-811 / PR #529: Reihenfolge Erinnerung → B-810 und Warten bei leerer Liste.
@Suite struct PreferredAudioApplyPolicyTests {

    @Test func vorgabeOhneErinnerungIstSofortErledigt() {
        #expect(
            PreferredAudioApplyPolicy.decide(
                rememberedName: nil,
                preference: .automatic,
                tracks: []
            ) == .doneWithoutChange
        )
    }

    @Test func erinnerungWartetBeiLeererListe() {
        #expect(
            PreferredAudioApplyPolicy.decide(
                rememberedName: "Deutsch",
                preference: .automatic,
                tracks: []
            ) == .wait
        )
    }

    @Test func erinnerungsFehltrefferFaelltAufSprachvorgabe() {
        // Gemerkter Name fehlt in der Liste → B-810 darf greifen (nicht ewig warten).
        let tracks = [MediaTrackChoice(id: "0", name: "English")]
        #expect(
            PreferredAudioApplyPolicy.decide(
                rememberedName: "Deutsch",
                preference: .en,
                tracks: tracks
            ) == .apply("0")
        )
    }

    @Test func erinnerungsFehltrefferOhnePassendeVorgabeWartet() {
        let tracks = [MediaTrackChoice(id: "0", name: "English")]
        #expect(
            PreferredAudioApplyPolicy.decide(
                rememberedName: "Deutsch",
                preference: .de,
                tracks: tracks
            ) == .wait
        )
    }

    @Test func erinnerungGewinntVorGlobalerVorgabe() {
        let tracks = [
            MediaTrackChoice(id: "0", name: "English"),
            MediaTrackChoice(id: "1", name: "Deutsch"),
        ]
        #expect(
            PreferredAudioApplyPolicy.decide(
                rememberedName: "Deutsch",
                preference: .en,
                tracks: tracks
            ) == .apply("1")
        )
    }

    @Test func ohneErinnerungGreiftSprachvorgabe() {
        let tracks = [
            MediaTrackChoice(id: "0", name: "English"),
            MediaTrackChoice(id: "1", name: "Deutsch"),
        ]
        #expect(
            PreferredAudioApplyPolicy.decide(
                rememberedName: nil,
                preference: .de,
                tracks: tracks
            ) == .apply("1")
        )
    }
}
