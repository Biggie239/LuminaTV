import SwiftUI

/// Flache Genre-Motive für die Filmstreifen (B-970): Rakete, Herz, Berge mit Sonne, Wellen, Stern,
/// Geist, Maske, Krone. Ohne Text, ohne fremde Bilder. Gezeichnet in einem Raster von 40 × 60 und
/// auf das Plakat skaliert. `motif` wird in der Motivfarbe gefüllt, `cutout` darüber im Plakatgrund.
public enum GenrePosterArt {
    public static let motifCount = 8
    /// Seitenverhältnis des Plakats (Breite zu Höhe).
    public static let aspectRatio: CGFloat = 40.0 / 60.0 // raster-ausnahme: Plakatformat 2:3 der Illustration

    public struct Drawing {
        public let motif: Path
        public let cutout: Path
    }

    /// Motiv `index` (zyklisch) im Rechteck `rect`.
    public static func drawing(_ index: Int, in rect: CGRect) -> Drawing {
        let slot = ((index % motifCount) + motifCount) % motifCount
        let grid = Grid(rect: rect)
        switch slot {
        case 0: return rocket(grid)
        case 1: return Drawing(motif: heart(grid), cutout: Path())
        case 2: return Drawing(motif: mountains(grid), cutout: Path())
        case 3: return Drawing(motif: waves(grid), cutout: Path())
        case 4: return Drawing(motif: star(grid), cutout: Path())
        case 5: return ghost(grid)
        case 6: return mask(grid)
        default: return Drawing(motif: crown(grid), cutout: Path())
        }
    }

    /// Umrechnung aus dem 40 × 60-Raster in das Plakat.
    private struct Grid {
        let rect: CGRect
        var scale: CGFloat { rect.width / 40 }

        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * scale, y: rect.minY + y * scale)
        }

        func circle(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> Path {
            ellipse(x - radius, y - radius, 2 * radius, 2 * radius)
        }

        func ellipse(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> Path {
            Path(ellipseIn: CGRect(x: rect.minX + x * scale, y: rect.minY + y * scale, width: width * scale, height: height * scale))
        }

        func polygon(_ points: [(CGFloat, CGFloat)]) -> Path {
            var path = Path()
            path.addLines(points.map { point($0.0, $0.1) })
            path.closeSubpath()
            return path
        }
    }

    private static func rocket(_ grid: Grid) -> Drawing {
        var motif = Path()
        motif.move(to: grid.point(20, 11))
        motif.addCurve(to: grid.point(25, 40), control1: grid.point(26, 17), control2: grid.point(27, 30))
        motif.addLine(to: grid.point(15, 40))
        motif.addCurve(to: grid.point(20, 11), control1: grid.point(13, 30), control2: grid.point(14, 17))
        motif.addPath(grid.polygon([(15, 33), (9, 44), (15, 42)]))
        motif.addPath(grid.polygon([(25, 33), (31, 44), (25, 42)]))
        return Drawing(motif: motif, cutout: grid.circle(20, 25, 3))
    }

    private static func heart(_ grid: Grid) -> Path {
        var motif = Path()
        motif.move(to: grid.point(20, 41))
        motif.addCurve(to: grid.point(16.5, 20.5), control1: grid.point(7, 31), control2: grid.point(9, 19))
        motif.addCurve(to: grid.point(20, 24.5), control1: grid.point(18.5, 21), control2: grid.point(20, 23))
        motif.addCurve(to: grid.point(23.5, 20.5), control1: grid.point(20, 23), control2: grid.point(21.5, 21))
        motif.addCurve(to: grid.point(20, 41), control1: grid.point(31, 19), control2: grid.point(33, 31))
        return motif
    }

    private static func mountains(_ grid: Grid) -> Path {
        var motif = grid.circle(28, 17, 4.5)
        motif.addPath(grid.polygon([(3, 47), (15, 26), (21, 35), (27, 28), (37, 47)]))
        return motif
    }

    private static func waves(_ grid: Grid) -> Path {
        var motif = Path()
        for (top, depth) in [(CGFloat(27), CGFloat(4)), (36, 12)] {
            motif.move(to: grid.point(3, top))
            motif.addQuadCurve(to: grid.point(15, top), control: grid.point(9, top - 6))
            motif.addQuadCurve(to: grid.point(27, top), control: grid.point(21, top + 6))
            motif.addQuadCurve(to: grid.point(39, top), control: grid.point(33, top - 6))
            motif.addLine(to: grid.point(39, top + depth))
            motif.addLine(to: grid.point(3, top + depth))
            motif.closeSubpath()
        }
        return motif
    }

    private static func star(_ grid: Grid) -> Path {
        grid.polygon([
            (20, 13), (23.6, 23.6), (34.6, 23.6), (25.6, 30.2), (29, 41),
            (20, 34.4), (11, 41), (14.4, 30.2), (5.4, 23.6), (16.4, 23.6)
        ])
    }

    private static func ghost(_ grid: Grid) -> Drawing {
        var motif = Path()
        motif.move(to: grid.point(11, 45))
        motif.addLine(to: grid.point(11, 25))
        motif.addArc(center: grid.point(20, 25), radius: 9 * grid.scale, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        motif.addLines([grid.point(29, 45), grid.point(25, 41), grid.point(20, 45), grid.point(15, 41)])
        motif.closeSubpath()
        var cutout = grid.circle(16.5, 26, 1.8)
        cutout.addPath(grid.circle(23.5, 26, 1.8))
        return Drawing(motif: motif, cutout: cutout)
    }

    private static func mask(_ grid: Grid) -> Drawing {
        var motif = Path()
        motif.move(to: grid.point(9, 18))
        motif.addLine(to: grid.point(31, 18))
        motif.addLine(to: grid.point(31, 28))
        motif.addCurve(to: grid.point(9, 28), control1: grid.point(31, 45), control2: grid.point(9, 45))
        motif.closeSubpath()
        var cutout = grid.ellipse(13, 23.5, 5, 2.4)
        cutout.addPath(grid.ellipse(22, 23.5, 5, 2.4))
        cutout.addPath(grid.ellipse(15, 32, 10, 2.6))
        return Drawing(motif: motif, cutout: cutout)
    }

    private static func crown(_ grid: Grid) -> Path {
        grid.polygon([(8, 39), (10, 21), (15.5, 29), (20, 17), (24.5, 29), (30, 21), (32, 39)])
    }
}
