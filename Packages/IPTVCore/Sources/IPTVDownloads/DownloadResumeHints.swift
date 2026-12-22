import Foundation
import IPTVModels

/// Ob eine Download-Antwort Teilabrufe und einen Datei-Fingerabdruck anbietet (B-735 / B-740).
///
/// **Kostenlos und ohne Zusatzanfrage:** Beides steht in den Köpfen, die jeder Transfer ohnehin
/// empfängt. Die Werte selbst — ETag, Zeitstempel, Accept-Ranges — verlassen diese Auswertung
/// nicht; nach außen gehen nur Wahrheitswerte (ADR 0002).
public struct DownloadResumeHints: Sendable, Equatable {
    /// `Accept-Ranges: bytes` — der Anbieter liefert auf Anfrage einen Ausschnitt.
    public let supportsPartialRequests: Bool
    /// Ein `ETag` ist da und nicht leer.
    public let hasEntityTag: Bool
    /// Ein `Last-Modified` ist da und nicht leer.
    public let hasLastModified: Bool

    public var hasFingerprint: Bool { hasEntityTag || hasLastModified }

    /// iOS erzeugt einen Fortsetzungsblock nur mit Prüfwert (`ETag` oder `Last-Modified`) **und**
    /// `Accept-Ranges: bytes` (Messung 2026-11-02, Testanbieter A sendet nichts davon).
    public var allowsResuming: Bool { hasFingerprint && supportsPartialRequests }

    public init(supportsPartialRequests: Bool, hasEntityTag: Bool, hasLastModified: Bool) {
        self.supportsPartialRequests = supportsPartialRequests
        self.hasEntityTag = hasEntityTag
        self.hasLastModified = hasLastModified
    }

    public init(http: HTTPURLResponse) {
        let acceptRanges = http.value(forHTTPHeaderField: "Accept-Ranges")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        supportsPartialRequests = acceptRanges?.contains("bytes") == true
            && acceptRanges != "none"
        hasEntityTag = Self.isPresent(http.value(forHTTPHeaderField: "ETag"))
        hasLastModified = Self.isPresent(http.value(forHTTPHeaderField: "Last-Modified"))
    }

    private static func isPresent(_ value: String?) -> Bool {
        guard let value else { return false }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
