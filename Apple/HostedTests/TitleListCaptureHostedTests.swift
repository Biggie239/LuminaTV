import Foundation
import SwiftData
import Testing
import IPTVMetadata
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-908 P6-2 (Plan §30.d TC1): Erfassung und Marke der Titel-Listen. Die Marke von jetzt entsteht über denselben
/// Schlüsselbauer wie die des Suchlaufs; ein Abruffehler ist `nil`, nie eine leere Menge.
@MainActor
@Suite struct TitleListCaptureHostedTests {
    private struct ReadFailure: Error {}

    private func model() -> ParentalControlModel {
        ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false)
    }

    /// TC1: Abruffehler ergibt `nil`; ein gelesener Stand ist genau die Menge des gemeinsamen Bauers.
    @Test func tc1FreshMarkIsNilOnAReadFailureAndTheBuilderSetOtherwise() throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let (source, other) = (UUID(), UUID())
        container.mainContext.insert(HiddenGroup(sourceID: source, kind: .vod, groupTitle: "Frei"))
        container.mainContext.insert(HiddenGroup(sourceID: source, kind: .series, groupTitle: nil))
        container.mainContext.insert(HiddenGroup(sourceID: other, kind: .vod, groupTitle: "Fremd"))
        try container.mainContext.save()

        #expect(TitleListHiddenMark.fresh(sourceID: source, in: container.mainContext, read: { _, _ in throw ReadFailure() }) == nil)
        let fresh = try #require(TitleListHiddenMark.fresh(sourceID: source, in: container.mainContext))
        #expect(fresh == (try TitleListHiddenMark.read(in: container.mainContext, sourceIDs: [source])))
        #expect(fresh == [
            HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: "Frei"),
            HiddenGroupKey(sourceID: source, kind: .series, groupTitle: nil)
        ], "alle Arten, roh, nur die eigene Quelle")
        #expect(TitleListHiddenMark.fresh(sourceID: UUID(), in: container.mainContext) == [], "gelesen und leer ist nicht nil")
    }

    /// Der Auslöser ist ohne Betriebsart `nil`; mit Betriebsart ändert ihn jeder Katalogwechsel (auch ohne PIN) und jede
    /// neue Tor-Generation. Die Erfassung trägt dieselben Zähler.
    @Test func theTriggerIsNilWithoutAModeAndChangesWithEveryCatalogChange() {
        let parental = model()
        let source = UUID()
        let on = TitleListMode(isGrouping: true, gate: .init(isOpen: true, generation: 0))
        let off = TitleListMode(isGrouping: false, gate: .init(isOpen: false, generation: 0))
        #expect(TitleListTrigger.current(sourceID: source, parentalControl: parental, mode: off) == nil)
        let first = TitleListTrigger.current(sourceID: source, parentalControl: parental, mode: on)
        #expect(first != nil)
        let capture = TitleListCapture.fresh(sourceID: source, parentalControl: parental, mode: on)
        #expect(capture == TitleListCapture.fresh(sourceID: source, parentalControl: parental, mode: on), "ohne Änderung gleich")

        parental.noteCatalogChanged()
        #expect(TitleListTrigger.current(sourceID: source, parentalControl: parental, mode: on) != first, "Katalogzähler")
        #expect(TitleListCapture.fresh(sourceID: source, parentalControl: parental, mode: on) != capture)
        let second = TitleListTrigger.current(sourceID: source, parentalControl: parental, mode: on)
        DetailCatalogGeneration.shared.bump(sourceID: source)
        #expect(TitleListTrigger.current(sourceID: source, parentalControl: parental, mode: on) != second, "Katalog-Generation")
        let reopened = TitleListMode(isGrouping: true, gate: .init(isOpen: true, generation: 1))
        #expect(TitleListTrigger.current(sourceID: source, parentalControl: parental, mode: reopened)
            != TitleListTrigger.current(sourceID: source, parentalControl: parental, mode: on), "Tor-Generation")
    }

    /// Auslöser = Erfassung: Jede Größe, deren Änderung die Erfassung ändert, ändert auch den Auslöser (sonst würde ein
    /// verworfener Lauf nie wiederholt). Bestandteile: Betriebsart/Tor-Generation, Sperrzähler, Katalogzähler,
    /// Katalog-Generation. Der Sperrzähler steigt hier ohne Sperrwechsel (falscher PIN-Versuch).
    @Test func theTriggerCarriesEveryComponentOfTheCapture() async throws {
        let parental = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true
        )
        _ = await parental.setUpPINForVersionTests("1234")
        parental.relock()
        let source = UUID()
        let on = TitleListMode(isGrouping: true, gate: .init(isOpen: true, generation: 0))
        let trigger = TitleListTrigger.current(sourceID: source, parentalControl: parental, mode: on)
        let capture = TitleListCapture.fresh(sourceID: source, parentalControl: parental, mode: on)
        let epoch = parental.lockEpoch
        _ = await parental.verify(try #require(ParentalPIN("9999")))
        #expect(parental.lockEpoch == epoch, "Voraussetzung: kein Sperrwechsel")
        #expect(TitleListCapture.fresh(sourceID: source, parentalControl: parental, mode: on) != capture, "Voraussetzung")
        #expect(TitleListTrigger.current(sourceID: source, parentalControl: parental, mode: on) != trigger, "Sperrzähler")
    }
}
