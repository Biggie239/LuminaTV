import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-786: Die Kennung einer Entdecken-Sektion.
///
/// Sie ist mehr als SwiftUI-Identität: `HomeDataChangeID.discover` entscheidet daran, ob die
/// Startseite neu baut, und der gezielte Poster-Nachlauf findet über sie seine Reihe wieder. Zwei
/// gleiche Kennungen hießen dort, dass nachgeladene Plakate in der falschen Reihe landen.
@Suite struct DiscoverSectionIdentityTests {
    private func id(_ kind: ChannelKind, _ groupTitle: String?) -> String {
        DiscoverSectionIdentity.sectionID(kind: kind, groupTitle: groupTitle)
    }

    /// Der eigentliche Grund für die Änderung: Vor B-786 trug die Kennung nur die Art — zwei
    /// Filmkategorien hätten dieselbe bekommen.
    @Test func differentCategoriesOfTheSameKindGetDifferentIDs() {
        #expect(id(.vod, "Action") != id(.vod, "Doku"))
    }

    @Test func sameCategoryInDifferentKindsGetsDifferentIDs() {
        #expect(id(.vod, "Action") != id(.series, "Action"))
    }

    @Test func sameCategoryGivesAStableID() {
        #expect(id(.vod, "Action") == id(.vod, "Action"))
    }

    /// Das Gruppen-Verzeichnis fasst leere Altwerte zu „Ohne Gruppe" (`nil`) zusammen. Ohne
    /// dieselbe Faltung bekämen zwei Sektionen, die auf dieselbe Gruppe zeigen, verschiedene
    /// Kennungen — und der Poster-Nachlauf fände seine Reihe nicht wieder.
    @Test func emptyTitleFoldsIntoTheNilBucket() {
        #expect(id(.vod, "") == id(.vod, nil))
    }

    /// Kein Sentinel-Text: Eine Kategorie, die tatsächlich „n" oder „ohne-gruppe" heißt, darf
    /// nicht mit dem `nil`-Eimer zusammenfallen. Kategorienamen kommen vom Anbieter.
    @Test func aRealCategoryCannotCollideWithTheNilBucket() {
        #expect(id(.vod, "n") != id(.vod, nil))
        #expect(id(.vod, "ohne-gruppe") != id(.vod, nil))
        #expect(id(.vod, "g:Action") != id(.vod, "Action"))
    }

    /// Anbieter-Kategorien dürfen alles enthalten — Trenner, Emoji, Umlaute, Rand-Leerzeichen.
    /// Verschiedene Namen müssen verschieden bleiben.
    @Test func unusualCategoryNamesStayDistinct() {
        let namen = ["Action", "Action ", "action", "Action|Doku", "Filme · 4K", "Kinder 🎬", "Grüße"]

        #expect(Set(namen.map { id(.vod, $0) }).count == namen.count)
    }

    /// Nur ein Leerstring faltet in den `nil`-Eimer — ein Leerzeichen ist ein echter Name und
    /// bleibt eigenständig (dieselbe Regel wie `groupTitlesMatch`, das ebenfalls nur auf
    /// `isEmpty` prüft).
    @Test func onlyTheEmptyStringFoldsNotWhitespace() {
        #expect(id(.vod, " ") != id(.vod, nil))
    }
}
