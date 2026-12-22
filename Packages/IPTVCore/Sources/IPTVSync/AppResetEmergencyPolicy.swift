import Foundation

/// Was das Notlöschen (B-886) behält und was es zusätzlich löscht. Steht im Marker, sobald der
/// Nutzer bestätigt hat: Ein Absturz mitten im Notlöschen wird beim nächsten Start mit **dieser**
/// Policy fortgesetzt, nicht mit einer neu abgeleiteten.
public struct AppResetEmergencyPolicy: Sendable, Equatable, Codable {
    /// `icloud.syncDisabled` bleibt auf `true` stehen (F1). `false` heißt Werkszustand: Domain
    /// ganz leer, der Abgleich ist wieder an (F2).
    public var keepsCloudSyncDisabled: Bool
    /// Jugendschutz-PIN samt Sperrliste fällt als letzter Löschschritt.
    public var deletesParentalControl: Bool

    public init(keepsCloudSyncDisabled: Bool, deletesParentalControl: Bool) {
        self.keepsCloudSyncDisabled = keepsCloudSyncDisabled
        self.deletesParentalControl = deletesParentalControl
    }

    /// Policy für einen unterbrochenen Lauf mit lesbarem Zettel. Der Abgleich bleibt aus (F1);
    /// die PIN folgt dem Plan des Laufs — `nil` ist der Altmarker, dessen Folge den Schritt nicht
    /// kennt, ferngesteuerte Läufe lassen die PIN stehen (ADR 0010).
    public static func forInterruptedRun(scope: AppResetScope?) -> AppResetEmergencyPolicy {
        AppResetEmergencyPolicy(
            keepsCloudSyncDisabled: true,
            deletesParentalControl: AppResetPlan.steps(for: scope).contains(.deleteParentalControl)
        )
    }

    /// Unlesbarer Zettel, Scope unbekannt: Werkszustand (F2), PIN und Sperrliste fallen zuletzt.
    public static let unreadableMarker = AppResetEmergencyPolicy(
        keepsCloudSyncDisabled: false, deletesParentalControl: true
    )
}
