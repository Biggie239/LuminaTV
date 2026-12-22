import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import IPTVTopShelf

/// B-868: Bühnen-Läufe überlappen nicht, und nach dem letzten Lauf existiert
/// jedes Bild, auf das die geschriebene Datei verweist.
@MainActor
@Suite struct TopShelfPublishQueueTests {
    @Test("Ein zweiter Lauf beginnt erst, wenn der erste zurückgekehrt ist")
    func runsDoNotOverlap() async {
        let schlange = TopShelfPublishQueue()
        let tor = Tor()
        var protokoll: [String] = []

        let erster = Task { @MainActor in
            await schlange.enqueue {
                protokoll.append("1-start")
                await tor.warten()
                protokoll.append("1-ende")
            }
        }
        await tor.warteAufAnkunft()
        let zweiter = Task { @MainActor in
            await schlange.enqueue { protokoll.append("2-start") }
        }
        // Dem zweiten Lauf Gelegenheit geben, sich vorzudrängeln — er darf es nicht.
        for _ in 0..<50 { await Task.yield() }
        #expect(protokoll == ["1-start"])

        await tor.oeffnen()
        await erster.value
        await zweiter.value
        #expect(protokoll == ["1-start", "1-ende", "2-start"])
    }

    @Test("Ein abgebrochener Aufrufer bricht seinen Lauf ab")
    func cancellationReachesTheRun() async {
        let schlange = TopShelfPublishQueue()
        let tor = Tor()
        var sahAbbruch = false

        let aufrufer = Task { @MainActor in
            await schlange.enqueue {
                await tor.warten()
                sahAbbruch = Task.isCancelled
            }
        }
        await tor.warteAufAnkunft()
        aufrufer.cancel()
        await tor.oeffnen()
        await aufrufer.value
        #expect(sahAbbruch)
    }

    /// Lauf A hat geschrieben und steht vor seinem Sweep, Lauf B mit
    /// anderen Bildern kommt dazu. Nach beiden muss jedes Bild der zuletzt geschriebenen Datei
    /// existieren.
    @Test("Nach dem letzten Lauf existiert jedes referenzierte Bild")
    func theLastFilesImagesSurvive() async throws {
        let ordner = FileManager.default.temporaryDirectory
            .appendingPathComponent("topshelf-queue-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        let bilder = TopShelfImageStore(
            directoryURL: ordner.appendingPathComponent("TopShelfImages", isDirectory: true),
            loadBytes: { _ in Self.samplePNG() }
        )
        let dateiURL = ordner.appendingPathComponent("stage.json", isDirectory: false)
        let schreiber = TopShelfStageWriter(fileURL: dateiURL)
        let schlange = TopShelfPublishQueue()
        let tor = Tor()

        func lauf(_ adressen: [String], vorDemSweep: (() async -> Void)? = nil) async {
            var eintraege: [TopShelfStageEntry] = []
            for (index, adresse) in adressen.enumerated() {
                guard let datei = await bilder.ensureImage(for: URL(string: adresse)!),
                      let link = TopShelfDeepLink(kind: .vod, sourceID: Self.quelle, streamID: "\(adresse.contains("a.test") ? "a" : "b")\(index)"),
                      let eintrag = TopShelfStageEntry(
                          section: .discover, title: adresse, imageFile: datei, progress: nil, link: link
                      )
                else { continue }
                eintraege.append(eintrag)
            }
            let datei = TopShelfStageFile(generatedAt: .now, entries: eintraege)
            _ = try? await schreiber.write(datei)
            await vorDemSweep?()
            await bilder.sweep(keeping: Set(datei.entries.map(\.imageFile)))
        }

        let a = Task { @MainActor in
            await schlange.enqueue {
                await lauf(["https://a.test/1.png", "https://a.test/2.png"]) {
                    await tor.warten()
                }
            }
        }
        await tor.warteAufAnkunft()
        let b = Task { @MainActor in
            await schlange.enqueue { await lauf(["https://b.test/1.png", "https://b.test/2.png"]) }
        }
        for _ in 0..<50 { await Task.yield() }
        await tor.oeffnen()
        await a.value
        await b.value

        let geschrieben = try #require(TopShelfStageReader.read(from: dateiURL))
        #expect(geschrieben.entries.count == 2)
        let bildOrdner = ordner.appendingPathComponent("TopShelfImages", isDirectory: true)
        let fehlend = geschrieben.entries.filter { eintrag in
            let pfad = TopShelfStage.imageURL(inDirectory: bildOrdner, file: eintrag.imageFile)
            return !FileManager.default.fileExists(atPath: pfad.path(percentEncoded: false))
        }
        #expect(fehlend.isEmpty)
    }

    private static let quelle = UUID()

    private nonisolated static func samplePNG() -> Data {
        let context = CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.4, green: 0.2, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let image = context.makeImage()!
        let data = NSMutableData()
        let ziel = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(ziel, image, nil)
        CGImageDestinationFinalize(ziel)
        return data as Data
    }
}

/// Hält einen Lauf an, bis der Test ihn freigibt, und meldet seine Ankunft — deterministisch,
/// ohne Wartezeiten.
private actor Tor {
    private var wartender: CheckedContinuation<Void, Never>?
    private var ankunftsWarter: CheckedContinuation<Void, Never>?
    private var angekommen = false

    func warten() async {
        await withCheckedContinuation { fortsetzung in
            wartender = fortsetzung
            angekommen = true
            ankunftsWarter?.resume()
            ankunftsWarter = nil
        }
    }

    func warteAufAnkunft() async {
        guard !angekommen else { return }
        await withCheckedContinuation { ankunftsWarter = $0 }
    }

    func oeffnen() {
        wartender?.resume()
        wartender = nil
    }
}
