import CoreGraphics
import Foundation
import Testing
@testable import IPTVDesignSystem

/// Wahl und Auflösung der Titelbild-Darstellung samt „Automatisch“ (B-898 R3b, Plan 3.1 und 7.1).
@Suite("ArtworkPresentation — Auswahlmatrix mit Automatisch (B-898 R3b)")
struct ArtworkPresentationChoiceTests {
    private typealias Context = ArtworkPresentation.Context

    private static func context(
        offers: Bool = true, defaults: Bool = true, shape: WindowShape = .tall
    ) -> Context {
        Context(offersAutomatic: offers, defaultsToAutomatic: defaults, windowShape: shape)
    }

    private func choice(_ raw: String?, _ context: Context, offered: Bool = true) -> ArtworkPresentationChoice {
        ArtworkPresentation.choice(raw: raw, context: context, offered: offered)
    }

    private func style(_ raw: String?, _ context: Context, offered: Bool = true) -> ArtworkPresentationStyle {
        ArtworkPresentation.style(raw: raw, context: context, offered: offered)
    }

    // MARK: Fensterform

    @Test(arguments: [
        (CGFloat(1180), CGFloat(820), WindowShape.wide),
        (820, 1180, .tall),
        (800, 800, .tall),
        (801, 800, .wide),
        (800, 801, .tall),
        (1180, 0, .tall),
        (0, 0, .tall),
        (-5, -5, .tall)
    ])
    func windowShapeFollowsWidthAgainstHeight(width: CGFloat, height: CGFloat, expected: WindowShape) {
        #expect(WindowShape(width: width, height: height) == expected)
    }

    // MARK: Matrix 3.1, Zeile für Zeile

    @Test func neverChosenWithAutomaticDefaultFollowsTheWindowShape() {
        for raw in [nil, "", "kino", "Automatic"] as [String?] {
            #expect(choice(raw, Self.context(shape: .wide)) == .automatic)
            #expect(style(raw, Self.context(shape: .wide)) == .backdrop)
            #expect(choice(raw, Self.context(shape: .tall)) == .automatic)
            #expect(style(raw, Self.context(shape: .tall)) == .poster)
        }
    }

    @Test func neverChosenWithoutAutomaticDefaultIsPoster() {
        for shape in [WindowShape.wide, .tall] {
            #expect(choice(nil, Self.context(defaults: false, shape: shape)) == .poster)
            #expect(style(nil, Self.context(defaults: false, shape: shape)) == .poster)
        }
    }

    @Test func neverChosenWithoutOfferIsPosterEvenIfTheDefaultIsSet() {
        for shape in [WindowShape.wide, .tall] {
            #expect(choice(nil, Self.context(offers: false, defaults: true, shape: shape)) == .poster)
            #expect(style(nil, Self.context(offers: false, defaults: true, shape: shape)) == .poster)
        }
    }

    @Test func storedPosterAndBackdropWinEverywhere() {
        for offers in [true, false] {
            for defaults in [true, false] {
                for shape in [WindowShape.wide, .tall] {
                    let context = Self.context(offers: offers, defaults: defaults, shape: shape)
                    #expect(choice("poster", context) == .poster)
                    #expect(style("poster", context) == .poster)
                    #expect(choice("backdrop", context) == .backdrop)
                    #expect(style("backdrop", context) == .backdrop)
                }
            }
        }
    }

    @Test func storedAutomaticFollowsTheWindowShapeWhereOffered() {
        for defaults in [true, false] {
            #expect(choice("automatic", Self.context(defaults: defaults, shape: .wide)) == .automatic)
            #expect(style("automatic", Self.context(defaults: defaults, shape: .wide)) == .backdrop)
            #expect(choice("automatic", Self.context(defaults: defaults, shape: .tall)) == .automatic)
            #expect(style("automatic", Self.context(defaults: defaults, shape: .tall)) == .poster)
        }
    }

    /// Backup oder Startargument auf einem Gerät ohne Angebot: zählt wie „nie gewählt“.
    @Test func storedAutomaticWithoutOfferCountsAsNeverChosen() {
        for shape in [WindowShape.wide, .tall] {
            let context = Self.context(offers: false, defaults: false, shape: shape)
            #expect(choice("automatic", context) == .poster)
            #expect(style("automatic", context) == .poster)
            // Gleich dem Rohwert `nil`: identische Antwort.
            #expect(choice("automatic", context) == choice(nil, context))
        }
    }

    @Test func releaseGateOffAlwaysYieldsBackdrop() {
        for raw in [nil, "poster", "backdrop", "automatic"] as [String?] {
            for shape in [WindowShape.wide, .tall] {
                #expect(style(raw, Self.context(shape: shape), offered: false) == .backdrop)
                #expect(choice(raw, Self.context(shape: shape), offered: false) == .backdrop)
            }
        }
    }

    // MARK: Einheit von Start und Detail

    /// Stehen beide Flächen auf „Automatisch“, ergibt dieselbe Fensterform denselben Stil (Fassung 2, Punkt 8):
    /// Es gibt nur diese eine Auswertung, und sie hängt weder an der Fläche noch am Schlüssel.
    @Test func startAndDetailResolveTheSameStyleForEveryCombination() {
        for raw in [nil, "automatic", "poster", "backdrop", "kino"] as [String?] {
            for offers in [true, false] {
                for defaults in [true, false] {
                    for shape in [WindowShape.wide, .tall] {
                        let context = Self.context(offers: offers, defaults: defaults, shape: shape)
                        let start = style(raw, context)
                        let detail = style(raw, context)
                        #expect(start == detail)
                    }
                }
            }
        }
    }

    // MARK: Migration und Rohwerte

    /// Beide Schlüssel sind unabhängig: „Start ausdrücklich `poster`, Detail unbelegt“ — das Detail folgt
    /// der Vorgabe, der Start bleibt Plakat, und die Auflösung schreibt nichts in die Defaults.
    @Test func stageAndDetailKeysAreResolvedIndependentlyAndNothingIsWritten() throws {
        let name = "ArtworkPresentationChoiceTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("poster", forKey: ArtworkPresentation.key)
        let context = Self.context(shape: .wide)

        let stage = style(defaults.string(forKey: ArtworkPresentation.Area.stage.key), context)
        let detail = style(defaults.string(forKey: ArtworkPresentation.Area.detail.key), context)

        #expect(stage == .poster)
        #expect(detail == .backdrop)
        // Nach dem Öffnen des Details bleibt der Schlüssel unbelegt.
        #expect(defaults.string(forKey: ArtworkPresentation.detailKey) == nil)
        #expect(defaults.string(forKey: ArtworkPresentation.key) == "poster")
    }

    @Test func rawValuesArePinned() {
        #expect(ArtworkPresentationChoice.automatic.rawValue == "automatic")
        #expect(ArtworkPresentationChoice.poster.rawValue == "poster")
        #expect(ArtworkPresentationChoice.backdrop.rawValue == "backdrop")
        // Die beiden alten Rohwerte bleiben unverändert.
        #expect(ArtworkPresentationChoice.poster.rawValue == ArtworkPresentationStyle.poster.rawValue)
        #expect(ArtworkPresentationChoice.backdrop.rawValue == ArtworkPresentationStyle.backdrop.rawValue)
        #expect(ArtworkPresentationChoice.allCases == [.automatic, .poster, .backdrop])
    }

    /// Ohne Einspeisung gilt das Verhalten vor R3b: kein Automatisch, Fenster hoch.
    @Test func fixedContextIsTheBehaviourBeforeR3b() {
        let fixed = ArtworkPresentation.Context.fixed
        #expect(!fixed.offersAutomatic)
        #expect(!fixed.defaultsToAutomatic)
        #expect(fixed.windowShape == .tall)
        #expect(style(nil, fixed) == .poster)
        #expect(style("poster", fixed) == .poster)
        #expect(style("backdrop", fixed) == .backdrop)
        // Ein gespeichertes „automatic“ und ein ungültiger Wert zählen wie „nie gewählt“.
        #expect(style("automatic", fixed) == .poster)
        #expect(style("kino", fixed) == .poster)
        #expect(style(nil, fixed, offered: false) == .backdrop)
    }

    // MARK: Geräteklasse (Nutzerentscheid 2026-11-24)

    /// iPad: angeboten und Vorgabe. Duo: angeboten, Vorgabe bleibt „Plakat“. Normales iPhone: nicht angeboten.
    @Test func theDeviceClassDecidesTheOfferAndTheDefault() {
        let pad = Context.forDevice(isPad: true, isDuo: false, windowShape: .wide)
        #expect(pad.offersAutomatic && pad.defaultsToAutomatic && pad.windowShape == .wide)

        let duo = Context.forDevice(isPad: false, isDuo: true, windowShape: .tall)
        #expect(duo.offersAutomatic && !duo.defaultsToAutomatic)
        #expect(choice(nil, duo) == .poster)
        #expect(choice("automatic", duo) == .automatic)

        let phone = Context.forDevice(isPad: false, isDuo: false, windowShape: .wide)
        #expect(!phone.offersAutomatic && !phone.defaultsToAutomatic)
        #expect(choice("automatic", phone) == .poster)
        #expect(ArtworkPresentation.automaticIsDefaultOnPad)
    }

    /// Ein iPad-Nutzer ohne eigene Wahl bekommt die Fensterform; mit gespeicherter Wahl bleibt es bei ihr.
    @Test func aPadWithoutAChoiceFollowsTheShapeAndAStoredChoiceIsKept() {
        let wide = Context.forDevice(isPad: true, isDuo: false, windowShape: .wide)
        #expect(style(nil, wide) == .backdrop)
        #expect(style("poster", wide) == .poster)
        #expect(style("backdrop", Context.forDevice(isPad: true, isDuo: false, windowShape: .tall)) == .backdrop)
    }
}
