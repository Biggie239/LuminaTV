import SwiftUI
import Testing
@testable import IPTVDesignSystem

/// Erscheinungsbild-Wahl (B-460 Phase 7) und die zentrale Vorgabe „Dunkel“ (B-898, Entscheid E10).
@Suite("AppearanceMode — Wahl und Vorgabe")
struct AppearanceModeTests {
    @Test("AppearanceMode.system lässt preferredColorScheme unverändert (nil)")
    func appearanceModeSystemIsNil() {
        #expect(AppearanceMode.system.colorScheme == nil)
    }

    @Test("AppearanceMode.light/dark erzwingen das jeweilige ColorScheme")
    func appearanceModeLightDarkMapDirectly() {
        #expect(AppearanceMode.light.colorScheme == .light)
        #expect(AppearanceMode.dark.colorScheme == .dark)
    }

    @Test("Die zentrale Vorgabe ist Dunkel (E10) und der Speicherschlüssel bleibt „appearanceMode“")
    func appearanceModeDefaultIsDark() {
        #expect(AppearanceMode.defaultMode == .dark)
        #expect(AppearanceMode.defaultMode.colorScheme == .dark)
        // Der Schlüssel ist unverändert, damit gespeicherte Wahlen erhalten bleiben.
        #expect(AppearanceMode.storageKey == "appearanceMode")
    }

    @Test("Eine gespeicherte Wahl bleibt unberührt, auch „System“; ohne Wert oder mit Unbekanntem gilt Dunkel")
    func appearanceModeStoredChoiceWins() {
        for mode in AppearanceMode.allCases {
            #expect(AppearanceMode.resolved(fromRawValue: mode.rawValue) == mode)
        }
        #expect(AppearanceMode.resolved(fromRawValue: "") == .dark)
        #expect(AppearanceMode.resolved(fromRawValue: "unbekannt") == .dark)
    }

    /// Das Verhalten hinter E10 durch den echten Speicher: `@AppStorage` liefert die Vorgabe nur, wenn
    /// unter dem Schlüssel nichts liegt; ein gespeicherter Wert gewinnt.
    @Test("UserDefaults: ohne Eintrag Dunkel, mit gespeichertem „system“ weiter System")
    func appearanceModeThroughUserDefaults() throws {
        let suiteName = "AppearanceModeTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let fresh = defaults.string(forKey: AppearanceMode.storageKey) ?? AppearanceMode.defaultMode.rawValue
        #expect(AppearanceMode.resolved(fromRawValue: fresh) == .dark)

        defaults.set(AppearanceMode.system.rawValue, forKey: AppearanceMode.storageKey)
        let stored = defaults.string(forKey: AppearanceMode.storageKey) ?? AppearanceMode.defaultMode.rawValue
        #expect(AppearanceMode.resolved(fromRawValue: stored) == .system)
    }

    @Test("AppearanceMode.rawValue rundtrippt für alle Fälle (@AppStorage-Kompatibilität)")
    func appearanceModeRawValueRoundtrips() {
        for mode in AppearanceMode.allCases {
            #expect(AppearanceMode(rawValue: mode.rawValue) == mode)
        }
    }
}

#if canImport(UIKit)
import UIKit

/// B-925: Der globale Tint muss je Schema aufgelöst werden, nicht einmal festgeschrieben.
@Suite("DesignTokens.adaptiveAccent — Tint je Trait")
struct AdaptiveAccentTests {
    @Test("Die dynamische Tint-Farbe löst in Hell #A04E00 und in Dunkel #FFB54D auf, wie accent(for:)")
    func adaptiveAccentResolvesPerTrait() {
        let color = UIColor(DesignTokens.adaptiveAccent)
        for scheme in [ColorScheme.light, .dark] {
            let style: UIUserInterfaceStyle = scheme == .dark ? .dark : .light
            let resolved = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
            let expected = UIColor(DesignTokens.accent(for: scheme))
                .resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
            let lhs = Self.rgb(resolved)
            let rhs = Self.rgb(expected)
            #expect(zip(lhs, rhs).allSatisfy { abs($0 - $1) < 0.002 })
        }
        // Hell und Dunkel unterscheiden sich tatsächlich.
        let light = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        let dark = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
        #expect(light != dark)
    }

    private static func rgb(_ color: UIColor) -> [CGFloat] {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return [red, green, blue]
    }
}
#endif
