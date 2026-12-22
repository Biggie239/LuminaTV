import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Erzeugt einen QR-Code als SwiftUI-`Image` (Core Image, keine Dritt-Library).
enum QRCodeImage {
    static let defaultDimension: CGFloat = 320 // raster-ausnahme: Pixelmaß des QR-Bilds
    static func make(from string: String, dimension: CGFloat = defaultDimension) -> Image? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }

        let scale = max(dimension / output.extent.width, 1)
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return Image(decorative: cgImage, scale: 1, orientation: .up)
    }
}
