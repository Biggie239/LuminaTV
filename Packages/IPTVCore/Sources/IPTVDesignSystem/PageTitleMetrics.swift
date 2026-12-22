import CoreGraphics

/// Maße des Seitentitels im Inhalt (B-898 R7a, Plan 8): reine Rechnung ohne Rendering.
///
/// Der Titel ist die erste Zeile des scrollenden Inhalts, linksbündig auf der Randlinie des Rasters
/// (`GridMetrics.margin`, nach **Fensterbreite**, nie nach Size Class oder Gerät). Er trägt weder
/// Fläche noch Anhängsel; die Systemleiste darüber zeichnet nur Glasknöpfe.
public struct PageTitleMetrics: Equatable, Sendable {
    /// Wurzelseiten (Tab-Seiten) und gepushte Seiten tragen beide die Rolle Seitentitel; gepushte
    /// Seiten mit langen Namen schrumpfen bis 80 % (trifft die heutigen 28 pt der Einstellungsseiten).
    public enum PageKind: Equatable, Sendable {
        case root
        case pushed
    }

    public let kind: PageKind
    public let grid: GridMetrics

    public init(windowWidth: CGFloat, kind: PageKind = .root, isTV: Bool = false) {
        self.kind = kind
        self.grid = GridMetrics(windowWidth: windowWidth, isTV: isTV)
    }

    /// Randlinie: links und rechts, aus dem Raster.
    public var horizontalMargin: CGFloat { grid.margin }

    /// Abstand zwischen Systemleiste und Titel.
    public var topSpacing: CGFloat {
        switch grid.widthClass {
        case .s: Spacing.s8
        case .m, .l, .xl: Spacing.s16
        case .tv: Spacing.s32
        }
    }

    /// Abstand zwischen Titel und dem nächsten Element.
    public var bottomSpacing: CGFloat {
        switch grid.widthClass {
        case .s: Spacing.s12
        case .m, .l, .xl: Spacing.s16
        case .tv: Spacing.s24
        }
    }

    /// Titel dürfen zwei Zeilen haben (Anbieternamen sind lang); weiter wird geschrumpft.
    public static let lineLimit = 2

    /// Der Titel schrumpft bis auf diesen Anteil seiner Größe, bevor er auslässt (wie `TextRole.display`).
    public static let minimumScaleFactor: CGFloat = TextRole.displayMinimumScaleFactor

    /// Rolle des Titels: wurzel- wie gepusht `pageTitle`.
    public var role: TextRole { .pageTitle }
}
