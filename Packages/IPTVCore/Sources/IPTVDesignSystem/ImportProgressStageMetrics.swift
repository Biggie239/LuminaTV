import CoreGraphics

/// Vertikale Maße der iPhone-/iPad-Import-Bühne (`PhoneImportProgressScreen`, B-970 / B-1004).
///
/// Hängt ausschließlich an der gemessenen nutzbaren Höhe der Fläche (`containerHeight`, innerhalb
/// der Sicherheitsränder), nie am Gerätetyp oder an der Ausrichtung. Dadurch reagiert die Bühne
/// gleichermaßen auf das aufgeklappte iPhone Duo im Querformat, flache Split-View-Fenster,
/// kleinere iPhones und große Hochformat-Flächen — ohne Rückkopplung bei Phasenwechseln zwischen
/// einem und zwei Aktionsknöpfen.
public struct ImportProgressStageMetrics: Equatable, Sendable {
    /// Ab dieser freien Gesamthöhe gilt die reguläre Bühne; darunter ziehen Ring und Abstände
    /// zusammen, damit Ring, Stufenraster und Hinweistext über der Aktionsleiste ohne Beschnitt
    /// mittig stehen bleiben.
    public static let compactHeightThreshold: CGFloat = 700 // raster-ausnahme: Höhenschwelle der Import-Bühne (B-1004)
    /// Regulärer Durchmesser des Fortschrittsrings auf iPhone und iPad.
    public static let regularRingSize: CGFloat = 150 // raster-ausnahme: Ringdurchmesser der Import-Bühne (R10a-7, B-970)
    /// Kompakter Durchmesser des Fortschrittsrings bei flachen Fenstern.
    public static let compactRingSize: CGFloat = 120 // raster-ausnahme: kompakter Ringdurchmesser bei flachem Fenster (B-1004)

    public let isCompactHeight: Bool
    public let ringSize: CGFloat
    public let wordmarkTop: CGFloat
    public let queuePositionTop: CGFloat
    public let titleTopWithoutQueue: CGFloat
    public let titleTopWithQueue: CGFloat
    public let nameTop: CGFloat
    public let countTop: CGFloat
    public let stageGridTop: CGFloat
    public let footerTop: CGFloat
    public let verticalInset: CGFloat
    public let actionsVerticalInset: CGFloat

    /// Nicht gemessene, nicht endliche oder nicht positive Höhen gelten als regulär (wie `WindowShape`).
    public init(containerHeight: CGFloat) {
        let compact = containerHeight.isFinite && containerHeight > 0 && containerHeight < Self.compactHeightThreshold
        self.isCompactHeight = compact
        self.ringSize = compact ? Self.compactRingSize : Self.regularRingSize
        self.wordmarkTop = compact ? Spacing.s8 : Spacing.s12
        self.queuePositionTop = compact ? Spacing.s16 : Spacing.s24
        self.titleTopWithoutQueue = compact ? Spacing.s20 : Spacing.s32
        self.titleTopWithQueue = Spacing.s8
        self.nameTop = compact ? Spacing.s4 : Spacing.s8
        self.countTop = Spacing.s4
        self.stageGridTop = compact ? Spacing.s16 : Spacing.s20
        self.footerTop = compact ? Spacing.s16 : Spacing.s24
        self.verticalInset = compact ? Spacing.s16 : Spacing.s24
        self.actionsVerticalInset = compact ? Spacing.s12 : Spacing.s16
    }

    public func titleTop(hasQueuePosition: Bool) -> CGFloat {
        hasQueuePosition ? titleTopWithQueue : titleTopWithoutQueue
    }

    /// Maximale Breite des Stufenrasters: Bei Standardschrift darf das Raster die freie Breite nutzen,
    /// damit zwei Kapseln auf breiten Fenstern (iPhone Duo aufgeklappt, iPad) tatsächlich als 2×2
    /// nebeneinander stehen (`EqualColumnsLayout` zieht sich selbst auf die gebrauchte Breite zusammen).
    /// Bei Bedienungshilfen-Schrift bleibt die einspaltige Liste auf die Lesebreite begrenzt.
    public static func stageGridMaxWidth(isAccessibilitySize: Bool) -> CGFloat? {
        isAccessibilitySize ? StatePanelMetrics.readingWidth : nil
    }

    /// Alle Abstände und Ränder dieser Messung; ein Test hält sie auf der Abstandsskala.
    public var spacings: [CGFloat] {
        [
            wordmarkTop, queuePositionTop, titleTopWithoutQueue, titleTopWithQueue,
            nameTop, countTop, stageGridTop, footerTop, verticalInset, actionsVerticalInset
        ]
    }
}
