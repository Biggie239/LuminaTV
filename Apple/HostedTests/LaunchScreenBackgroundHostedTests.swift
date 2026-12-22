import Foundation
import Testing
import UIKit

/// B-952: Das System-Startbild darf nicht leer sein (reinweißer System-Blitz vor dem Splash),
/// sondern verweist per `UILaunchScreen.UIColorName` auf den adaptiven Leinwand-Boden
/// (`#F6F4F0` hell / `#15120F` dunkel).
@Suite struct LaunchScreenBackgroundHostedTests {

    @Test func infoPlistConfiguresLaunchScreenBackgroundColor() throws {
        let launchScreen = try #require(
            Bundle.main.object(forInfoDictionaryKey: "UILaunchScreen") as? [String: Any],
            "UILaunchScreen fehlt in Info.plist."
        )
        let colorName = try #require(
            launchScreen["UIColorName"] as? String,
            "UILaunchScreen.UIColorName fehlt in Info.plist."
        )
        #expect(colorName == "LaunchScreenBackground")
    }

    @Test func launchScreenBackgroundColorMatchesLeinwandLightAndDark() throws {
        let baseColor = try #require(
            UIColor(named: "LaunchScreenBackground", in: .main, compatibleWith: nil),
            "Color Set LaunchScreenBackground fehlt im App-Bundle."
        )

        let lightColor = baseColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light))
        let darkColor = baseColor.resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))

        // Exakte sRGB-Werte aus DesignTokens.background(for:): #F6F4F0 (hell) und #15120F (dunkel).
        try expectSRGB(lightColor, red: 0xF6, green: 0xF4, blue: 0xF0)
        try expectSRGB(darkColor, red: 0x15, green: 0x12, blue: 0x0F)
    }

    private func expectSRGB(_ color: UIColor, red: Int, green: Int, blue: Int) throws {
        let srgb = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let converted = try #require(color.cgColor.converted(to: srgb, intent: .defaultIntent, options: nil))
        let components = try #require(converted.components)
        #expect(components.count >= 3)

        let actualRed = Int((components[0] * 255).rounded())
        let actualGreen = Int((components[1] * 255).rounded())
        let actualBlue = Int((components[2] * 255).rounded())

        #expect(actualRed == red)
        #expect(actualGreen == green)
        #expect(actualBlue == blue)
    }
}
