import CoreGraphics

/// **Maße der Coverflow-Bühne** (B-800, Plan Abschnitt 6) — öffentlich, weil dieselben Werte an drei
/// Stellen gebraucht werden: von der Bühne selbst, vom gleich hohen Platzhalter während der Auswahl
/// und vom Vorwärmen der Plakate. Läge die Höhe an mehreren Stellen, spränge die Kategorienliste
/// beim Eintreffen der Bühne — genau der Fehler, den der Vorgänger-Kopf mit derselben Trennung
/// verhindert hat.
///
/// **Die Höhe ist fest und inhaltsunabhängig.** Die Bühne ist das erste Element des Bildschirms;
/// alles darunter verrutscht sichtbar, sobald sie ihre Höhe ändert.
///
/// **Versätze stehen als Vielfache der Kartenbreite, nicht als Punktwerte.** Der Design-Prototyp
/// nennt Punkte für eine feste Kartengröße (iPhone 118/196 pt bei 186 pt Breite, Apple TV 240/410 pt
/// bei 300 pt). Als Verhältnis bleibt die Anordnung erhalten, wenn die Karte später anders
/// dimensioniert wird — und iPad kann die iPhone-Proportionen mit größerer Karte übernehmen.
public struct CoverflowStageMetrics: Sendable, Equatable {
    /// Breite der aktiven, ungedrehten Karte.
    public let cardWidth: CGFloat
    /// Höhe der aktiven Karte — **ausdrücklich angegeben, nicht aus dem Seitenverhältnis gerechnet**.
    /// Der Prototyp nennt für das iPhone 186 × 276; das sind 3 pt weniger, als 2:3 hergäbe. Die
    /// Kartengröße ist eine Nutzerentscheidung („genau wie im Prototyp", 2026-09-06) und gehört
    /// deshalb als Wahrheit an diese Grenze, statt indirekt aus einer allgemeinen Annahme über
    /// Poster-Seitenverhältnisse zu entstehen.
    public let cardHeight: CGFloat
    /// Seitlicher Versatz der direkten Nachbarn (Platz ±1), als Vielfaches der Kartenbreite.
    public let neighborOffsetFactor: CGFloat
    /// Seitlicher Versatz der äußeren Karten (Platz ±2), als Vielfaches der Kartenbreite.
    public let outerOffsetFactor: CGFloat
    /// Perspektive der 3D-Drehung. SwiftUIs `rotation3DEffect` erwartet einen relativen Wert und
    /// lässt sich nicht aus dem CSS-`perspective` des Prototyps (1000/1600 px) umrechnen; der
    /// Startwert stammt aus den beiden Onboardings dieser App (iOS 0,5 · tvOS 0,55) und wird
    /// visuell feinabgestimmt.
    public let perspective: CGFloat
    /// Feste Höhe des Blocks unter den Karten: Titel, Meta-Zeile, Seiten-Punkte und ihre Abstände.
    /// Fest, damit große Textgrößen die Bühne nicht wachsen lassen (Titel skaliert stattdessen).
    public let textBlockHeight: CGFloat

    public init(
        cardWidth: CGFloat,
        cardHeight: CGFloat,
        neighborOffsetFactor: CGFloat,
        outerOffsetFactor: CGFloat,
        perspective: CGFloat,
        textBlockHeight: CGFloat
    ) {
        self.cardWidth = cardWidth
        self.cardHeight = cardHeight
        self.neighborOffsetFactor = neighborOffsetFactor
        self.outerOffsetFactor = outerOffsetFactor
        self.perspective = perspective
        self.textBlockHeight = textBlockHeight
    }

    public var cardSize: CGSize { CGSize(width: cardWidth, height: cardHeight) }

    /// Gesamthöhe der Bühne, unabhängig vom Inhalt.
    public var height: CGFloat { cardHeight + textBlockHeight }

    /// Seitlicher Versatz eines Platzes in Punkten. Plätze jenseits von ±2 liegen auf der Bahn der
    /// äußeren Karte — sie sind unsichtbar, und dort endet der Umlauf-Flug.
    public func xOffset(forSlot slot: Int) -> CGFloat {
        let factor: CGFloat
        switch abs(slot) {
        case 0: factor = 0
        case 1: factor = neighborOffsetFactor
        default: factor = outerOffsetFactor
        }
        return CGFloat(slot.signum()) * factor * cardWidth
    }

    /// iPhone: Karte 186 × 276, Versätze ±118/±196 pt — die Werte des Prototyps.
    public static let phone = CoverflowStageMetrics(
        cardWidth: 186,
        cardHeight: 276,
        neighborOffsetFactor: 118.0 / 186.0,
        outerOffsetFactor: 196.0 / 186.0,
        perspective: 0.5,
        textBlockHeight: 120
    )

    /// iPad: dieselbe Anordnung wie auf dem iPhone, nur größere Karte (220 × 330).
    public static let pad = CoverflowStageMetrics(
        cardWidth: 220,
        cardHeight: 330,
        neighborOffsetFactor: 118.0 / 186.0,
        outerOffsetFactor: 196.0 / 186.0,
        perspective: 0.5,
        textBlockHeight: 135
    )

    /// Apple TV: Karte 300 × 450, Versätze ±240/±410 pt. Die 10-ft-Bühne steht **weiter** als die
    /// des iPhones (0,8 statt 0,63 Kartenbreiten) — das ist Absicht des Prototyps, keine Ableitung.
    public static let tv = CoverflowStageMetrics(
        cardWidth: 300,
        cardHeight: 450,
        neighborOffsetFactor: 240.0 / 300.0,
        outerOffsetFactor: 410.0 / 300.0,
        perspective: 0.55,
        textBlockHeight: 150
    )

    /// B-815: Vorwärm-Metriken für iPhone/iPad/Duo — **größte** mobile Karte (pad).
    ///
    /// Früher phone@3× (558 px), weil das klassische iPad@2× (440 px) darunter lag. Auf Duo-Innen
    /// und Retina-iPad bei 3× braucht die pad-Karte 660 px; phone-Vorwärmung wäre dann zu klein
    /// und erzwänge nach compact→regular einen zweiten Abruf (unscharfe / fehlende Treffer).
    /// Eine zu große Fassung bedient die kleinere Darstellung mit (B-673).
    public static let mobilePrewarm = CoverflowStageMetrics.pad

    /// Anzeige-Skalierung für `mobilePrewarm` — deckt Phone- und Pad-Displays ab.
    public static let mobilePrewarmDisplayScale: CGFloat = 3 // raster-ausnahme: Bildschirmskala, kein Maß
}

/// **Maße der Beschriftung und des Schattens der Coverflow-Bühne** (B-898 R7b, Plan 8 „CoverflowStageMetrics“).
///
/// Die Werte standen vorher als freie Zahlen in `CoverflowStageCaption` und `CoverflowStageView`. Hier stehen sie
/// einmal, je Plattform. **Auf der Abstandsskala** liegen die Ränder (16, 12, 4), der aktive Punkt auf dem Apple TV
/// (32) und dessen Punktabstand (8). **Benannte Ausnahmen** (bewusst nicht verändert, A5: Die Bühne behält ihr
/// Verhalten und ihre Höhe): Abstand Titel zu Meta (6), Punktgröße (7 / 10), aktive Punktbreite (22) und Punktabstand (6)
/// auf dem iPhone, Weichzeichner des Kartenschattens (22, Apple TV 35) und dessen Versatz auf dem Apple TV (30; 20 liegt auf der Skala). Sie stammen aus dem
/// Prototyp der Bühne (B-800); `offScaleValues` führt sie auf, damit ein Test die Liste festhält.
public struct CoverflowCaptionMetrics: Sendable, Equatable {
    /// Innenabstand links und rechts der Beschriftung.
    public let horizontalInset: CGFloat
    /// Abstand zwischen Kartenfläche und Titel.
    public let topInset: CGFloat
    /// Abstand zwischen Titel, Meta-Zeile und Punkten. Ausnahme: 6 liegt nicht auf der Skala.
    public let lineSpacing: CGFloat
    /// Abstand zwischen den Segmenten der Meta-Zeile. Ausnahme wie `lineSpacing`.
    public let metaSegmentSpacing: CGFloat
    /// Höhe eines Seitenpunkts (der inaktive ist ebenso breit). Ausnahme: 7 bzw. 10.
    public let dotHeight: CGFloat
    /// Breite des aktiven Seitenpunkts. Ausnahme auf dem iPhone (22); Apple TV 32 liegt auf der Skala.
    public let activeDotWidth: CGFloat
    /// Abstand zwischen den Punkten. Ausnahme auf dem iPhone (6); Apple TV 8 liegt auf der Skala.
    public let dotSpacing: CGFloat
    /// Abstand unter den Punkten.
    public let dotsBottomInset: CGFloat
    /// Weichzeichner des Kartenschattens. `shadow(radius:)` entspricht der halben CSS-Strecke des Prototyps.
    public let shadowRadius: CGFloat
    /// Senkrechter Versatz des Kartenschattens.
    public let shadowOffsetY: CGFloat

    /// iPhone und iPad.
    public static let touch = CoverflowCaptionMetrics(
        horizontalInset: Spacing.s16, topInset: Spacing.s12,
        lineSpacing: 6, metaSegmentSpacing: 6, // raster-ausnahme: Prototyp der Bühne (B-800), Abstand 6
        dotHeight: 7, activeDotWidth: 22, dotSpacing: 6, // raster-ausnahme: Punkte des Prototyps (iPhone 22 × 7)
        dotsBottomInset: Spacing.s4,
        shadowRadius: 22, shadowOffsetY: 20 // raster-ausnahme: Kartenschatten des Prototyps (CSS 44 / 40)
    )

    /// Apple TV.
    public static let tv = CoverflowCaptionMetrics(
        horizontalInset: Spacing.s16, topInset: Spacing.s12,
        lineSpacing: 6, metaSegmentSpacing: 6, // raster-ausnahme: Prototyp der Bühne (B-800), Abstand 6
        dotHeight: 10, activeDotWidth: Spacing.s32, dotSpacing: Spacing.s8, // raster-ausnahme: Punkthöhe 10 (Prototyp)
        dotsBottomInset: Spacing.s4,
        shadowRadius: 35, shadowOffsetY: 30 // raster-ausnahme: Kartenschatten des Prototyps (CSS 70 / 60)
    )

    /// Die Maße der Plattform, für die gebaut wird.
    public static var current: CoverflowCaptionMetrics {
        #if os(tvOS)
        tv
        #else
        touch
        #endif
    }

    /// Alle Werte, die **nicht** auf der Abstandsskala liegen — die benannten Ausnahmen. Ein Test hält sie fest;
    /// kommt ein Wert dazu oder fällt einer weg, muss das bewusst geschehen.
    public var offScaleValues: [String: CGFloat] {
        let all: [String: CGFloat] = [
            "lineSpacing": lineSpacing, "metaSegmentSpacing": metaSegmentSpacing, "dotHeight": dotHeight,
            "activeDotWidth": activeDotWidth, "dotSpacing": dotSpacing,
            "shadowRadius": shadowRadius, "shadowOffsetY": shadowOffsetY,
            "horizontalInset": horizontalInset, "topInset": topInset, "dotsBottomInset": dotsBottomInset
        ]
        return all.filter { !Spacing.isOnScale($0.value) }
    }
}

/// Ein Platz der Bühne, fertig ausgerechnet für genau einen Slide.
public struct CoverflowSlot: Sendable, Equatable {
    /// Index des Slides in der übergebenen Liste.
    public let slideIndex: Int
    /// Signierter Platz relativ zur Mitte: 0 aktiv, negativ links, positiv rechts.
    public let slot: Int
    /// Nur Plätze −2 … +2 sind sichtbar. Alles darüber hinaus parkt unsichtbar und übernimmt beim
    /// Weiterschalten den Umlauf, ohne durch die Bühne zu fliegen.
    public var isVisible: Bool { abs(slot) <= CoverflowStageGeometry.visibleSlotRadius }
    public let xOffset: CGFloat
    public let scale: CGFloat
    /// Drehung um die Hochachse in Grad, in der Vorzeichenkonvention von CSS `rotateY`: Die rechte
    /// Karte dreht sich negativ, die linke positiv, beide mit der Vorderseite zur Mitte.
    public let rotationDegrees: Double
    public let opacity: Double
    /// Anteil einer schwarzen Deckfläche über der Karte. Der Prototyp dunkelt mit CSS `brightness`
    /// ab, das **multipliziert**; SwiftUIs `.brightness` **addiert** und träfe eine andere Farbe.
    /// Eine geclippte schwarze Fläche mit dieser Deckkraft kommt dem Original am nächsten.
    public let dimming: Double
    /// Stapelreihenfolge: aktiv über den Nachbarn, Nachbarn über den äußeren Karten. Nicht
    /// animierbar — der Wechsel springt, wie im Prototyp auch.
    public let zIndex: Double
}

/// **Die Anordnung der Coverflow-Bühne als reine Rechnung** (B-800).
///
/// Die Bühne zeigt fünf Karten, hat aber bis zu zehn Slides (`CatalogHeroSelection.slideLimit`).
/// Der Prototyp rechnet mit exakt fünf und legte bei sechs zwei Karten auf denselben Außenplatz —
/// deshalb ist die Platzverteilung hier eigenständig definiert und getestet, statt aus dem
/// Prototyp übernommen.
public enum CoverflowStageGeometry {
    /// Bis zu diesem Abstand von der Mitte ist eine Karte sichtbar.
    public static let visibleSlotRadius = 2

    /// Verteilt die Slides symmetrisch um den aktiven Index.
    ///
    /// Die Rechnung ist der übliche vorzeichenbehaftete Ringabstand; bei geradem Slide-Zähler fällt
    /// der genau gegenüberliegende Platz auf die **positive** Seite. Daraus ergeben sich genau die
    /// Anordnungen des Plans: 1 Karte → nur aktiv · 2 → aktiv und rechter Nachbar · 3 → −1/0/+1 ·
    /// 4 → −1/0/+1/+2 · 5 → −2 … +2 · 6 → −2 … +2 plus ein unsichtbarer Platz bei +3.
    ///
    /// Gibt eine leere Liste zurück, wenn es nichts zu zeigen gibt oder der aktive Index außerhalb
    /// liegt — die Bühne zeigt dann ihren Platzhalter gleicher Höhe.
    ///
    /// **Mit `reduceMotion` bleibt genau eine Karte übrig**, mittig und aufrecht (Nutzerentscheid
    /// 2026-09-06). Die Zusage lautet „Überblendung ohne Bewegung", und die hält nur, wenn gar
    /// nichts mehr zu verschieben oder zu skalieren ist. Der Entscheid liegt bewusst HIER und nicht
    /// in der Ansicht: Dort müsste jede einzelne Transformation ihn erneut beachten, und die
    /// nächste hinzukommende würde ihn wieder verletzen.
    public static func slots(
        slideCount: Int,
        activeIndex: Int,
        metrics: CoverflowStageMetrics,
        reduceMotion: Bool = false
    ) -> [CoverflowSlot] {
        guard slideCount > 0, (0..<slideCount).contains(activeIndex) else { return [] }

        if reduceMotion {
            return [
                CoverflowSlot(
                    slideIndex: activeIndex,
                    slot: 0,
                    xOffset: 0,
                    scale: 1,
                    rotationDegrees: 0,
                    opacity: 1,
                    dimming: 0,
                    zIndex: 5
                )
            ]
        }

        return (0..<slideCount).map { index in
            let slot = signedSlot(index: index, activeIndex: activeIndex, slideCount: slideCount)
            let appearance = appearance(forSlot: slot)
            return CoverflowSlot(
                slideIndex: index,
                slot: slot,
                xOffset: metrics.xOffset(forSlot: slot),
                scale: appearance.scale,
                rotationDegrees: appearance.rotationDegrees,
                opacity: appearance.opacity,
                dimming: appearance.dimming,
                zIndex: appearance.zIndex
            )
        }
    }

    /// **Welche Slides sichtbar sind — von links nach rechts.**
    ///
    /// Für das Vorwärmen der Plakate: Wer stattdessen die ersten fünf der Liste nimmt, liegt bei
    /// sechs Plätzen falsch. Dort stehen die Indizes 0, 1, 2, 4 und 5 auf der Bühne, während Index 3
    /// unsichtbar geparkt ist — ein Vorwärmen der ersten fünf heizte also genau den geparkten und
    /// ließe die sichtbare Karte am linken Rand leer.
    ///
    /// Ohne Maße, weil die Anordnung der Plätze nicht von ihnen abhängt: Sie bestimmen die Versätze
    /// in Punkten, nicht welcher Slide wo landet.
    public static func visibleSlideIndices(slideCount: Int, activeIndex: Int = 0) -> [Int] {
        guard slideCount > 0, (0..<slideCount).contains(activeIndex) else { return [] }
        return (0..<slideCount)
            .map { (index: $0, slot: signedSlot(index: $0, activeIndex: activeIndex, slideCount: slideCount)) }
            .filter { abs($0.slot) <= visibleSlotRadius }
            .sorted { $0.slot < $1.slot }
            .map(\.index)
    }

    /// Vorzeichenbehafteter Ringabstand zum aktiven Index.
    static func signedSlot(index: Int, activeIndex: Int, slideCount: Int) -> Int {
        let forward = ((index - activeIndex) % slideCount + slideCount) % slideCount
        // Genau die Hälfte bleibt positiv: bei sechs Slides parkt der gegenüberliegende Slide
        // rechts außen bei +3 statt links bei −3. Das hält die Bahn des Umlaufs vorhersehbar.
        return forward * 2 > slideCount ? forward - slideCount : forward
    }

    private struct Appearance {
        let scale: CGFloat
        let rotationDegrees: Double
        let opacity: Double
        let dimming: Double
        let zIndex: Double
    }

    /// Werte des Prototyps je Abstand von der Mitte. Die Drehung folgt der Seite: rechts negativ,
    /// links positiv.
    private static func appearance(forSlot slot: Int) -> Appearance {
        let side = Double(slot.signum())
        switch abs(slot) {
        case 0:
            return Appearance(scale: 1.0, rotationDegrees: 0, opacity: 1.0, dimming: 0, zIndex: 5)
        case 1:
            return Appearance(
                scale: 0.8, rotationDegrees: -side * 26, opacity: 0.9, dimming: 0.28, zIndex: 3
            )
        case 2:
            return Appearance(
                scale: 0.62, rotationDegrees: -side * 34, opacity: 0.55, dimming: 0.45, zIndex: 1
            )
        default:
            // Unsichtbar geparkt: Werte der äußeren Karte, aber ohne Deckkraft. So bleibt der
            // Umlauf-Flug hinter allem und ist nicht zu sehen.
            return Appearance(
                scale: 0.62, rotationDegrees: -side * 34, opacity: 0, dimming: 0.45, zIndex: 0
            )
        }
    }
}
