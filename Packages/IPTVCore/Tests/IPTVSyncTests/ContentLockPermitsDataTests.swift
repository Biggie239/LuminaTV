import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-876 PR 7: Veröffentlichte Listendaten gelten nur für den Sperrstand, unter dem sie
/// gelesen wurden. Das ist die Regel hinter der **synchronen** neutralen Fläche beim Wieder-Sperren:
/// Die Ansichten fragen sie im `body`, also vor jedem `await` des Neuladens.
struct ContentLockPermitsDataTests {
    private let list = ContentLockList(lockedGroups: [
        HiddenGroupKey(sourceID: UUID(), kind: .vod, groupTitle: "Privat")
    ])!

    private var openScope: ContentLockScope { ContentLockScope(snapshot: .unlocked, marking: list) }
    private var lockedScope: ContentLockScope { ContentLockScope(snapshot: .enforced(list)) }

    @Test func relockingHidesDataBuiltWhileOpen() {
        // Daten aus der offenen Sitzung (mit Namen Gesperrter) dürfen unter dem gesperrten Stand nie stehen.
        #expect(!lockedScope.permitsData(builtFor: openScope))
        #expect(!lockedScope.permitsData(builtFor: ContentLockScope.off))
        #expect(!lockedScope.permitsData(builtFor: nil), "Nichts gelesen: auch nichts zeigen")
    }

    @Test func dataBuiltForTheSameLockedStateIsShown() {
        #expect(lockedScope.permitsData(builtFor: lockedScope))
    }

    @Test func aChangedListInTheLockedStateInvalidatesOldData() {
        let stricter = ContentLockList(lockedGroups: [
            HiddenGroupKey(sourceID: UUID(), kind: .vod, groupTitle: "Mehr")
        ])!
        #expect(!ContentLockScope(snapshot: .enforced(stricter)).permitsData(builtFor: lockedScope))
    }

    @Test func everythingLockedOnlyAcceptsDataBuiltForIt() {
        let everything = ContentLockScope(snapshot: .lockEverything)
        #expect(everything.permitsData(builtFor: everything))
        #expect(!everything.permitsData(builtFor: lockedScope))
        #expect(!everything.permitsData(builtFor: openScope))
    }

    @Test func openOrNoPINStatesNeverCoverAnything() {
        // Daten, die unter einem greifenden Stand entstanden (Teilmenge), bleiben unter dem offenen Stand
        // harmlos sichtbar; ohne PIN ändert sich nichts gegenüber heute.
        for current in [ContentLockScope.off, openScope] {
            for built in [nil, ContentLockScope.off, openScope, lockedScope] {
                #expect(current.permitsData(builtFor: built))
            }
        }
    }
}
