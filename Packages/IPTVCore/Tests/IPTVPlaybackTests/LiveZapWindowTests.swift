import Testing
@testable import IPTVPlayback

// B-533 ④ Task 1: reine Zap-Fenster-Logik — Nachbar-Übergänge (kein Wrap), Position „n von N",
// Nachladeschwelle (beide Richtungen) und Seiten-Merge mit Deckel-Einhaltung.

private func makeWindow(
    elements: [String] = ["a", "b", "c", "d", "e"],
    offset: Int = 10,
    totalCount: Int = 20,
    currentIndex: Int = 12,
    cap: Int = 5
) -> LiveZapWindow<String> {
    LiveZapWindow(elements: elements, offset: offset, totalCount: totalCount, currentIndex: currentIndex, cap: cap)
}

// MARK: - Fenster-Übergänge (neighbor)

@Test func neighborInMiddleReturnsBothSides() {
    let window = makeWindow() // Fenster a..e (Index 10..14), aktuell 12 = "c"
    #expect(window.neighbor(direction: .previous) == "b")
    #expect(window.neighbor(direction: .next) == "d")
}

@Test func neighborAtAbsoluteGroupStartReturnsNilForPrevious() {
    let window = makeWindow(offset: 0, totalCount: 20, currentIndex: 0, cap: 5)
    #expect(window.neighbor(direction: .previous) == nil)
    #expect(window.neighbor(direction: .next) == "b")
}

@Test func neighborAtAbsoluteGroupEndReturnsNilForNext() {
    let window = makeWindow(elements: ["a", "b", "c", "d", "e"], offset: 15, totalCount: 20, currentIndex: 19, cap: 5)
    #expect(window.neighbor(direction: .next) == nil)
    #expect(window.neighbor(direction: .previous) == "d")
}

// Kein Wrap: an den Rändern springt es nie auf das jeweils andere Ende der Gruppe.
@Test func neighborNeverWrapsAroundGroupEdges() {
    let start = makeWindow(offset: 0, totalCount: 20, currentIndex: 0, cap: 5)
    #expect(start.neighbor(direction: .previous) == nil)
    let end = makeWindow(elements: ["a", "b", "c", "d", "e"], offset: 15, totalCount: 20, currentIndex: 19, cap: 5)
    #expect(end.neighbor(direction: .next) == nil)
}

// Current sitzt am geladenen Fensterrand, die Gruppe geht aber weiter — solange nicht
// nachgeladen wurde, bleibt der Nachbar `nil` (Zappen endet am geladenen Rand, Task 5).
@Test func neighborBeyondLoadedWindowEdgeReturnsNilUntilPrefetched() {
    let window = makeWindow(offset: 10, totalCount: 20, currentIndex: 14, cap: 5) // "e", letzte geladene
    #expect(window.neighbor(direction: .next) == nil)
    #expect(window.neighbor(direction: .previous) == "d")
}

// MARK: - Position „n von N"

@Test func positionReportsOneBasedIndexAndTotal() {
    let window = makeWindow(offset: 10, totalCount: 42, currentIndex: 12, cap: 5)
    let position = window.position
    #expect(position.index == 13)
    #expect(position.total == 42)
}

@Test func positionAtFirstElementOfGroupIsOne() {
    let window = makeWindow(offset: 0, totalCount: 42, currentIndex: 0, cap: 5)
    #expect(window.position.index == 1)
    #expect(window.position.total == 42)
}

// MARK: - Nachladeschwelle (needsPrefetch)

@Test func needsPrefetchNextNearLoadedEdge() {
    let window = makeWindow(offset: 10, totalCount: 20, currentIndex: 13, cap: 5) // lokal 3 von 0...4
    #expect(window.needsPrefetch(direction: .next))
}

@Test func needsPrefetchNextFalseFarFromEdge() {
    let window = makeWindow(offset: 10, totalCount: 20, currentIndex: 10, cap: 5) // lokal 0
    #expect(!window.needsPrefetch(direction: .next))
}

@Test func needsPrefetchPreviousNearLoadedEdge() {
    let window = makeWindow(offset: 10, totalCount: 20, currentIndex: 11, cap: 5) // lokal 1
    #expect(window.needsPrefetch(direction: .previous))
}

@Test func needsPrefetchPreviousFalseFarFromEdge() {
    let window = makeWindow(offset: 10, totalCount: 20, currentIndex: 13, cap: 5) // lokal 3
    #expect(!window.needsPrefetch(direction: .previous))
}

// Exakte Schwellenkante (`<=` vs. `<`): Abstand zum geladenen Rand ist GENAU `prefetchThreshold`
// (2) — die Kante, an der ein Off-by-one zwischen `<=` und `<` unbemerkt bliebe. Bei 5 Elementen
// liegt der lokale Index 2 exakt in der Mitte, daher ist hier gleichzeitig `distanceToEnd == 2`
// (NACH) und `localCurrent == 2` (VOR) erfüllt.
@Test func needsPrefetchNextTrueAtExactThreshold() {
    let window = makeWindow(offset: 10, totalCount: 20, currentIndex: 12, cap: 5) // lokal 2, distanceToEnd == 2
    #expect(window.needsPrefetch(direction: .next))
}

@Test func needsPrefetchPreviousTrueAtExactThreshold() {
    let window = makeWindow(offset: 10, totalCount: 20, currentIndex: 12, cap: 5) // lokal 2, localCurrent == 2
    #expect(window.needsPrefetch(direction: .previous))
}

// Am absoluten Gruppenrand ist nichts mehr zu holen — auch wenn die lokale Distanz zum
// Fensterrand klein ist, bleibt `needsPrefetch` dort `false`.
@Test func needsPrefetchFalseAtAbsoluteGroupEdge() {
    let start = makeWindow(offset: 0, totalCount: 20, currentIndex: 1, cap: 5)
    #expect(!start.needsPrefetch(direction: .previous))
    let end = makeWindow(elements: ["p", "q", "r", "s", "t"], offset: 15, totalCount: 20, currentIndex: 18, cap: 5)
    #expect(!end.needsPrefetch(direction: .next))
}

// MARK: - Fenster-Zugehörigkeit (contains)

// B-533⑤: `PlayerZapController.revertToPlaying()` muss
// unterscheiden, ob der zuletzt gespielte Index noch im aktuell geladenen Fenster liegt (dann
// reicht ein reines `currentIndex`-Reset) oder außerhalb (nach einem gescheiterten
// `recenterWindow`-Weit-Sprung, dann muss das Fenster frisch nachgeladen werden). `contains`
// kapselt exakt diese Grenzprüfung — reine Werte-Logik, unabhängig vom Repository/Controller.

@Test func containsIsTrueForIndexInsideWindow() {
    let window = makeWindow(offset: 10, totalCount: 20, currentIndex: 12, cap: 5) // Fenster 10..14
    #expect(window.contains(absoluteIndex: 12))
}

@Test func containsIsTrueAtWindowBoundaries() {
    let window = makeWindow(offset: 10, totalCount: 20, currentIndex: 12, cap: 5) // Fenster 10..14
    #expect(window.contains(absoluteIndex: 10))
    #expect(window.contains(absoluteIndex: 14))
}

@Test func containsIsFalseBeforeWindow() {
    let window = makeWindow(offset: 10, totalCount: 20, currentIndex: 12, cap: 5) // Fenster 10..14
    #expect(!window.contains(absoluteIndex: 9))
}

@Test func containsIsFalseAfterWindow() {
    let window = makeWindow(offset: 10, totalCount: 20, currentIndex: 12, cap: 5) // Fenster 10..14
    #expect(!window.contains(absoluteIndex: 15))
}

// Genau das Szenario: ein weit entferntes Ziel-Fenster (Senderlisten-Sheet,
// `recenterWindow`) enthält den zuletzt tatsächlich gespielten Index nicht mehr.
@Test func containsIsFalseForFarAwayPlayingIndexAfterRecenter() {
    let recentered = makeWindow(elements: ["x", "y", "z"], offset: 100, totalCount: 200, currentIndex: 101, cap: 5)
    #expect(!recentered.contains(absoluteIndex: 12))
}

// MARK: - Seiten-Merge mit Deckel-Einhaltung

@Test func mergingAppendsPageAfterWindowAndTrimsFarSide() {
    let window = makeWindow(elements: ["a", "b", "c", "d", "e"], offset: 10, totalCount: 20, currentIndex: 14, cap: 5)
    let merged = window.merging(page: ["f", "g"], at: 15)
    #expect(merged.elements == ["c", "d", "e", "f", "g"])
    #expect(merged.offset == 12)
    #expect(merged.currentIndex == 14)
}

@Test func mergingPrependsPageBeforeWindowAndTrimsFarSide() {
    let window = makeWindow(elements: ["c", "d", "e", "f", "g"], offset: 12, totalCount: 20, currentIndex: 12, cap: 5)
    let merged = window.merging(page: ["a", "b"], at: 10)
    #expect(merged.elements == ["a", "b", "c", "d", "e"])
    #expect(merged.offset == 10)
}

// Eine Seite, die weder angrenzt noch überlappt, würde eine Lücke aufreißen — konservativ
// ignorieren statt das Fenster zu zerreißen.
@Test func mergingIgnoresNonAdjacentPage() {
    let window = makeWindow(elements: ["a", "b", "c"], offset: 0, totalCount: 20, currentIndex: 1, cap: 5)
    let merged = window.merging(page: ["x", "y"], at: 10)
    #expect(merged == window)
}

@Test func mergingEmptyPageIsNoop() {
    let window = makeWindow()
    let merged = window.merging(page: [], at: 99)
    #expect(merged == window)
}

@Test func mergingIntoEmptyWindowAdoptsPageDirectly() {
    let window = LiveZapWindow<String>(elements: [], offset: 0, totalCount: 20, currentIndex: 12, cap: 5)
    let merged = window.merging(page: ["c", "d", "e"], at: 12)
    #expect(merged.elements == ["c", "d", "e"])
    #expect(merged.offset == 12)
}

// Seite deckt das gesamte bestehende Fenster ab und überlappt an beiden Enden — weder der
// reine VOR- noch der reine NACH-Fall greift, das Fenster wird komplett durch die Seite ersetzt
// (4. Zweig in `merging`). Der anschließende Trim durchläuft dabei zwei exakte Distanz-
// Gleichstände; das Ergebnis landet exakt wieder beim ursprünglichen Fenster, das aktive
// Element bleibt erhalten und der Deckel wird eingehalten.
@Test func mergingReplacesEntireWindowWhenPageIsSuperset() {
    let window = makeWindow(elements: ["c", "d", "e"], offset: 10, totalCount: 20, currentIndex: 11, cap: 3)
    let merged = window.merging(page: ["a", "b", "c", "d", "e", "f", "g"], at: 8)
    #expect(merged.elements == ["c", "d", "e"])
    #expect(merged.offset == 10)
    #expect(merged.currentIndex == 11)
    #expect(merged.elements[merged.currentIndex - merged.offset] == "d")
}

// trimmedToCap: gerader Distanz-Gleichstand (ungerades Fenster, `currentIndex` exakt in der
// Mitte) — bei Gleichstand entfernt die Implementierung bewusst vom vorderen Ende
// (`removeFirst`), keine „strikt kleinere" Distanz auf einer Seite. Das aktive Element bleibt
// dabei erhalten.
@Test func mergingTrimTieBreakRemovesFromFrontWhenDistancesAreEqual() {
    let window = makeWindow(elements: ["a", "b", "c", "d"], offset: 10, totalCount: 30, currentIndex: 12, cap: 4)
    let merged = window.merging(page: ["e"], at: 14)
    #expect(merged.elements == ["b", "c", "d", "e"])
    #expect(merged.offset == 11)
    #expect(merged.currentIndex == 12)
}

// cap <= 0: `effectiveCap` klemmt defensiv auf mindestens 1 — das Fenster schrumpft auf genau
// ein Element, das aktive bleibt erhalten statt dass der Trim-Loop nie terminiert oder das
// Fenster leerläuft.
@Test func mergingWithNonPositiveCapClampsWindowToSingleActiveElement() {
    let window = makeWindow(elements: ["a", "b", "c"], offset: 0, totalCount: 10, currentIndex: 1, cap: 0)
    let merged = window.merging(page: ["d"], at: 3)
    #expect(merged.elements == ["b"])
    #expect(merged.offset == 1)
    #expect(merged.currentIndex == 1)
}
