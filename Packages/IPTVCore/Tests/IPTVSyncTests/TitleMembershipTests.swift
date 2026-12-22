import Testing
@testable import IPTVSync

/// B-908 P3: Die Zurechnungsregel (§19 K1/K3/K4) als reine Funktion.
@Suite struct TitleMembershipTests {
    @Test func gesetzteKennungWirdNieUeberschriebenUndZaehltNurBeiPassendemAnker() {
        #expect(TitleMembership.titleKey(rowKey: "t:1", anchor: .present(key: "t:1", free: true), enforcing: false) == "t:1")
        #expect(TitleMembership.titleKey(rowKey: "t:1", anchor: .present(key: "t:2", free: true), enforcing: false) == nil)
        #expect(TitleMembership.titleKey(rowKey: "t:1", anchor: .present(key: nil, free: true), enforcing: false) == nil)
    }

    @Test func fehlenderAnkerBehaeltDieGesetzteKennungNurOhneSperre() {
        #expect(TitleMembership.titleKey(rowKey: "t:1", anchor: .gone, enforcing: false) == "t:1")
        #expect(TitleMembership.titleKey(rowKey: "t:1", anchor: .gone, enforcing: true) == nil)
        #expect(TitleMembership.titleKey(rowKey: nil, anchor: .gone, enforcing: false) == nil)
    }

    @Test func leereKennungGehoertUeberBestaetigtenAnkerZuDessenKennung() {
        #expect(TitleMembership.titleKey(rowKey: nil, anchor: .present(key: "t:9", free: true), enforcing: false) == "t:9")
        #expect(TitleMembership.titleKey(rowKey: "", anchor: .present(key: "t:9", free: true), enforcing: false) == "t:9")
        #expect(TitleMembership.titleKey(rowKey: nil, anchor: .present(key: nil, free: true), enforcing: false) == nil)
    }

    @Test func untergreifenderSperreZaehltNurEinFreierAnker() {
        #expect(TitleMembership.titleKey(rowKey: "t:1", anchor: .present(key: "t:1", free: false), enforcing: true) == nil)
        #expect(TitleMembership.titleKey(rowKey: "t:1", anchor: .present(key: "t:1", free: true), enforcing: true) == "t:1")
        #expect(!TitleMembership.isVisible(anchor: .gone, enforcing: true))
        #expect(TitleMembership.isVisible(anchor: .gone, enforcing: false))
        #expect(TitleMembership.isVisible(anchor: .present(key: nil, free: true), enforcing: true))
    }
}
