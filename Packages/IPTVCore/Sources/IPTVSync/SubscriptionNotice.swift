import Foundation
import IPTVModels

/// Was die Oberfläche über die Laufzeit einer Quelle zeigt (B-892). `nil` für alles außer Xtream
/// und ohne bekanntes Datum — **die eine Schranke** für Einstellungen und Quellen-Details. Den Hinweis auf der
/// Startseite gibt es nicht mehr (Nutzerentscheid 2026-12-21).
public struct SubscriptionStatus: Sendable, Equatable {
    public let expiresAt: Date
    public let isTrial: Bool

    public init?(kind: SourceKind, expiresAt: Date?, isTrial: Bool) {
        guard kind == .xtream, let expiresAt else { return nil }
        self.expiresAt = expiresAt
        self.isTrial = isTrial
    }

    /// Ob der Zugang zu `date` abgelaufen ist: `expiresAt` ist erreicht.
    public func isExpired(at date: Date) -> Bool { expiresAt <= date }

    /// Die letzte gültige Sekunde — Grundlage der Datumsanzeige „gültig bis …“. Ein Ablauf um 00:00 Uhr des 31. heißt
    /// „gültig bis zum 30.“; sonst stünde dort ein Tag, an dem der Zugang schon nicht mehr geht.
    public var lastValidMoment: Date { expiresAt.addingTimeInterval(-1) }
}

/// Testzugang-Etikett unabhängig vom Datum: Ein Testzugang ohne Ablaufdatum bleibt ein Testzugang.
public enum SubscriptionTrialLabel {
    public static func shows(kind: SourceKind, isTrial: Bool) -> Bool {
        kind == .xtream && isTrial
    }
}
