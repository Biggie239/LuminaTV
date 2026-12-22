import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-898 R10a-4 (Hosted): Der Nebenknopf (`.leinwandSecondary`) wird **über die Umgebung** gesperrt — ein
/// übergeordnetes `.disabled(true)`, wie es das Blatt der PIN-Eingabe setzt —, nicht über ein Argument am Knopf.
/// Der Beleg ist das gerenderte Bild: Der kräftigste Pixel der Beschriftung liegt im aktiven Fall auf „Text primär“
/// und im gesperrten Fall auf „Text tertiär“. Bei ignoriertem `isEnabled` fielen beide Bilder zusammen.
@Suite @MainActor struct SecondaryButtonDisabledHostedTests {
    private func rgba(_ color: Color, _ scheme: ColorScheme) -> [CGFloat] {
        let ui = UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light))
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        ui.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return [red, green, blue]
    }

    private func distance(_ lhs: [CGFloat], _ rhs: [CGFloat]) -> CGFloat {
        zip(lhs, rhs).map { ($0 - $1) * ($0 - $1) }.reduce(0, +).squareRoot()
    }

    /// Rendert den Knopf, optional unter einem übergeordneten `.disabled(true)`, und liefert die Farbe des Pixels, der
    /// am weitesten von der Fläche des Knopfes (`chipFill`) entfernt liegt — den Kern der Beschriftung.
    private func labelPixel(parentDisabled: Bool, scheme: ColorScheme) throws -> [CGFloat] {
        let button = Button {} label: { Text("Abbrechen").fontWeight(.heavy) }
            .buttonStyle(.leinwandSecondary)
        let root = VStack { button }
            .disabled(parentDisabled)
            .environment(\.colorScheme, scheme)
            .environment(\.horizontalSizeClass, .compact)
            .padding(8)
        let renderer = ImageRenderer(content: root)
        renderer.scale = 3
        let image = try #require(renderer.uiImage?.cgImage)
        let width = image.width, height = image.height
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        // Der Kontext besitzt seinen Puffer selbst (`data: nil`): Ein aus einem Array abgeleiteter Zeiger gälte nur
        // für den Initialisierungsaufruf, gezeichnet wird aber erst danach.
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let buffer = try #require(context.data)
        let data = Array(UnsafeBufferPointer(
            start: buffer.assumingMemoryBound(to: UInt8.self), count: context.bytesPerRow * height
        ))
        let fill = rgba(DesignTokens.chipFill(for: scheme), scheme)
        var best: [CGFloat] = fill
        var bestDistance: CGFloat = 0
        for index in stride(from: 0, to: data.count, by: 4) where data[index + 3] == 255 {
            let pixel = (0..<3).map { CGFloat(data[index + $0]) / 255 }
            let value = distance(pixel, fill)
            if value > bestDistance { bestDistance = value; best = pixel }
        }
        return best
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func theParentsDisabledStateDimsTheLabelRole(scheme: ColorScheme) throws {
        let active = try labelPixel(parentDisabled: false, scheme: scheme)
        let locked = try labelPixel(parentDisabled: true, scheme: scheme)
        let primary = rgba(DesignTokens.primaryText(for: scheme), scheme)
        let tertiary = rgba(DesignTokens.tertiaryText(for: scheme), scheme)
        #expect(distance(active, primary) < distance(active, tertiary), "aktiv trägt nicht Text primär (\(scheme))")
        #expect(distance(locked, tertiary) < distance(locked, primary), "gesperrt trägt nicht Text tertiär (\(scheme))")
        #expect(distance(active, locked) > 0.1, "aktiv und gesperrt sehen gleich aus (\(scheme))")
    }
}
#endif
