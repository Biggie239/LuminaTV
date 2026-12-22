import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-898 R10 E8b: `SettingsActionRowLabel` liest `isEnabled` aus der Umgebung. Frei steht der Titel in
/// Text primär und das zerstörerische Zeichen in Statusrot; gesperrt (übergeordnetes `.disabled(true)`) stehen Titel und
/// vorderes Zeichen — auch das Statusrot — in Text tertiär. Belegt am gerenderten Bild, nicht nur an der Farbfunktion.
@Suite @MainActor struct SettingsActionRowDisabledHostedTests {
    private func rgb(_ color: Color, _ scheme: ColorScheme) -> [CGFloat] {
        let ui = UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light))
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        ui.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return [red, green, blue]
    }

    private func distance(_ lhs: [CGFloat], _ rhs: [CGFloat]) -> CGFloat {
        zip(lhs, rhs).map { ($0 - $1) * ($0 - $1) }.reduce(0, +).squareRoot()
    }

    /// Alle vollständig deckenden Pixel des gerenderten Inhalts (Kern der Schrift bzw. des Zeichens).
    private func opaquePixels(_ content: some View, scheme: ColorScheme) throws -> [[CGFloat]] {
        let root = content
            .environment(\.colorScheme, scheme)
            .padding(8)
        let renderer = ImageRenderer(content: root)
        renderer.scale = 3
        let image = try #require(renderer.uiImage?.cgImage)
        let width = image.width, height = image.height
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let buffer = try #require(context.data)
        let data = Array(UnsafeBufferPointer(
            start: buffer.assumingMemoryBound(to: UInt8.self), count: context.bytesPerRow * height
        ))
        var pixels: [[CGFloat]] = []
        for index in stride(from: 0, to: data.count, by: 4) where data[index + 3] == 255 {
            pixels.append((0..<3).map { CGFloat(data[index + $0]) / 255 })
        }
        return pixels
    }

    /// Ist mindestens ein Kernpixel der erwarteten Farbe nahe (Antialiasing färbt Ränder, nicht den Kern)?
    private func contains(_ pixels: [[CGFloat]], near color: [CGFloat]) -> Bool {
        pixels.contains { distance($0, color) < 0.06 }
    }

    private func row(destructive: Bool, disabled: Bool) -> some View {
        SettingsActionRowLabel(
            title: "Löschen", leadingSymbol: "trash.fill", isDestructive: destructive
        )
        .font(.system(size: 28, weight: .heavy))
        .disabled(disabled)
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func enabledNeutralRowIsPrimary(scheme: ColorScheme) throws {
        let pixels = try opaquePixels(row(destructive: false, disabled: false), scheme: scheme)
        #expect(contains(pixels, near: rgb(DesignTokens.primaryText(for: scheme), scheme)))
        #expect(!contains(pixels, near: rgb(DesignTokens.tertiaryText(for: scheme), scheme)))
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func disabledRowIsTertiaryIncludingDestructiveSymbol(scheme: ColorScheme) throws {
        for destructive in [false, true] {
            let pixels = try opaquePixels(row(destructive: destructive, disabled: true), scheme: scheme)
            #expect(contains(pixels, near: rgb(DesignTokens.tertiaryText(for: scheme), scheme)))
            #expect(!contains(pixels, near: rgb(DesignTokens.primaryText(for: scheme), scheme)))
            #expect(!contains(pixels, near: rgb(DesignTokens.statusRed(for: scheme), scheme)))
        }
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func enabledDestructiveSymbolIsStatusRedTitleStaysPrimary(scheme: ColorScheme) throws {
        let pixels = try opaquePixels(row(destructive: true, disabled: false), scheme: scheme)
        #expect(contains(pixels, near: rgb(DesignTokens.statusRed(for: scheme), scheme)))
        #expect(contains(pixels, near: rgb(DesignTokens.primaryText(for: scheme), scheme)))
    }

    /// Ein laufender Vorgang („Verbinden“) bleibt auch gesperrt lesbar: Titel in Text primär (einzige Ausnahme von P2-7).
    @Test(arguments: [ColorScheme.light, .dark])
    func workingRowStaysPrimaryWhileDisabled(scheme: ColorScheme) throws {
        let content = SettingsActionRowLabel(title: "Schlüssel wird geprüft…", isWorking: true)
            .font(.system(size: 28, weight: .heavy))
            .disabled(true)
        let pixels = try opaquePixels(content, scheme: scheme)
        #expect(contains(pixels, near: rgb(DesignTokens.primaryText(for: scheme), scheme)))
        #expect(!contains(pixels, near: rgb(DesignTokens.tertiaryText(for: scheme), scheme)))
    }

    @Test func colorFunctionsFollowIsEnabled() {
        for scheme in [ColorScheme.light, .dark] {
            #expect(SettingsActionRowLabel.titleColor(isEnabled: true, scheme: scheme) == DesignTokens.primaryText(for: scheme))
            #expect(SettingsActionRowLabel.titleColor(isEnabled: false, scheme: scheme) == DesignTokens.tertiaryText(for: scheme))
            #expect(SettingsActionRowLabel.leadingSymbolColor(isEnabled: false, isDestructive: true, scheme: scheme) == DesignTokens.tertiaryText(for: scheme))
            #expect(SettingsActionRowLabel.leadingSymbolColor(isEnabled: true, isDestructive: true, scheme: scheme) == DesignTokens.statusRed(for: scheme))
        }
    }
}
#endif
