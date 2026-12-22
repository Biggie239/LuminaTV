import CoreGraphics
import SwiftUI

/// Helligkeitsklasse eines Senderlogos (B-900) — entscheidet, ob hinter dem Logo ein Plättchen
/// stehen muss, damit das Logo überhaupt sichtbar ist (R8a-1: sonst steht es frei auf dem Boden).
///
/// **Der Befund dahinter** (Messung 2026-11-18): Rund
/// 7 % der kleinen Logos von Testanbieter A sind weiß auf durchsichtigem Grund. Sie sind für dunkle
/// Fernseh-Oberflächen gemacht und verschwinden auf unserer hellen Kachel vollständig — für den
/// Nutzer sieht das aus wie ein fehlendes Logo. Der Spiegelfall (schwarz auf durchsichtig im
/// Dunkelmodus) wird mitbehandelt (Nutzerentscheid 2026-11-18).
///
/// **Deckende Logos sind nie betroffen**: Sie bringen ihren eigenen Hintergrund mit. Deshalb
/// verlangt jede andere Klasse als `.neutral` einen merklichen durchsichtigen Anteil.
public enum ChannelLogoTone: Equatable, Sendable {
    /// Bunt, deckend oder gemischt — die normale Kachel passt.
    case neutral
    /// Fast nur helle Pixel auf durchsichtigem Grund.
    case lightOnClear
    /// Fast nur dunkle Pixel auf durchsichtigem Grund.
    case darkOnClear

    /// Kantenlänge des Abbilds, auf dem gemessen wird. Klein genug, dass die Messung je Logo
    /// vernachlässigbar ist (576 Pixel), groß genug für eine stabile Verteilung.
    static let sampleEdge = 24
    /// Unterhalb dieser Deckkraft gilt ein Pixel als durchsichtig (0…255).
    static let clearAlpha: UInt8 = 32
    /// Mindestanteil durchsichtiger Pixel, damit die Kachel überhaupt durchscheint.
    static let minimumClearShare = 0.15
    /// Ab dieser relativen Leuchtdichte (0…1) gilt ein Pixel als hell, darunter des Gegenstücks
    /// als dunkel.
    static let lightLuminance = 0.80
    static let darkLuminance = 0.20
    /// Anteil der sichtbaren Deckkraft, der hell bzw. dunkel **und auf dem Plättchen besser zu sehen als
    /// auf dem Boden** sein muss. Hoch angesetzt: Ein falscher Treffer gäbe einem bunten Logo eine
    /// fremde Kachel — schlimmer als ein seltener verfehlter Fall.
    static let dominantShare = 0.85
    /// Plättchen-Töne als Kanäle 0…1: dieselben Werte wie `DesignTokens.channelLogoContrastGround` (ein
    /// Test hält beide gleich). Hell: Tiefbraun `#1C1814` hinter hellen Logos, Dunkel: `#FFFDF9`
    /// hinter dunklen Logos.
    static let lightLogoGround: [Double] = [0x1C, 0x18, 0x14].map { Double($0) / 255 }
    static let darkLogoGround: [Double] = [0xFF, 0xFD, 0xF9].map { Double($0) / 255 }
    /// Böden, auf denen das Plättchen sonst fehlte: Hell `#F6F4F0` (helle Logos im Hellmodus),
    /// Dunkel `#15120F` (dunkle Logos im Dunkelmodus). Ein Test hält sie an `DesignTokens.background`.
    static let lightModeFloor: [Double] = [0xF6, 0xF4, 0xF0].map { Double($0) / 255 }
    static let darkModeFloor: [Double] = [0x15, 0x12, 0x0F].map { Double($0) / 255 }

    /// Klassifiziert ein vorgemischtes RGBA-Abbild (8 Bit je Kanal, wie es `CGContext` mit
    /// `premultipliedLast` liefert). Reine Funktion, damit die Schwellen ohne Bilddateien
    /// prüfbar sind.
    ///
    /// **Warum die Deckkraft zählt (Fassung 2, F1; Nutzerentscheid 2026-11-28):** Die Farbe wird
    /// entmischt (Helligkeit des Logos selbst), aber ein Pixel trägt die Klasse nur, wenn es nach
    /// dem Zusammensetzen auf dem Plättchen **besser zu sehen ist als auf dem Boden** (höherer
    /// Kontrast; bei Gleichstand bleibt das Logo frei). Ein überwiegend durchsichtiges Logo mit
    /// schwach deckenden Strichen bekommt so das Plättchen, wo es dort wenigstens besser steht als
    /// frei; die 3:1 erreicht es erst ab Deckkraft 84 (hell) bzw. 111 (dunkel) von 255, darunter
    /// bleibt es eine dokumentierte Grenze (Deckkraft 40: 1,62:1 bzw. 1,42:1). Die
    /// Helligkeitsschwellen bleiben unverändert; bei deckenden Pixeln ist das Plättchen immer
    /// besser, keine Klasse wechselt.
    static func classify(premultipliedRGBA bytes: [UInt8]) -> ChannelLogoTone {
        let pixelCount = bytes.count / 4
        guard pixelCount > 0 else { return .neutral }
        var clearCount = 0
        var visibleWeight = 0.0
        var lightWeight = 0.0
        var darkWeight = 0.0
        for index in 0..<pixelCount {
            let base = index * 4
            let alpha = bytes[base + 3]
            if alpha < clearAlpha {
                clearCount += 1
                continue
            }
            let weight = Double(alpha) / 255
            // Vorgemischt: Farbe durch Deckkraft teilen, um die eigentliche Farbe zu erhalten.
            let color = [
                min(1, Double(bytes[base]) / 255 / weight),
                min(1, Double(bytes[base + 1]) / 255 / weight),
                min(1, Double(bytes[base + 2]) / 255 / weight)
            ]
            let luminance = 0.2126 * color[0] + 0.7152 * color[1] + 0.0722 * color[2]
            visibleWeight += weight
            if luminance >= lightLuminance,
               compositeContrast(color: color, alpha: weight, ground: lightLogoGround)
                   > compositeContrast(color: color, alpha: weight, ground: lightModeFloor) {
                lightWeight += weight
            }
            if luminance <= darkLuminance,
               compositeContrast(color: color, alpha: weight, ground: darkLogoGround)
                   > compositeContrast(color: color, alpha: weight, ground: darkModeFloor) {
                darkWeight += weight
            }
        }
        guard visibleWeight > 0,
              Double(clearCount) / Double(pixelCount) >= minimumClearShare
        else { return .neutral }
        if lightWeight / visibleWeight >= dominantShare { return .lightOnClear }
        if darkWeight / visibleWeight >= dominantShare { return .darkOnClear }
        return .neutral
    }

    /// WCAG-Kontrast eines Logo-Pixels (`color` entmischt, 0…1 je Kanal) mit Deckkraft `alpha`
    /// über dem Plättchen `ground`, gemessen nach dem Zusammensetzen auf den kodierten Kanälen.
    static func compositeContrast(color: [Double], alpha: Double, ground: [Double]) -> Double {
        func luminance(_ rgb: [Double]) -> Double {
            func linear(_ channel: Double) -> Double {
                channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(rgb[0]) + 0.7152 * linear(rgb[1]) + 0.0722 * linear(rgb[2])
        }
        let mixed = (0..<3).map { color[$0] * alpha + ground[$0] * (1 - alpha) }
        let first = luminance(mixed)
        let second = luminance(ground)
        return (max(first, second) + 0.05) / (min(first, second) + 0.05)
    }

    /// Zeichnet das Bild auf `sampleEdge × sampleEdge` und klassifiziert es. Ohne UIKit, nur
    /// CoreGraphics — läuft damit auch abseits des Hauptaktors.
    static func classify(_ image: CGImage) -> ChannelLogoTone {
        let edge = sampleEdge
        var bytes = [UInt8](repeating: 0, count: edge * edge * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: edge,
                height: edge,
                bitsPerComponent: 8,
                bytesPerRow: edge * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: edge, height: edge))
            return true
        }
        return drawn ? classify(premultipliedRGBA: bytes) : .neutral
    }

    /// Plättchen hinter dem Logo (N1 = b). Nur das Logo, das auf dem Boden verschwände, bekommt
    /// eins: helle Logos im Hellmodus ein Tiefbraun, dunkle im Dunkelmodus die helle Fläche. Alle
    /// anderen Logos stehen frei (`nil`).
    public func plate(for scheme: ColorScheme) -> Color? {
        switch (self, scheme) {
        case (.lightOnClear, .light):
            DesignTokens.channelLogoContrastGround(for: .light)
        case (.darkOnClear, .dark):
            DesignTokens.channelLogoContrastGround(for: .dark)
        default:
            nil
        }
    }
}
