import CoreGraphics
import SwiftUI

/// Leseregel für Text auf dem Bildauslauf (B-898, Plan 5.2) — eine reine Funktion der Maße.
///
/// Titel und Meta-Zeile stehen im weichen Auslauf des Bildes. Diese Bauart hat früher vier
/// Fehlerrunden gekostet (B-577, B-596, B-727, B-808) und kehrt nur mit dieser harten, getesteten
/// Regel zurück:
/// - An der **Oberkante des Textblocks** deckt der Auslauf mindestens 76 % (dunkel; der Plan nannte 75 %, das reichte für 7,4:1 und 5,0:1 knapp nicht) beziehungsweise
///   85 % (hell), mit „Kontrast erhöhen“ 90 %. An der Unterkante des Bildes sind es 100 %.
/// - Oberhalb des Textblocks läuft der Auslauf über eine weitere Blockhöhe auf 0 aus; der obere Teil
///   des Bildes bleibt unberührt.
/// - Gerechnet wird für den **größten** Textblock (zweizeiliger Titel); der Auslauf ist für alle
///   Folien gleich.
/// - Der ungünstigste Fall ist ein rein weißes Bild im dunklen Modus und ein rein schwarzes im
///   hellen. Der Test rechnet den Kontrast dafür nach.
///
/// `ImageFade` liefert nur die Verlaufsstufen; die Farbe des Auslaufs ist der Boden
/// (`DesignTokens.background(for:)`).
public struct ImageFade: Equatable, Sendable {
    /// Eine Verlaufsstufe: `location` von oben (0) bis zur Unterkante des Bildes (1), `opacity` ist
    /// der Anteil der Bodenfarbe über dem Bild.
    public struct Stop: Equatable, Sendable {
        public let location: CGFloat
        public let opacity: Double
    }

    /// Mindestdeckung an der Oberkante des Textblocks.
    public static func coverageAtTextTop(scheme: ColorScheme, increasedContrast: Bool) -> Double {
        if increasedContrast { return 0.90 }
        return scheme == .dark ? 0.76 : 0.85
    }

    /// Deckung an der Unterkante des Bildes.
    public static let coverageAtBottom: Double = 1

    public let imageHeight: CGFloat
    /// Höhe des größten Textblocks, gemessen von der Unterkante des Bildes bis zu seiner Oberkante.
    public let textBlockHeight: CGFloat
    public let stops: [Stop]

    public init(
        imageHeight: CGFloat,
        textBlockHeight: CGFloat,
        scheme: ColorScheme,
        increasedContrast: Bool = false
    ) {
        let height = max(imageHeight, 1)
        // Ein Textblock höher als das halbe Bild: der Auslauf beginnt am Bildanfang.
        let block = min(max(textBlockHeight, 1), height)
        let textTop = (height - block) / height
        let fadeStart = max((height - 2 * block) / height, 0)
        var stops: [Stop] = []
        if fadeStart > 0 { stops.append(Stop(location: 0, opacity: 0)) }
        stops.append(Stop(location: fadeStart, opacity: fadeStart == textTop ? Self.coverage(scheme, increasedContrast) : 0))
        if textTop > fadeStart {
            stops.append(Stop(location: textTop, opacity: Self.coverage(scheme, increasedContrast)))
        }
        stops.append(Stop(location: 1, opacity: Self.coverageAtBottom))
        self.imageHeight = height
        self.textBlockHeight = block
        self.stops = stops
    }

    // MARK: - Szenenbild: nur ein Fußband (B-998)

    /// **Fußband unter einem Szenenbild mit Text darauf** (B-998, Nutzerentscheid 2026-12-20): Über dem Band bleibt
    /// das Bild unberührt, im Band läuft es als S-Kurve in den Boden: Oben und unten ohne Knick, damit es weder am
    /// Bandanfang noch am Fuß eine Kante gibt (Messtest `theSceneFadesIntoTheFloorAtTheFootWithoutAHardEdge`).
    /// Lesbar macht den Text dort der Lichthof (`TextHalo`), nicht mehr eine Deckung des Bildes.
    public init(imageHeight: CGFloat, footBand: CGFloat) {
        let height = max(imageHeight, 1)
        let band = min(max(footBand, 1), height)
        let start = (height - band) / height
        var stops: [Stop] = []
        if start > 0 { stops.append(Stop(location: 0, opacity: 0)) }
        for step in 0...Self.easedSteps {
            let progress = CGFloat(step) / CGFloat(Self.easedSteps)
            stops.append(Stop(location: start + (1 - start) * progress, opacity: Self.eased(Double(progress))))
        }
        self.imageHeight = height
        self.textBlockHeight = band
        self.stops = stops
    }

    // MARK: - Kinobühne: dunkler Grund unter dem Infoblock

    /// Größte Deckung des Schattens hinter dem Infoblock auf einem Bild der Kinobühne: für ein rein weißes Bild und
    /// solange noch nicht gemessen ist; sonst genügt weniger (`StageSceneScrim`). Weiße Schrift steht damit
    /// selbst auf einem rein weißen Bild bei rund 9:1; mit „Kontrast erhöhen“ dichter.
    public static func stageScrimCoverage(increasedContrast: Bool) -> Double {
        increasedContrast ? 0.85 : 0.72
    }

    /// **Dunkler Grund unter dem Text eines Szenenbilds** (Kinobühne, Nutzerentscheid 2026-12-21): Oben bleibt das Bild
    /// unberührt, `runUp` über der Textoberkante beginnt eine S-Kurve, die genau an der Textoberkante `coverage`
    /// erreicht und bis zum Fuß hält. Die Farbe ist der dunkle Boden der Bühne.
    /// `bottomCoverage`: Ab der Textoberkante steigt die Deckung mit einer zweiten S-Kurve auf diesen Wert an der
    /// Unterkante des Bildes (Plakat: 100 %, weil es über dem Fuß der Bühne endet) — beide Kurven enden flach, ohne
    /// Knick. Ohne Angabe bleibt sie bis zum Fuß gleich.
    public init(imageHeight: CGFloat, scrimTextTop: CGFloat, runUp: CGFloat, coverage: Double, bottomCoverage: Double? = nil) {
        let height = max(imageHeight, 1)
        let textTop = min(max(scrimTextTop, 0), height)
        let start = max(textTop - max(runUp, 0), 0)
        let bottom = max(bottomCoverage ?? coverage, coverage)
        // Liegt die Textoberkante am Bildfuß, führt schon die erste Kurve auf die Deckung am Fuß.
        let firstTarget = textTop >= height - 1 ? bottom : coverage
        var stops: [Stop] = []
        if start > 0 { stops.append(Stop(location: 0, opacity: 0)) }
        stops += Self.easedStops(from: start, to: textTop, low: 0, high: firstTarget, height: height)
        if firstTarget < bottom {
            stops += Self.easedStops(from: textTop, to: height, low: coverage, high: bottom, height: height)
                .dropFirst()
        } else {
            stops.append(Stop(location: 1, opacity: firstTarget))
        }
        self.imageHeight = height
        self.textBlockHeight = height - textTop
        self.stops = stops
    }

    /// S-Kurve von `low` bei `from` auf `high` bei `to` (in pt), flach an beiden Enden. Ohne Weg nur der Endwert.
    static func easedStops(from: CGFloat, to: CGFloat, low: Double, high: Double, height: CGFloat) -> [Stop] {
        guard to > from else { return [Stop(location: to / height, opacity: high)] }
        return (0...easedSteps).map { step in
            let progress = CGFloat(step) / CGFloat(easedSteps)
            return Stop(location: (from + (to - from) * progress) / height, opacity: low + (high - low) * eased(Double(progress)))
        }
    }

    // MARK: - Plakat: kurzer, weicher Auslauf (B-992)

    /// Anteil der Bildhöhe, um den der Titelblock höchstens in den Plakatfuß rückt.
    static let posterOverlapShare: CGFloat = 0.1
    /// Weg des Auslaufs über der Oberkante des Titelblocks, gemessen an dessen Überlappung.
    static let posterRunUpFactor: CGFloat = 1.75
    /// Zahl der Verlaufsstücke, mit denen die S-Kurve nachgezeichnet wird (kein sichtbarer Knick).
    private static let easedSteps = 16

    /// **Überlappung von Titelblock und Plakatfuß:** ein Zehntel der Bildhöhe, höchstens 56, auf dem 4er-Raster.
    /// `clearance` ist das Band für Statusleiste und Knöpfe; der Titelblock rückt nie hinein.
    public static func posterTitleOverlap(imageHeight: CGFloat, clearance: CGFloat = 0) -> CGFloat {
        let limit = min(imageHeight * posterOverlapShare, Spacing.s48 + Spacing.s8, imageHeight - max(clearance, 0))
        return max((limit / Spacing.s4).rounded(.down) * Spacing.s4, 0)
    }

    /// **Auslauf unter einem Plakat:** Die Deckung steigt als S-Kurve ohne Knick von 0 auf 100 %. Sie erreicht die
    /// Mindestdeckung der Leseregel genau an der Oberkante des Titelblocks (`titleOverlap` über dem Fuß) und ist
    /// noch im Titelblock vollständig. Das Plakat bleibt bis kurz über dem Titel unberührt.
    public init(
        posterHeight: CGFloat, titleOverlap: CGFloat, scheme: ColorScheme, increasedContrast: Bool = false
    ) {
        let height = max(posterHeight, 1)
        let overlap = min(max(titleOverlap, 1), height / 4)
        let textTop = height - overlap
        let runUp = overlap * Self.posterRunUpFactor
        let required = Self.coverage(scheme, increasedContrast)
        // Die Kurve endet spätestens am Fuß des Bildes.
        let length = min(runUp / Self.easedPosition(of: required), runUp + overlap)
        let start = textTop - runUp
        var stops = [Stop(location: 0, opacity: 0)]
        for step in 0...Self.easedSteps {
            let progress = CGFloat(step) / CGFloat(Self.easedSteps)
            stops.append(Stop(location: (start + length * progress) / height, opacity: Self.eased(Double(progress))))
        }
        // Die Stufe an der Textoberkante steht ausdrücklich da: Zwischen zwei Kurvenpunkten läge die Deckung darunter.
        let textStop = Stop(location: textTop / height, opacity: required)
        stops.removeAll { abs($0.location - textStop.location) < 1e-6 }
        stops.append(textStop)
        stops.sort { $0.location < $1.location }
        stops.append(Stop(location: 1, opacity: Self.coverageAtBottom))
        self.imageHeight = height
        self.textBlockHeight = overlap
        self.stops = stops
    }

    /// S-Kurve mit waagerechtem Anfang und Ende.
    private static func eased(_ progress: Double) -> Double { progress * progress * (3 - 2 * progress) }

    /// Umkehrung der S-Kurve: an welcher Stelle (0–1) sie `coverage` erreicht.
    private static func easedPosition(of coverage: Double) -> CGFloat {
        CGFloat(0.5 - sin(asin(1 - 2 * min(max(coverage, 0.01), 1)) / 3))
    }

    private static func coverage(_ scheme: ColorScheme, _ increasedContrast: Bool) -> Double {
        coverageAtTextTop(scheme: scheme, increasedContrast: increasedContrast)
    }

    /// Deckung an einer Stelle (0 oben, 1 unten), linear zwischen den Stufen.
    public func coverage(at location: CGFloat) -> Double {
        let clamped = min(max(location, 0), 1)
        guard let first = stops.first, let last = stops.last else { return 0 }
        if clamped <= first.location { return first.opacity }
        if clamped >= last.location { return last.opacity }
        for (lower, upper) in zip(stops, stops.dropFirst()) where clamped <= upper.location {
            let span = upper.location - lower.location
            guard span > 0 else { return upper.opacity }
            let fraction = Double((clamped - lower.location) / span)
            return lower.opacity + (upper.opacity - lower.opacity) * fraction
        }
        return last.opacity
    }

    /// Dieselben Stufen als SwiftUI-Verlauf in der gegebenen Farbe (Bodenfarbe der Seite).
    public func gradient(color: Color) -> LinearGradient {
        LinearGradient(
            stops: stops.map { Gradient.Stop(color: color.opacity($0.opacity), location: $0.location) },
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

// MARK: - Lichthof (B-998)

/// **Der Lichthof um Text auf einem Szenenbild** (B-998, Nutzerentscheid 2026-12-20): mehrere weiche Schatten in der
/// Bodenfarbe um jede Zeile, statt das Bild abzudecken. Gilt in beiden Modi und auch bei „Kontrast erhöhen“; die
/// Lesbarkeit auf sehr unruhigen oder mittelhellen Bildern ist damit nicht mehr rechnerisch zugesichert, dieses
/// Restrisiko trägt der Nutzer. Die Werte stehen hier, weil diese Datei die Zahlen der Leseregel trägt.
public enum TextHalo {
    /// Eine Schattenlage: Radius in pt (wächst mit der Schrift) und Deckung der Bodenfarbe.
    public struct Layer: Equatable, Sendable {
        public let radius: CGFloat
        public let opacity: Double
    }

    /// iPhone und iPad: innen dicht, außen weit, damit die Buchstabenkanten auch auf hellen Kanten im Bild stehen.
    public static let touch: [Layer] = [
        Layer(radius: 2, opacity: 1), Layer(radius: 6, opacity: 1), Layer(radius: 14, opacity: 0.9)
    ]

    /// Apple TV: dieselbe Form für die gut doppelt so große Schrift aus 3 m Abstand.
    public static let tv: [Layer] = [
        Layer(radius: 4, opacity: 1), Layer(radius: 12, opacity: 1), Layer(radius: 28, opacity: 0.9)
    ]

    /// Die Lagen der Plattform.
    public static var current: [Layer] {
        #if os(tvOS)
        tv
        #else
        touch
        #endif
    }
}
