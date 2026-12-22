import Foundation
import ImageIO
import IPTVModels

/// **Der gehärtete Byte-Lader für Senderlogos aus der EPG** (B-904, Plan Nachtrag A6, Grenzliste
/// §5 Nr. 11–14).
///
/// Die Adresse stammt aus einer fremden Datei. Deshalb lädt sie **nicht** über den Weg der
/// Anbieterlogos (`ChannelLogoStore.loadBytes`, der bleibt bitgleich), sondern hier:
/// - **Zweite Adressprüfung vor jedem Abruf** (Nr. 11): `CleanHTTPAddress`, sonst kein Abruf.
///   Damit lädt auch eine künftige oder alte Merkerzeile mit `file:` oder Abfrageteil nie.
/// - **Eigene flüchtige Sitzung ohne Cookies, Cache-Speicher oder Zugangsdaten** (Nr. 13).
/// - **Weiterleitungen nur auf saubere Ziele** (Nr. 14); jede andere wird nicht verfolgt.
/// - **Nur erfolgreiche HTTP-Antworten** (2xx). Der Rumpf einer nicht verfolgten Weiterleitung oder
///   einer Fehlerseite ist nie das Bild, auch wenn er sich dekodieren ließe.
/// - **Deckel 4 MB beim Empfang** (Nr. 12): über der angekündigten Länge sofort, sonst beim
///   ersten Byte darüber; der Netzauftrag wird dabei ausdrücklich abgebrochen.
/// - **Deckel der Quellabmessungen vor dem Dekodieren**: Ein stark komprimiertes Bild
///   unter 4 MB kann beim Entpacken riesig werden. Gelesen wird nur der Bildkopf; ohne lesbare
///   Abmessungen oder über `maxSourcePixelSide` je Seite wird das Bild abgelehnt.
struct EPGIconByteLoader: Sendable {
    static let maxBytes = 4 * 1024 * 1024
    /// Längste zugelassene Seite eines Icons in Quellpixeln. Senderlogos liegen weit darunter; ein
    /// Bild an dieser Grenze braucht entpackt höchstens rund 16 MB.
    static let maxSourcePixelSide = 2_048

    enum Failure: Error, Equatable {
        case uncleanAddress
        case badStatus
        case tooLarge
        case oversizedImage
    }

    typealias Transport = @Sendable (URL) async throws -> Data

    private let transport: Transport
    /// Geprüfte Bytes landen hier für das nächste Erscheinen (der Icon-Preheater hat keine Platte).
    private let diskStore: PosterDiskStore?

    init(
        transport: @escaping Transport = EPGIconSessionTransport.shared.data(from:),
        diskStore: PosterDiskStore? = nil
    ) {
        self.transport = transport
        self.diskStore = diskStore
    }

    /// Prüft die Adresse, dann lädt der Transport. Eine unsaubere Adresse erreicht ihn nie.
    func load(_ url: URL) async throws -> Data {
        guard Self.isClean(url) else { throw Failure.uncleanAddress }
        let data = try await transport(url)
        guard Self.hasAcceptableDimensions(data) else { throw Failure.oversizedImage }
        // Auf die gemeinsame Platte nur, was sich auch entpacken lässt —
        // wie beim Preheater, der erst nach erfolgreicher Dekodierung speichert. Die Probe ist durch
        // den Abmessungsdeckel begrenzt.
        // Ein abgebrochener Abruf (letzter Wartender weg, etwa nach erneutem Sperren)
        // legt nichts mehr ab — geprüft vor der Probe und noch einmal auf dem Platten-Aktor.
        if let diskStore, !Task.isCancelled, Self.decodes(data) {
            _ = await diskStore.storeUnlessCancelled(data, for: url)
        }
        return data
    }

    enum DimensionCheck: Equatable {
        case acceptable
        /// Lesbarer Kopf, aber zu groß — die Datei ist kein Schaden, nur nichts für ein Icon.
        case oversized
        /// Kein lesbarer Bildkopf (beschädigt, Fehlerseite).
        case unreadable
    }

    /// Liest nur den Bildkopf (ohne Zwischenspeicher, ohne Dekodieren) und prüft beide Seiten.
    static func dimensionCheck(_ data: Data) -> DimensionCheck {
        let noCache = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, noCache),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, noCache) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0
        else { return .unreadable }
        return width <= maxSourcePixelSide && height <= maxSourcePixelSide ? .acceptable : .oversized
    }

    /// Probe-Entpacken in kleiner Fassung: `true`, wenn ImageIO aus den Bytes ein Bild erzeugt.
    static func decodes(_ data: Data) -> Bool {
        decodePosterImage(data: data, maxPixelSize: probePixelSize) != nil
    }

    static let probePixelSize = 64

    static func hasAcceptableDimensions(_ data: Data) -> Bool {
        dimensionCheck(data) == .acceptable
    }

    static func isClean(_ url: URL) -> Bool {
        !url.isFileURL && CleanHTTPAddress.sanitized(url.absoluteString) != nil
    }
}

/// Die Netzseite des Icon-Laders: eine eigene, gehärtete `URLSession` mit eigenem Delegaten.
final class EPGIconSessionTransport: Sendable {
    static let shared = EPGIconSessionTransport()

    private let session: URLSession

    init(configuration: URLSessionConfiguration = EPGIconSessionTransport.hardenedConfiguration()) {
        session = URLSession(
            configuration: configuration, delegate: EPGIconRedirectGuard(), delegateQueue: nil
        )
    }

    /// Flüchtig, ohne Cookie-Annahme und -Versand, ohne URL-Cache und ohne gespeicherte
    /// Zugangsdaten. Die Bilder legt der Bildweg selbst auf die Platte; ein zweiter Cache wäre nur
    /// eine zweite Kopie fremder Inhalte.
    static func hardenedConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        return configuration
    }

    func data(from url: URL) async throws -> Data {
        let (bytes, response) = try await session.bytes(from: url)
        do {
            try Self.check(response)
            return try await Self.collect(
                bytes, expectedLength: response.expectedContentLength, limit: EPGIconByteLoader.maxBytes
            )
        } catch {
            // Abbruch ausdrücklich, nicht erst durch das Ende des Lesens: ein zu großer oder
            // verworfener Strom soll nicht weiter Daten ziehen.
            bytes.task.cancel()
            throw error
        }
    }

    /// Nur 2xx zählt als Bild — auch der Rumpf einer nicht verfolgten Weiterleitung (3xx) nicht.
    static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw EPGIconByteLoader.Failure.badStatus
        }
    }

    /// Sammelt höchstens `limit` Bytes. Kündigt die Antwort mehr an, wird nichts gelesen; sonst
    /// wirft das erste Byte über dem Deckel.
    static func collect<Bytes: AsyncSequence>(
        _ bytes: Bytes, expectedLength: Int64, limit: Int
    ) async throws -> Data where Bytes.Element == UInt8 {
        if expectedLength > Int64(limit) { throw EPGIconByteLoader.Failure.tooLarge }
        var data = Data()
        if expectedLength > 0 { data.reserveCapacity(Int(expectedLength)) }
        for try await byte in bytes {
            guard data.count < limit else { throw EPGIconByteLoader.Failure.tooLarge }
            data.append(byte)
        }
        return data
    }
}

/// Folgt einer Weiterleitung nur auf ein sauberes Ziel (`CleanHTTPAddress`). Sonst wird sie nicht
/// verfolgt; die 3xx-Antwort selbst lehnt danach `EPGIconSessionTransport.check` ab.
final class EPGIconRedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    static func allowed(_ request: URLRequest) -> URLRequest? {
        guard let url = request.url, EPGIconByteLoader.isClean(url) else { return nil }
        return request
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(Self.allowed(request))
    }
}
