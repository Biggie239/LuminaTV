#if DEBUG
import Testing
@testable import IPTVDesignSystem

@Suite("ArtworkPresentationPreview — DEBUG-Startargument (B-882 PR 2)")
struct ArtworkPresentationPreviewTests {
    private let arg = ArtworkPresentationPreview.argument

    @Test func parsesTheThreeValidValues() {
        #expect(ArtworkPresentationPreview.request(in: ["app", arg, "on"])
            == .init(style: nil))
        #expect(ArtworkPresentationPreview.request(in: ["app", arg, "poster"])
            == .init(style: .poster))
        #expect(ArtworkPresentationPreview.request(in: ["app", arg, "backdrop"])
            == .init(style: .backdrop))
    }

    @Test func ignoresEverythingElse() {
        #expect(ArtworkPresentationPreview.request(in: []) == nil)
        #expect(ArtworkPresentationPreview.request(in: ["app"]) == nil)
        // Wert fehlt
        #expect(ArtworkPresentationPreview.request(in: ["app", arg]) == nil)
        // Tippfehler, Großschreibung, Leerwert, fremder Wert
        for bad in ["Poster", "POSTER", "posters", "", " poster", "yes", "1", "true"] {
            #expect(ArtworkPresentationPreview.request(in: ["app", arg, bad]) == nil)
        }
        // Wert steht nicht direkt hinter dem Argument
        #expect(ArtworkPresentationPreview.request(in: [arg, "-x", "poster"]) == nil)
        // Ähnlicher Name
        #expect(ArtworkPresentationPreview.request(in: ["ArtworkPresentationPreview", "poster"]) == nil)
        #expect(ArtworkPresentationPreview.request(in: ["-artworkPresentationPreview", "poster"]) == nil)
    }

    @Test func sessionWithoutArgumentFollowsTheBuildGate() {
        // Der Testprozess läuft ohne das Argument: Es gilt allein der Build-Schalter (seit PR 6 an),
        // und die gespeicherte Wahl wirkt unverändert.
        #expect(ArtworkPresentationPreview.sessionRequest == nil)
        #expect(ArtworkPresentation.isOffered == ArtworkPresentation.isOfferedInThisBuild)
        for style in ArtworkPresentationStyle.allCases {
            #expect(ArtworkPresentation.style(raw: style.rawValue, context: .fixed) == style)
        }
    }
}
#endif
