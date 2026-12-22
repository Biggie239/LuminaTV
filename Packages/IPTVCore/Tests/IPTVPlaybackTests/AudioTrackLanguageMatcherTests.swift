import Testing
import IPTVModels
@testable import IPTVPlayback

/// B-810: Spurennamen den bevorzugten Sprachcodes zuordnen — ohne echten Player.
@Suite struct AudioTrackLanguageMatcherTests {

    @Test func vorgabeAendertNichts() {
        let tracks = [MediaTrackChoice(id: "1", name: "Deutsch")]
        #expect(AudioTrackLanguageMatcher.preferredTrack(among: tracks, language: .automatic) == nil)
    }

    @Test func leereListeLiefertNil() {
        #expect(AudioTrackLanguageMatcher.preferredTrack(among: [], language: .de) == nil)
    }

    @Test func erkenntDeutschVarianten() {
        let names = ["Deutsch", "ger", "[DE]", "German", "Audio - Deutsche Fassung", "deu", "(deu)"]
        for name in names {
            let tracks = [
                MediaTrackChoice(id: "0", name: "English"),
                MediaTrackChoice(id: "1", name: name),
            ]
            let match = AudioTrackLanguageMatcher.preferredTrack(among: tracks, language: .de)
            #expect(match?.id == "1", "erwarte Treffer für \(name)")
        }
    }

    @Test func erkenntEnglischVarianten() {
        let tracks = [
            MediaTrackChoice(id: "0", name: "Französisch"),
            MediaTrackChoice(id: "2", name: "Track 1 (eng)"),
        ]
        #expect(AudioTrackLanguageMatcher.preferredTrack(among: tracks, language: .en)?.id == "2")
    }

    @Test func fehlendeSpracheLaesstNil() {
        let tracks = [
            MediaTrackChoice(id: "0", name: "Track 1"),
            MediaTrackChoice(id: "1", name: "Commentary"),
        ]
        #expect(AudioTrackLanguageMatcher.preferredTrack(among: tracks, language: .de) == nil)
    }

    @Test func nimmtDieErstePassendeSpur() {
        let tracks = [
            MediaTrackChoice(id: "3", name: "Deutsch"),
            MediaTrackChoice(id: "7", name: "German Stereo"),
        ]
        #expect(AudioTrackLanguageMatcher.preferredTrack(among: tracks, language: .de)?.id == "3")
    }

    @Test func kurzesAliasTrifftKeinZufaelligesWort() {
        // „de" darf nicht in „media" oder „codec" stecken.
        let tracks = [MediaTrackChoice(id: "1", name: "media codec")]
        #expect(AudioTrackLanguageMatcher.preferredTrack(among: tracks, language: .de) == nil)
    }

    @Test func kurzerCodeTrifftKeinFremdsprachigesFunktionswort() {
        // Französisches „de" / niederländisches „en" dürfen keine Spur fälschlich wählen (PR #528).
        #expect(
            AudioTrackLanguageMatcher.preferredTrack(
                among: [MediaTrackChoice(id: "1", name: "Piste de cinéma")],
                language: .de
            ) == nil
        )
        #expect(
            AudioTrackLanguageMatcher.preferredTrack(
                among: [MediaTrackChoice(id: "2", name: "Stereo en Surround")],
                language: .en
            ) == nil
        )
    }

    @Test func gebundeneKurzcodesTreffen() {
        #expect(
            AudioTrackLanguageMatcher.preferredTrack(
                among: [MediaTrackChoice(id: "4", name: "|DE|")],
                language: .de
            )?.id == "4"
        )
        #expect(
            AudioTrackLanguageMatcher.preferredTrack(
                among: [MediaTrackChoice(id: "5", name: "Audio[DE]")],
                language: .de
            )?.id == "5"
        )
    }

    @Test func fehltrefferVerzehrtDieVorgabeNicht() {
        #expect(
            AudioTrackLanguageMatcher.shouldMarkPreferredAudioApplied(
                preference: .de,
                matchFound: false
            ) == false
        )
        #expect(
            AudioTrackLanguageMatcher.shouldMarkPreferredAudioApplied(
                preference: .de,
                matchFound: true
            ) == true
        )
        #expect(
            AudioTrackLanguageMatcher.shouldMarkPreferredAudioApplied(
                preference: .automatic,
                matchFound: false
            ) == true
        )
    }
}
