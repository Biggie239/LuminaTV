import Foundation
import Testing
@testable import IPTVSync

/// B-905 PR 2, Plan §4.4: die Tabelle des eigenen Bestands einer Playlist als reine Funktion,
/// vollständig je Zeile, dazu die Räumregeln R1 und R2 samt Stellvertreter-Ausschluss.
@Suite struct EPGStorePolicyTests {
    typealias Policy = EPGStorePolicy

    struct Row: Sendable, CustomTestStringConvertible {
        let label: String
        let facts: Policy.Facts
        let read: Bool
        let importWrite: Policy.ImportWrite
        let clear: Policy.ClearRule?
        var testDescription: String { label }
    }

    private static func facts(
        _ provider: Policy.ProviderSwitch, _ adoption: Policy.Adoption,
        marker: Bool = false, custom: Bool = false
    ) -> Policy.Facts {
        Policy.Facts(provider: provider, adoption: adoption, ownStoreHasMarker: marker, ownDataIsCustom: custom)
    }

    /// Jede Zustandsart von E, wie „beliebig" in der Tabelle sie meint.
    private static let everyAdoption: [(String, Policy.Adoption)] = [
        ("nicht übernommen", .notAdopted),
        ("E gelöscht", .deleted),
        ("E aus", .disabled),
        ("E an, nicht wirksam", .enabled(effective: false, hasOwnMarker: false)),
        ("E an, wirksam, ohne Marker", .enabled(effective: true, hasOwnMarker: false)),
        ("E an, nicht wirksam, mit Marker", .enabled(effective: false, hasOwnMarker: true)),
        ("E an, Ersatz sichtbar", .enabled(effective: true, hasOwnMarker: true))
    ]

    static let rows: [Row] = {
        var rows: [Row] = [
            // Vorgabe
            Row(label: "Vorgabe · nicht übernommen", facts: facts(.unset, .notAdopted),
                read: true, importWrite: .legacyPath, clear: nil),
            Row(label: "Vorgabe · E gelöscht · Anbieterdaten", facts: facts(.unset, .deleted, marker: true),
                read: true, importWrite: .providerFeeds, clear: nil),
            Row(label: "Vorgabe · E gelöscht · custom", facts: facts(.unset, .deleted, marker: true, custom: true),
                read: true, importWrite: .providerFeeds, clear: .r1),
            Row(label: "Vorgabe · E aus", facts: facts(.unset, .disabled, marker: true, custom: true),
                read: false, importWrite: .nothing, clear: nil),
            Row(label: "Vorgabe · E an, nicht wirksam", facts: facts(.unset, .enabled(effective: false, hasOwnMarker: false)),
                read: true, importWrite: .nothing, clear: nil),
            Row(label: "Vorgabe · E an, wirksam, ohne Marker",
                facts: facts(.unset, .enabled(effective: true, hasOwnMarker: false), marker: true),
                read: true, importWrite: .nothing, clear: nil),
            Row(label: "Vorgabe · E an, nicht wirksam, mit Marker",
                facts: facts(.unset, .enabled(effective: false, hasOwnMarker: true)),
                read: true, importWrite: .nothing, clear: nil),
            Row(label: "Vorgabe · E an, Ersatz sichtbar",
                facts: facts(.unset, .enabled(effective: true, hasOwnMarker: true), marker: true, custom: true),
                read: false, importWrite: .nothing, clear: .r2)
        ]
        for (name, adoption) in everyAdoption {
            // Ausdrücklich an: lesen; Anbieter-Feeds (nicht übernommen: Altweg); nur R1.
            rows.append(Row(
                label: "an · \(name)", facts: facts(.explicitOn, adoption, marker: true),
                read: true, importWrite: adoption == .notAdopted ? .legacyPath : .providerFeeds, clear: nil
            ))
            rows.append(Row(
                label: "an · \(name) · custom", facts: facts(.explicitOn, adoption, marker: true, custom: true),
                read: true, importWrite: adoption == .notAdopted ? .legacyPath : .providerFeeds,
                clear: adoption == .deleted ? .r1 : nil
            ))
            // Ausdrücklich aus: nicht lesen, nichts schreiben, R2 — außer als Stellvertreter.
            rows.append(Row(
                label: "aus · \(name)", facts: facts(.explicitOff, adoption),
                read: false, importWrite: .nothing, clear: .r2
            ))
        }
        return rows
    }()

    @Test(arguments: rows)
    func theTableHoldsRowByRow(_ row: Row) {
        let decision = Policy.decide(row.facts)
        #expect(decision.read == row.read)
        #expect(decision.importWrite == row.importWrite)
        #expect(decision.clear == row.clear)
    }

    /// Ohne Änderungszeilen — der heutige Zustand jedes Nutzers — gilt der Altweg wie heute.
    @Test func withoutRowsEverythingStaysTheLegacyPath() {
        let decision = Policy.decide(.untouched)
        #expect(decision == Policy.Decision(read: true, importWrite: .legacyPath, clear: nil))
        #expect(Policy.providerIsEffectivelyOn(.untouched))
    }

    // MARK: - R1

    @Test func r1NeedsADeletedAdoptionAndCustomData() {
        #expect(Policy.r1Applies(Self.facts(.unset, .deleted, marker: true, custom: true)))
        #expect(!Policy.r1Applies(Self.facts(.unset, .deleted, marker: true, custom: false)),
                "Anbieterdaten bleiben lesbar (C7)")
        #expect(!Policy.r1Applies(Self.facts(.unset, .notAdopted, marker: true, custom: true)),
                "ohne Übernahme kein R1")
        #expect(!Policy.r1Applies(Self.facts(.unset, .disabled, marker: true, custom: true)),
                "Abschalten räumt nicht (C6)")
    }

    // MARK: - R2 und Stellvertreter

    @Test func r2NeedsTheProviderOffAndEitherAnExplicitOffOrAVisibleReplacement() {
        #expect(Policy.r2Applies(Self.facts(.explicitOff, .notAdopted)))
        #expect(Policy.r2Applies(Self.facts(.unset, .enabled(effective: true, hasOwnMarker: true))))
        #expect(!Policy.r2Applies(Self.facts(.unset, .enabled(effective: true, hasOwnMarker: false))),
                "Ersatz nicht sichtbar: Bestandsschutz (C4)")
        #expect(!Policy.r2Applies(Self.facts(.unset, .disabled)), "Abschalten räumt nicht")
        #expect(!Policy.r2Applies(Self.facts(.explicitOn, .enabled(effective: true, hasOwnMarker: true))),
                "Anbieter wirksam an")
    }

    @Test func r2NeverClearsAStoreThatServesAsProxyForOtherPlaylists() {
        let proxy = Self.facts(.explicitOff, .enabled(effective: true, hasOwnMarker: false), marker: true, custom: true)
        #expect(Policy.servesAsProxy(proxy))
        #expect(!Policy.r2Applies(proxy), "C10: Stellvertreter wird nicht geräumt")
        #expect(Policy.decide(proxy).clear == nil)

        // Jede einzelne Bedingung des Stellvertreters ist nötig.
        #expect(Policy.r2Applies(Self.facts(.explicitOff, .enabled(effective: true, hasOwnMarker: false), marker: true)),
                "ohne custom kein Stellvertreter")
        #expect(Policy.r2Applies(Self.facts(.explicitOff, .enabled(effective: true, hasOwnMarker: false), custom: true)),
                "ohne eigenen Marker kein Stellvertreter")
        #expect(Policy.r2Applies(Self.facts(.explicitOff, .enabled(effective: false, hasOwnMarker: false), marker: true, custom: true)),
                "nicht wirksam: kein Stellvertreter")
        #expect(Policy.r2Applies(Self.facts(.explicitOff, .enabled(effective: true, hasOwnMarker: true), marker: true, custom: true)),
                "E hat eigenen Marker: kein Stellvertreter")
    }

    @Test func theDefaultProviderSwitchFollowsTheAdoption() {
        #expect(Policy.providerIsEffectivelyOn(Self.facts(.unset, .notAdopted)))
        #expect(Policy.providerIsEffectivelyOn(Self.facts(.unset, .deleted)))
        #expect(!Policy.providerIsEffectivelyOn(Self.facts(.unset, .disabled)))
        #expect(!Policy.providerIsEffectivelyOn(Self.facts(.unset, .enabled(effective: false, hasOwnMarker: false))))
        #expect(Policy.providerIsEffectivelyOn(Self.facts(.explicitOn, .disabled)))
        #expect(!Policy.providerIsEffectivelyOn(Self.facts(.explicitOff, .notAdopted)))
    }
}
