import Testing
import Foundation

/// B-908: Quelltext-Wächter für die App-Seite des Abschlusses der Titelkennungs-Reparatur. Der Beobachter wird genau
/// einmal am Koordinator angemeldet (Wurzel der App); der Abschluss hebt **nur** den Reparaturstand, nie Katalog-Generation oder Katalogzähler;
/// und der Reparaturstand steht genau in den Auslösern der Favoriten-Flächen (`repair: .shared`), nirgends sonst.
@Suite struct TitleKeyRehealWiringSourceTextTests {
    private var appRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Apple")
    }

    private func code(_ relative: String) throws -> [String] {
        let text = try String(contentsOf: appRoot.appendingPathComponent(relative), encoding: .utf8)
        return text.split(separator: "\n", omittingEmptySubsequences: false).compactMap { raw in
            var line = String(raw)
            if let range = line.range(of: "//") { line = String(line[..<range.lowerBound]) }
            line = line.trimmingCharacters(in: .whitespaces)
            return line.isEmpty ? nil : line
        }
    }

    @Test func theAppRootInstallsTheRehealObserverOnce() throws {
        let lines = try code("Shared/AppRootView.swift")
        #expect(lines.filter { $0.contains("TitleKeyRehealAnnouncement.install(") }.count == 1)
    }

    @Test func theAnnouncementTouchesNeitherTheCatalogGenerationNorTheCatalogCounter() throws {
        for file in ["Shared/TitleKeyRehealAnnouncement.swift", "Shared/TitleKeyRehealStand.swift"] {
            let lines = try code(file)
            #expect(!lines.contains { $0.contains("DetailCatalogGeneration") || $0.contains("noteCatalogChanged") || $0.contains("catalogEpoch") }, "\(file)")
        }
        let announcement = try code("Shared/TitleKeyRehealAnnouncement.swift")
        #expect(announcement.contains { $0.contains("observeTitleKeyStamps(") })
        let stand = try code("Shared/TitleKeyRehealStand.swift")
        #expect(stand.contains { $0.contains("signal.isCurrent") }, "die Schreibstelle prüft die Gültigkeit")
    }

    /// Der Reparaturstand gehört in die Favoriten-Flächen und nur dorthin: Wer ihn anfordert (`repair: .shared`), steht hier abschließend.
    @Test func onlyTheFavoriteSurfacesRequestTheRehealStand() throws {
        let requesting = [
            "Shared/TitleFavoriteSettle.swift", "Shared/CatalogGridScreen+FavoriteCount.swift", "Shared/FavoritesScreen+TitleList.swift",
            "Shared/FavoritesScreen+TitleRemove.swift", "Shared/HomeScreen+FavoriteTitles.swift"
        ]
        for file in requesting {
            #expect(try code(file).contains { $0.contains("repair: .shared") }, "\(file) fordert den Reparaturstand an")
        }
        let others = [
            "Shared/SearchScreen+TitleList.swift", "Shared/SearchScreen.swift", "Shared/CatalogHeroHeader.swift",
            "Shared/HomeScreen+TopShelfOrder.swift", "Shared/TopShelfStagePublishing.swift", "Shared/PlayerScreen.swift"
        ]
        for file in others {
            #expect(!(try code(file)).contains { $0.contains("repair:") || $0.contains("TitleKeyRehealStand") }, "\(file) bleibt ohne Reparaturstand")
        }
    }
}
