import Foundation
import Testing
@testable import IPTVMetadata

@MainActor
@Suite struct DetailCatalogGenerationTests {
    @Test func aNewSourceStartsAtZero() {
        let generation = DetailCatalogGeneration()
        #expect(generation.current(for: UUID()) == 0)
    }

    @Test func bumpingRaisesOnlyThatSource() {
        let generation = DetailCatalogGeneration()
        let sourceA = UUID()
        let sourceB = UUID()

        generation.bump(sourceID: sourceA)
        generation.bump(sourceID: sourceA)

        #expect(generation.current(for: sourceA) == 2)
        #expect(generation.current(for: sourceB) == 0)
    }
}
