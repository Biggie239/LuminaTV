import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-908 P6-1, Plan §30.d TL1 und TL2: die reinen Bausteine der Titel-Listen.
struct TitleListIdentityTests {
    private let source = UUID()

    private func identity(_ key: String, kind: ChannelKind = .vod, source: UUID? = nil) -> TitleListIdentity? {
        TitleListIdentity(sourceID: source ?? self.source, kind: kind, titleKey: key)
    }

    // MARK: - Identität

    @Test func eineLeereKennungBildetKeineIdentitaet() {
        #expect(identity("") == nil)
        #expect(identity("a") != nil)
    }

    // MARK: - TL1

    /// TL1: erster je Identität, `nil` bleibt, Reihenfolge erhalten. Rot, wenn `nil` als Schlüssel zählt:
    /// Dann bliebe von drei Karten ohne Identität nur die erste.
    @Test func tl1KeptIndicesErsterJeIdentitaetNilBleibtReihenfolgeBleibt() {
        let list: [TitleListIdentity?] = [identity("a"), nil, identity("b"), identity("a"), nil, identity("b"), nil]
        #expect(TitleListBundling.keptIndices(of: list) == [0, 1, 2, 4, 6])
    }

    @Test func tl1VerschiedeneArtOderQuelleSindVerschiedeneIdentitaeten() {
        let list: [TitleListIdentity?] = [
            identity("a"), identity("a", kind: .series), identity("a", source: UUID()), identity("a")
        ]
        #expect(TitleListBundling.keptIndices(of: list) == [0, 1, 2])
    }

    @Test func tl1LeereEingabeBleibtLeer() {
        #expect(TitleListBundling.keptIndices(of: []).isEmpty)
    }

    // MARK: - TL2

    private func defaults(userSwitch: Bool?) throws -> UserDefaults {
        let name = "TitleListModeTests-\(UUID().uuidString)"
        let suite = try #require(UserDefaults(suiteName: name))
        suite.removePersistentDomain(forName: name)
        if let userSwitch { suite.set(userSwitch, forKey: TitleGroupingUserSetting.key) }
        return suite
    }

    /// TL2: Tor und Schalter aus **einer** Lesung. Rot, wenn nur das Tor gelesen wird: Dann wäre die Betriebsart
    /// bei ausgeschaltetem Nutzerschalter an.
    @Test func tl2BetriebsartVerlangtTorUndNutzerschalter() throws {
        let userOn = try defaults(userSwitch: true)
        let userOff = try defaults(userSwitch: false)
        let userUnset = try defaults(userSwitch: nil)
        TitleGroupingReadGate.$testOverride.withValue(true) {
            #expect(TitleListMode.current(defaults: userOn).isGrouping)
            #expect(!TitleListMode.current(defaults: userOff).isGrouping, "Schalter aus heißt Basis")
            #expect(TitleListMode.current(defaults: userUnset).isGrouping, "unbelegt heißt an")
        }
        TitleGroupingReadGate.$testOverride.withValue(false) {
            #expect(!TitleListMode.current(defaults: userOn).isGrouping, "Tor zu heißt Basis")
        }
    }

    @Test func tl2DieBetriebsartTraegtDenTorzustandDerselbenLesung() throws {
        let userOn = try defaults(userSwitch: true)
        TitleGroupingReadGate.$testOverride.withValue(true) {
            let mode = TitleListMode.current(defaults: userOn)
            #expect(mode.gate == TitleGroupingReadGate.snapshot)
            #expect(mode.gate.isOpen)
        }
        TitleGroupingReadGate.$testOverride.withValue(false) {
            #expect(!TitleListMode.current(defaults: userOn).gate.isOpen)
        }
    }
}
