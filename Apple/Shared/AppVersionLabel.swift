import Foundation

/// Geteilte Versions-Herleitung für „Über"-Anzeigen (B-525 Task 4): verhaltensgleiche Extraktion
/// aus `SettingsAboutSection.appVersionLabel` (iOS/iPadOS), jetzt zusätzlich von
/// `TVSettingsAboutPane` (tvOS) genutzt — EINE Pflegestelle statt zweier Kopien derselben Logik.
enum AppVersionLabel {
    /// Kombiniert `CFBundleShortVersionString` (Marketing-Version) und `CFBundleVersion` (Build)
    /// zu „<Version> (<Build>)", sofern beide vorhanden und unterschiedlich sind. Fällt auf den
    /// jeweils vorhandenen Einzelwert zurück, zuletzt auf „Unbekannt" (bewusst identisch zum
    /// bisherigen Verhalten — keine Verhaltensänderung durch die Extraktion).
    static func current(bundle: Bundle = .main) -> String {
        let short = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        switch (short, build) {
        case let (short?, build?) where !build.isEmpty && short != build:
            return "\(short) (\(build))"
        case let (short?, _):
            return short
        case let (_, build?):
            return build
        default:
            return String(localized: "Unbekannt")
        }
    }
}
