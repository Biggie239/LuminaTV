import CoreGraphics
import Testing
@testable import IPTVDesignSystem

@Suite struct CoverflowStageGeometryTests {
    private func slotOrder(slideCount: Int, activeIndex: Int = 0) -> [Int] {
        CoverflowStageGeometry
            .slots(slideCount: slideCount, activeIndex: activeIndex, metrics: .phone)
            .map(\.slot)
    }

    // MARK: - Verteilung der Plätze

    @Test func distributionMatchesThePlanForEveryReachableSlideCount() {
        // Die Auswahl liefert höchstens zehn Slides; weniger entsteht durch kleine Kataloge,
        // plakatlose Kandidaten oder die Sprachpille.
        #expect(slotOrder(slideCount: 1) == [0])
        #expect(slotOrder(slideCount: 2) == [0, 1])
        #expect(slotOrder(slideCount: 3) == [0, 1, -1])
        #expect(slotOrder(slideCount: 4) == [0, 1, 2, -1])
        #expect(slotOrder(slideCount: 5) == [0, 1, 2, -2, -1])
        #expect(slotOrder(slideCount: 6) == [0, 1, 2, 3, -2, -1])
        #expect(slotOrder(slideCount: 10) == [0, 1, 2, 3, 4, 5, -4, -3, -2, -1])
    }

    @Test func fiveSlidesFillExactlyTheVisibleSlots() {
        let slots = CoverflowStageGeometry.slots(slideCount: 5, activeIndex: 0, metrics: .phone)
        let allVisible = slots.allSatisfy { $0.isVisible }
        #expect(allVisible)
        #expect(Set(slots.map(\.slot)) == Set([-2, -1, 0, 1, 2]))
    }

    @Test func sixSlidesParkExactlyOneCardOutOfSight() {
        let slots = CoverflowStageGeometry.slots(slideCount: 6, activeIndex: 0, metrics: .phone)
        let hidden = slots.filter { !$0.isVisible }
        #expect(hidden.count == 1)
        #expect(hidden.first?.slot == 3)
        #expect(hidden.first?.opacity == 0)
        // Der geparkte Platz liegt rechts außen — dort endet der Umlauf-Flug, statt quer durch die
        // Bühne zu führen.
        #expect(hidden.first?.zIndex == 0)
    }

    @Test func advancingMovesTheParkedCardOnByExactlyOne() {
        // Für jeden aktiven Index parkt genau ein Slide, und es ist jedes Mal ein anderer.
        var parked: [Int] = []
        for active in 0..<6 {
            let slots = CoverflowStageGeometry.slots(slideCount: 6, activeIndex: active, metrics: .phone)
            let hidden = slots.filter { !$0.isVisible }
            #expect(hidden.count == 1)
            if let index = hidden.first?.slideIndex { parked.append(index) }
        }
        #expect(Set(parked).count == 6)
    }

    @Test func distributionStaysSymmetricWhenTheActiveIndexWraps() {
        // Aktiver Index am Rand der Liste: die Nachbarn kommen zyklisch von der anderen Seite.
        #expect(slotOrder(slideCount: 5, activeIndex: 4) == [1, 2, -2, -1, 0])
        #expect(slotOrder(slideCount: 5, activeIndex: 2) == [-2, -1, 0, 1, 2])
        #expect(slotOrder(slideCount: 6, activeIndex: 3) == [3, -2, -1, 0, 1, 2])
    }

    @Test func everySlideKeepsExactlyOneSlot() {
        for count in 1...6 {
            for active in 0..<count {
                let slots = CoverflowStageGeometry.slots(
                    slideCount: count, activeIndex: active, metrics: .tv
                )
                #expect(slots.count == count)
                #expect(Set(slots.map(\.slideIndex)) == Set(0..<count))
                #expect(Set(slots.map(\.slot)).count == count)
                #expect(slots.first { $0.slideIndex == active }?.slot == 0)
            }
        }
    }

    @Test func emptyOrOutOfRangeInputYieldsNoSlots() {
        #expect(CoverflowStageGeometry.slots(slideCount: 0, activeIndex: 0, metrics: .phone).isEmpty)
        #expect(CoverflowStageGeometry.slots(slideCount: 3, activeIndex: 3, metrics: .phone).isEmpty)
        #expect(CoverflowStageGeometry.slots(slideCount: 3, activeIndex: -1, metrics: .phone).isEmpty)
    }

    // MARK: - Sichtbare Slides (Vorwärmen der Plakate)

    @Test func sixSlidesExposeTheFiveVisibleIndicesAndNeverTheParkedOne() {
        // Genau die Verwechslung, die das Vorwärmen teuer macht: „die ersten fünf" wären
        // 0, 1, 2, 3, 4 — Index 3 parkt aber unsichtbar, und Index 5 steht links außen.
        #expect(CoverflowStageGeometry.visibleSlideIndices(slideCount: 6) == [4, 5, 0, 1, 2])
    }

    @Test func visibleIndicesRunLeftToRight() {
        // Die Reihenfolge ist die der Plätze, nicht die der Liste: −2, −1, 0, +1, +2.
        #expect(CoverflowStageGeometry.visibleSlideIndices(slideCount: 5) == [3, 4, 0, 1, 2])
        #expect(CoverflowStageGeometry.visibleSlideIndices(slideCount: 3) == [2, 0, 1])
        #expect(CoverflowStageGeometry.visibleSlideIndices(slideCount: 2) == [0, 1])
        #expect(CoverflowStageGeometry.visibleSlideIndices(slideCount: 1) == [0])
    }

    @Test func everySlideIsVisibleWhenThereAreAtMostFive() {
        for count in 1...5 {
            let indices = CoverflowStageGeometry.visibleSlideIndices(slideCount: count)
            #expect(indices.count == count)
            #expect(Set(indices) == Set(0..<count))
        }
    }

    @Test func exactlyOneSlideStaysHiddenWithSix() {
        let indices = CoverflowStageGeometry.visibleSlideIndices(slideCount: 6)
        #expect(indices.count == 5)
        #expect(Set(0..<6).subtracting(indices) == [3])
    }

    @Test func visibleIndicesAgreeWithTheRenderedSlots() {
        // Zwei Wege, dieselbe Wahrheit: Was die Bühne zeichnet und was vorgewärmt wird, darf nicht
        // auseinanderlaufen.
        for count in 1...6 {
            for active in 0..<count {
                let fromSlots = CoverflowStageGeometry
                    .slots(slideCount: count, activeIndex: active, metrics: .phone)
                    .filter { $0.isVisible }
                    .sorted { $0.slot < $1.slot }
                    .map(\.slideIndex)
                let direct = CoverflowStageGeometry.visibleSlideIndices(
                    slideCount: count, activeIndex: active
                )
                #expect(fromSlots == direct)
            }
        }
    }

    @Test func noContentExposesNoIndices() {
        #expect(CoverflowStageGeometry.visibleSlideIndices(slideCount: 0).isEmpty)
        #expect(CoverflowStageGeometry.visibleSlideIndices(slideCount: 3, activeIndex: 3).isEmpty)
        #expect(CoverflowStageGeometry.visibleSlideIndices(slideCount: 3, activeIndex: -1).isEmpty)
    }

    // MARK: - Bewegung reduzieren

    @Test func reducedMotionLeavesExactlyOneUprightCardInTheCentre() {
        // Nutzerentscheid 2026-09-06: „Überblendung ohne Bewegung". Die hält nur, wenn gar nichts
        // mehr zu verschieben, zu skalieren oder zu kippen ist — deshalb entscheidet das die
        // Geometrie und nicht die Ansicht.
        for count in 1...6 {
            for active in 0..<count {
                let slots = CoverflowStageGeometry.slots(
                    slideCount: count, activeIndex: active, metrics: .phone, reduceMotion: true
                )
                #expect(slots.count == 1)
                #expect(slots.first?.slideIndex == active)
                #expect(slots.first?.slot == 0)
                #expect(slots.first?.xOffset == 0)
                #expect(slots.first?.scale == 1)
                #expect(slots.first?.rotationDegrees == 0)
                #expect(slots.first?.opacity == 1)
                #expect(slots.first?.dimming == 0)
                #expect(slots.first?.isVisible == true)
            }
        }
    }

    @Test func reducedMotionStillShowsNothingWithoutContent() {
        #expect(CoverflowStageGeometry.slots(
            slideCount: 0, activeIndex: 0, metrics: .phone, reduceMotion: true
        ).isEmpty)
        #expect(CoverflowStageGeometry.slots(
            slideCount: 3, activeIndex: 5, metrics: .phone, reduceMotion: true
        ).isEmpty)
    }

    @Test func fullMotionRemainsTheDefault() {
        // Wer den Schalter vergisst, bekommt die volle Bühne — nicht versehentlich die reduzierte.
        let implicit = CoverflowStageGeometry.slots(slideCount: 5, activeIndex: 0, metrics: .phone)
        #expect(implicit.count == 5)
    }

    // MARK: - Werte des Prototyps als Fixpunkte

    @Test func phoneOffsetsMatchThePrototypePointValues() {
        // Prototyp iPhone: Karte 186 pt, Nachbarn bei ±118 pt, äußere bei ±196 pt.
        #expect(abs(CoverflowStageMetrics.phone.xOffset(forSlot: 1) - 118) < 0.001)
        #expect(abs(CoverflowStageMetrics.phone.xOffset(forSlot: -1) + 118) < 0.001)
        #expect(abs(CoverflowStageMetrics.phone.xOffset(forSlot: 2) - 196) < 0.001)
        #expect(abs(CoverflowStageMetrics.phone.xOffset(forSlot: -2) + 196) < 0.001)
        #expect(CoverflowStageMetrics.phone.xOffset(forSlot: 0) == 0)
    }

    @Test func tvOffsetsMatchThePrototypePointValues() {
        // Prototyp Apple TV: Karte 300 pt, Nachbarn bei ±240 pt, äußere bei ±410 pt.
        #expect(abs(CoverflowStageMetrics.tv.xOffset(forSlot: 1) - 240) < 0.001)
        #expect(abs(CoverflowStageMetrics.tv.xOffset(forSlot: 2) - 410) < 0.001)
        #expect(abs(CoverflowStageMetrics.tv.xOffset(forSlot: -2) + 410) < 0.001)
    }

    @Test func parkedCardsShareTheOuterTrack() {
        // Ein geparkter Platz fliegt nicht weiter nach außen, sondern bleibt auf der Bahn der
        // äußeren Karte — sonst legte der Umlauf einen sichtbar weiten Weg zurück.
        #expect(CoverflowStageMetrics.phone.xOffset(forSlot: 3)
            == CoverflowStageMetrics.phone.xOffset(forSlot: 2))
        #expect(CoverflowStageMetrics.phone.xOffset(forSlot: -3)
            == CoverflowStageMetrics.phone.xOffset(forSlot: -2))
    }

    @Test func appearanceFollowsThePrototypeTable() {
        let slots = CoverflowStageGeometry.slots(slideCount: 5, activeIndex: 0, metrics: .phone)
        func slot(_ value: Int) -> CoverflowSlot? { slots.first { $0.slot == value } }

        #expect(slot(0)?.scale == 1.0)
        #expect(slot(0)?.opacity == 1.0)
        #expect(slot(0)?.dimming == 0)
        #expect(slot(0)?.rotationDegrees == 0)

        #expect(slot(1)?.scale == 0.8)
        #expect(slot(1)?.opacity == 0.9)
        #expect(slot(1)?.dimming == 0.28)
        #expect(slot(-1)?.scale == 0.8)

        #expect(slot(2)?.scale == 0.62)
        #expect(slot(2)?.opacity == 0.55)
        #expect(slot(2)?.dimming == 0.45)
    }

    @Test func cardsTurnTheirFrontTowardsTheCentre() {
        let slots = CoverflowStageGeometry.slots(slideCount: 5, activeIndex: 0, metrics: .phone)
        func rotation(_ value: Int) -> Double? { slots.first { $0.slot == value }?.rotationDegrees }
        // Rechte Karten drehen negativ, linke positiv — spiegelbildlich, wie im Prototyp.
        #expect(rotation(1) == -26)
        #expect(rotation(-1) == 26)
        #expect(rotation(2) == -34)
        #expect(rotation(-2) == 34)
    }

    @Test func stackingPutsTheActiveCardOnTop() {
        let slots = CoverflowStageGeometry.slots(slideCount: 5, activeIndex: 0, metrics: .phone)
        func zIndex(_ value: Int) -> Double? { slots.first { $0.slot == value }?.zIndex }
        #expect((zIndex(0) ?? 0) > (zIndex(1) ?? 0))
        #expect((zIndex(1) ?? 0) > (zIndex(2) ?? 0))
        #expect(zIndex(-1) == zIndex(1))
        #expect(zIndex(-2) == zIndex(2))
    }

    // MARK: - Maße

    @Test func cardSizesAreExactlyTheDecidedOnes() {
        // Nutzerentscheid 2026-09-06: „Kartengröße genau wie im Prototyp". Die iPhone-Karte ist
        // dabei 3 pt flacher, als 2:3 hergäbe — die Maße stehen deshalb ausdrücklich da und werden
        // nicht aus einem Seitenverhältnis abgeleitet.
        #expect(CoverflowStageMetrics.phone.cardSize == CGSize(width: 186, height: 276))
        #expect(CoverflowStageMetrics.pad.cardSize == CGSize(width: 220, height: 330))
        #expect(CoverflowStageMetrics.tv.cardSize == CGSize(width: 300, height: 450))
    }

    @Test func stageHeightsFollowFromTheDecidedCardSizes() {
        // Feste Bühnenhöhen: Platzhalter, Einhängung und Doku müssen dieselbe Zahl nennen, sonst
        // springt die Kategorienliste beim Eintreffen der Bühne.
        #expect(CoverflowStageMetrics.phone.height == 396)
        #expect(CoverflowStageMetrics.pad.height == 465)
        #expect(CoverflowStageMetrics.tv.height == 600)
        for metrics in [CoverflowStageMetrics.phone, .pad, .tv] {
            #expect(metrics.height == metrics.cardHeight + metrics.textBlockHeight)
            #expect(metrics.cardSize == CGSize(width: metrics.cardWidth, height: metrics.cardHeight))
        }
    }

    @Test func padKeepsThePhoneArrangementWithALargerCard() {
        #expect(CoverflowStageMetrics.pad.cardWidth > CoverflowStageMetrics.phone.cardWidth)
        #expect(CoverflowStageMetrics.mobilePrewarm.cardSize == CoverflowStageMetrics.pad.cardSize)
        #expect(CoverflowStageMetrics.mobilePrewarmDisplayScale == 3)
        #expect(CoverflowStageMetrics.pad.neighborOffsetFactor
            == CoverflowStageMetrics.phone.neighborOffsetFactor)
        #expect(CoverflowStageMetrics.pad.outerOffsetFactor
            == CoverflowStageMetrics.phone.outerOffsetFactor)
    }

    @Test func tvStandsWiderThanThePhone() {
        // Kein Ableitungsfehler, sondern Absicht des Prototyps: 0,8 statt 0,63 Kartenbreiten.
        #expect(CoverflowStageMetrics.tv.neighborOffsetFactor
            > CoverflowStageMetrics.phone.neighborOffsetFactor)
    }

    // MARK: - Beschriftung und Schatten (B-898 R7b)

    @Test("Bühnenmaße: Ränder auf der Skala, benannte Ausnahmen aus dem Prototyp festgehalten")
    func captionMetricsOnTheScaleExceptForNamedValues() {
        // Die Höhen und Kartenmaße der Bühne bleiben (A4/A5): 396 / 465 / 600 sind keine Skalenwerte.
        #expect(CoverflowStageMetrics.phone.height == 396)
        #expect(CoverflowStageMetrics.pad.height == 465)
        #expect(CoverflowStageMetrics.tv.height == 600)
        // Die Ausnahmen mit ihren exakten Altwerten (nicht nur die Schlüsselnamen): iPhone 6 / 6 / 7 / 22 / 6 und
        // Schatten 22, Apple TV 6 / 6 / 10 und Schatten 35 / 30. Ein anderer Wert oder ein neuer Eintrag lässt den Test rot werden.
        #expect(CoverflowCaptionMetrics.touch.offScaleValues == [
            "lineSpacing": 6, "metaSegmentSpacing": 6, "dotHeight": 7, "activeDotWidth": 22, "dotSpacing": 6,
            "shadowRadius": 22
        ])
        #expect(CoverflowCaptionMetrics.tv.offScaleValues == [
            "lineSpacing": 6, "metaSegmentSpacing": 6, "dotHeight": 10, "shadowRadius": 35, "shadowOffsetY": 30
        ])
        // Die zugesagt gleichen Werte auf der Skala: Ränder 16 / 12 / 4 auf beiden Plattformen, iPhone Schattenversatz 20,
        // Apple TV aktiver Punkt 32 und Punktabstand 8.
        for metrics in [CoverflowCaptionMetrics.touch, .tv] {
            #expect(metrics.horizontalInset == 16 && metrics.topInset == 12 && metrics.dotsBottomInset == 4)
        }
        #expect(CoverflowCaptionMetrics.touch.shadowOffsetY == 20)
        #expect(CoverflowCaptionMetrics.tv.activeDotWidth == 32 && CoverflowCaptionMetrics.tv.dotSpacing == 8)
        // Die Textblockhöhen bleiben fest.
        #expect(CoverflowStageMetrics.phone.textBlockHeight == 120 && CoverflowStageMetrics.pad.textBlockHeight == 135)
    }
}
