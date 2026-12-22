import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import IPTVModels
@testable import IPTVTopShelf

/// B-868 PR 1: die lokale Bildablage. Temp-Verzeichnis, injizierter Ladeweg, kein Netz.
@Suite struct TopShelfImageStoreTests {
    private static func samplePNG(
        width: Int = 8, height: Int = 8,
        color: CGColor = CGColor(red: 0.4, green: 0.2, blue: 0.1, alpha: 1)
    ) -> Data {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(color)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = context.makeImage()!
        let target = NSMutableData()
        let destination = CGImageDestinationCreateWithData(
            target, UTType.png.identifier as CFString, 1, nil
        )!
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return target as Data
    }

    private static func makeDirectory() -> URL {
        URL(filePath: NSTemporaryDirectory())
            .appending(path: "topshelf-images-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    private static func jpegs(in directory: URL) -> [String] {
        let namen = (try? FileManager.default.contentsOfDirectory(atPath: directory.path(percentEncoded: false))) ?? []
        return namen.filter { $0.hasSuffix(".jpg") }.sorted()
    }

    private let adresse = URL(string: "https://example.test/a.png")!

    @Test("Speichert ein Bild als JPEG unter dem gehashten Namen")
    func storesImage() async throws {
        let ordner = Self.makeDirectory()
        let store = TopShelfImageStore(directoryURL: ordner, loadBytes: { _ in Self.samplePNG() })

        let file = try #require(await store.ensureImage(for: adresse))

        #expect(file.name == TopShelfImageFile.name(for: adresse))
        let url = ordner.appending(path: file.fileName)
        #expect(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
    }

    @Test("Die längste Kante überschreitet maxPixelSize nicht")
    func downsamplesLongestEdge() async throws {
        let ordner = Self.makeDirectory()
        let gross = Self.samplePNG(width: TopShelfImageFile.maxPixelSize * 2, height: 400)
        let store = TopShelfImageStore(directoryURL: ordner, loadBytes: { _ in gross })

        let file = try #require(await store.ensureImage(for: adresse))

        let url = ordner.appending(path: file.fileName)
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(max(image.width, image.height) <= TopShelfImageFile.maxPixelSize)
        #expect(max(image.width, image.height) > 0)
    }

    @Test("Ein vorhandenes Bild wird nicht noch einmal geholt")
    func doesNotReload() async {
        let zaehler = Zaehler()
        let store = TopShelfImageStore(directoryURL: Self.makeDirectory(), loadBytes: { _ in
            await zaehler.hoch()
            return Self.samplePNG()
        })

        _ = await store.ensureImage(for: adresse)
        let zweites = await store.ensureImage(for: adresse)

        #expect(zweites != nil)
        #expect(await zaehler.stand == 1)
    }

    @Test("Bytes, die kein Bild sind, ergeben nil und keine Datei")
    func rejectsNonImage() async {
        let ordner = Self.makeDirectory()
        let store = TopShelfImageStore(directoryURL: ordner, loadBytes: { _ in
            Data("<html>Fehlerseite</html>".utf8)
        })

        #expect(await store.ensureImage(for: adresse) == nil)
        #expect(Self.jpegs(in: ordner).isEmpty)
    }

    @Test("Liefert der Ladeweg nichts, ergibt das nil")
    func loadFailure() async {
        let ordner = Self.makeDirectory()
        let store = TopShelfImageStore(directoryURL: ordner, loadBytes: { _ in nil })

        #expect(await store.ensureImage(for: adresse) == nil)
        #expect(Self.jpegs(in: ordner).isEmpty)
    }

    @Test("Gleichzeitige Aufrufe derselben Adresse ergeben genau eine Datei")
    func concurrentSameURL() async {
        let ordner = Self.makeDirectory()
        let store = TopShelfImageStore(directoryURL: ordner, loadBytes: { _ in
            try? await Task.sleep(for: .milliseconds(20))
            return Self.samplePNG()
        })
        let adresse = adresse

        let ergebnisse = await withTaskGroup(of: TopShelfImageFile?.self) { gruppe in
            for _ in 0..<6 { gruppe.addTask { await store.ensureImage(for: adresse) } }
            var alle: [TopShelfImageFile?] = []
            for await eintrag in gruppe { alle.append(eintrag) }
            return alle
        }

        #expect(ergebnisse.allSatisfy { $0 != nil })
        #expect(Set(ergebnisse.compactMap { $0 }).count == 1)
        #expect(Self.jpegs(in: ordner).count == 1)
        let alle = (try? FileManager.default.contentsOfDirectory(atPath: ordner.path(percentEncoded: false))) ?? []
        #expect(!alle.contains { $0.hasSuffix(".tmp") })
    }

    // MARK: - Reset-Tor und „erste Schreibung gewinnt"

    private static let rot = CGColor(red: 1, green: 0, blue: 0, alpha: 1)
    private static let blau = CGColor(red: 0, green: 0, blue: 1, alpha: 1)

    /// Rot-Anteil des ersten Pixels der gespeicherten Datei — unterscheidet die beiden Bilder.
    private static func redComponent(of url: URL) throws -> UInt8 {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return pixel[0]
    }

    @Test("Bei gesperrtem Reset-Tor entsteht keine Datei")
    func closedGateWritesNothing() async {
        let ordner = Self.makeDirectory()
        let store = TopShelfImageStore(directoryURL: ordner, loadBytes: { _ in Self.samplePNG() })
        let tor = ActivityQuiesce()
        tor.engage()
        let adresse = adresse

        let ergebnis = await ActivityQuiesce.$current.withValue(tor) {
            await store.ensureImage(for: adresse)
        }

        #expect(ergebnis == nil)
        #expect(Self.jpegs(in: ordner).isEmpty)
    }

    @Test("Schließt das Tor, während das Bild lädt, entsteht danach keine Datei")
    func gateClosedDuringLoadWritesNothing() async {
        let ordner = Self.makeDirectory()
        let schleuse = Schleuse()
        let store = TopShelfImageStore(directoryURL: ordner, loadBytes: { _ in await schleuse.laden() })
        let tor = ActivityQuiesce()
        let adresse = adresse

        let ergebnis = await ActivityQuiesce.$current.withValue(tor) {
            let aufruf = Task { await store.ensureImage(for: adresse) }
            await schleuse.warteAufAnkuenfte(1)
            tor.engage()
            await schleuse.freigeben(0, mit: Self.samplePNG())
            return await aufruf.value
        }

        #expect(ergebnis == nil)
        #expect(Self.jpegs(in: ordner).isEmpty)
    }

    /// Zwei überlappende Aufrufe derselben Adresse mit unterscheidbaren Bildern: Der erste, der
    /// fertig schreibt, gewinnt; der spätere ersetzt die Datei nicht.
    @Test("Die erste Schreibung gewinnt, eine spätere ersetzt die Datei nicht")
    func firstWriteWins() async throws {
        let ordner = Self.makeDirectory()
        let schleuse = Schleuse()
        let store = TopShelfImageStore(directoryURL: ordner, loadBytes: { _ in await schleuse.laden() })
        let adresse = adresse

        // Ankunft des ersten abwarten, bevor der zweite startet: Index 0 ist so nachweislich
        // `erster` und nicht, was der Scheduler zuerst laufen lässt.
        let erster = Task { await store.ensureImage(for: adresse) }
        await schleuse.warteAufAnkuenfte(1)
        let zweiter = Task { await store.ensureImage(for: adresse) }
        await schleuse.warteAufAnkuenfte(2)

        // Beide Aufgaben vollständig abschließen, bevor eine Prüfung werfen kann.
        await schleuse.freigeben(0, mit: Self.samplePNG(color: Self.rot))
        let erstesErgebnis = await erster.value
        await schleuse.freigeben(1, mit: Self.samplePNG(color: Self.blau))
        let zweitesErgebnis = await zweiter.value

        let ersteDatei = try #require(erstesErgebnis)
        let zweiteDatei = try #require(zweitesErgebnis)

        #expect(ersteDatei == zweiteDatei)
        #expect(Self.jpegs(in: ordner).count == 1)
        let url = ordner.appending(path: ersteDatei.fileName)
        #expect(try Self.redComponent(of: url) > 200)
    }

    @Test("Das Verzeichnis wird angelegt, wenn es fehlt")
    func createsDirectory() async {
        let ordner = Self.makeDirectory().appending(path: "tief/verschachtelt", directoryHint: .isDirectory)
        let store = TopShelfImageStore(directoryURL: ordner, loadBytes: { _ in Self.samplePNG() })

        #expect(await store.ensureImage(for: adresse) != nil)
        #expect(Self.jpegs(in: ordner).count == 1)
    }

    @Test("sweep löscht Unreferenziertes, behält Referenziertes und ignoriert .tmp")
    func sweepKeepsAndDeletes() async throws {
        let ordner = Self.makeDirectory()
        let store = TopShelfImageStore(directoryURL: ordner, loadBytes: { _ in Self.samplePNG() })
        let behalten = try #require(await store.ensureImage(for: URL(string: "https://example.test/1.png")!))
        let weg = try #require(await store.ensureImage(for: URL(string: "https://example.test/2.png")!))
        let temp = ordner.appending(path: "\(UUID().uuidString).tmp")
        try Data("halb".utf8).write(to: temp)

        await store.sweep(keeping: [behalten])

        #expect(Self.jpegs(in: ordner) == [behalten.fileName])
        #expect(!Self.jpegs(in: ordner).contains(weg.fileName))
        #expect(FileManager.default.fileExists(atPath: temp.path(percentEncoded: false)))
    }

    @Test("sweep auf ein fehlendes Verzeichnis wirft nicht")
    func sweepWithoutDirectory() async {
        let store = TopShelfImageStore(directoryURL: Self.makeDirectory(), loadBytes: { _ in nil })
        await store.sweep(keeping: [])
    }

    @Test("removeAll entfernt alle Bilder")
    func removeAllDeletesEverything() async {
        let ordner = Self.makeDirectory()
        let store = TopShelfImageStore(directoryURL: ordner, loadBytes: { _ in Self.samplePNG() })
        _ = await store.ensureImage(for: URL(string: "https://example.test/1.png")!)
        _ = await store.ensureImage(for: URL(string: "https://example.test/2.png")!)
        #expect(Self.jpegs(in: ordner).count == 2)

        await store.removeAll()

        #expect(Self.jpegs(in: ordner).isEmpty)
    }
}

/// Ladeweg, der jeden Aufruf anhält, bis der Test ihn gezielt mit bestimmten Bytes freigibt —
/// macht Überlappung und Reihenfolge der Abschlüsse festlegbar statt zeitabhängig.
private actor Schleuse {
    private var wartende: [CheckedContinuation<Data?, Never>?] = []
    private var ankunftsWarter: [(anzahl: Int, fortsetzung: CheckedContinuation<Void, Never>)] = []

    func laden() async -> Data? {
        await withCheckedContinuation { fortsetzung in
            wartende.append(fortsetzung)
            let erreicht = ankunftsWarter.filter { $0.anzahl <= wartende.count }
            ankunftsWarter.removeAll { $0.anzahl <= wartende.count }
            erreicht.forEach { $0.fortsetzung.resume() }
        }
    }

    func warteAufAnkuenfte(_ anzahl: Int) async {
        guard wartende.count < anzahl else { return }
        await withCheckedContinuation { fortsetzung in
            ankunftsWarter.append((anzahl, fortsetzung))
        }
    }

    func freigeben(_ index: Int, mit daten: Data?) {
        wartende[index]?.resume(returning: daten)
        wartende[index] = nil
    }
}

private actor Zaehler {
    private(set) var stand = 0
    func hoch() { stand += 1 }
}
