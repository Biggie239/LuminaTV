#if DEBUG
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Testlogos für die Radio-Fläche des Prüfstands (B-898 R9-5, nur DEBUG, nur Sichtprüfung).
///
/// Die Radio-Fläche nimmt nur `http`/`https` (`RadioSurfaceContent`) und die Demo-Playlist hat keinen Radiosender.
/// Statt Signatur oder Produktionsweg zu ändern, beantwortet dieser Protokoll-Handler im Prüfstand die erfundene
/// Adresse `https://pruefstand.invalid/<name>.png` **lokal** mit einem erzeugten Bild — ohne Netz, ohne Server, ohne
/// fremde Daten. Er gilt nur für diesen Host und nur im Prozess, in dem der Prüfstand ein Radio-Logo verlangt
/// (`install()` ruft nur die Prüfstand-Wurzel); jede andere Adresse lehnt er ab (`canInit`).
///
/// Bilder wie die echten Logos von Testanbieter A: rund 100 Pixel breit, durchsichtiger Grund.
enum PlayerStageRadioLogos {
    enum Kind: String {
        /// Dunkles Logo auf durchsichtigem Grund (verschwindet auf Schwarz, braucht das helle Plättchen).
        case dunkel
        /// Helles Logo auf durchsichtigem Grund (steht auf Schwarz frei).
        case hell
        /// Deckendes, buntes Logo (bringt seinen Grund mit).
        case bunt
    }

    static let host = "pruefstand.invalid"

    static func url(_ kind: Kind) -> String { "https://\(host)/radio-\(kind.rawValue).png" }

    nonisolated(unsafe) private static var isInstalled = false

    /// Meldet den Handler genau einmal an (`URLSession.shared` fragt ihn für jede Anfrage).
    static func install() {
        guard !isInstalled else { return }
        isInstalled = true
        URLProtocol.registerClass(Handler.self)
    }

    /// Das erzeugte PNG: 120 × 60 Pixel, eine Kreisfläche mit drei Balken (ein „Funk“-Zeichen).
    static func pngData(_ kind: Kind) -> Data? {
        let width = 120, height = 60
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        let ink: CGColor
        switch kind {
        case .dunkel:
            ink = CGColor(red: 0.08, green: 0.07, blue: 0.06, alpha: 1)
        case .hell:
            ink = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        case .bunt:
            context.setFillColor(CGColor(red: 0.85, green: 0.22, blue: 0.16, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            ink = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
        }
        context.setFillColor(ink)
        context.fillEllipse(in: CGRect(x: 10, y: 10, width: 40, height: 40))
        for (index, barHeight) in [22.0, 36.0, 28.0].enumerated() {
            let x = 62.0 + Double(index) * 18
            context.fill(CGRect(x: x, y: 30 - barHeight / 2, width: 12, height: barHeight))
        }
        guard let image = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    private final class Handler: URLProtocol {
        override static func canInit(with request: URLRequest) -> Bool {
            request.url?.host == PlayerStageRadioLogos.host
        }

        override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url,
                  let kind = Kind(rawValue: url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "radio-", with: "")),
                  let data = PlayerStageRadioLogos.pngData(kind),
                  let response = HTTPURLResponse(
                      url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/png"]
                  )
            else {
                client?.urlProtocol(self, didFailWithError: URLError(.fileDoesNotExist))
                return
            }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }
}
#endif
