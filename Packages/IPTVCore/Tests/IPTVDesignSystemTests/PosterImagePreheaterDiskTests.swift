import CoreGraphics
import Foundation
import Testing
@testable import IPTVDesignSystem

/// Der Plattenspeicher an der Naht des Ladewegs (B-723).
///
/// Eigener Dateischnitt, weil `PosterImagePreheaterTests` sonst ueber die Laengengrenze waechst.
/// Getrennt liegt nur der Quelltext; geprueft wird derselbe Typ.
@Suite struct PosterImagePreheaterDiskTests {

    private static let validPNG = PosterImagePreheaterTests.validPNG

    private func makeDiskRoot() throws -> URL {
        let root = URL.temporaryDirectory.appending(path: "preheater-disk-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// **Die zentrale Zusage des Plattenspeichers.** Ein Treffer darf keinen der Netz-Plätze
    /// belegen — sonst stünde eine Datei, die längst auf dem Gerät liegt, hinter einer Drossel für
    /// das Netz, und aus dem Beschleuniger würde eine zweite Bremse.
    ///
    /// Der Aufbau erzwingt genau das: Es gibt **einen** Platz, und der ist von einem hängenden
    /// fremden Abruf besetzt.
    @MainActor
    @Test func aDiskHitNeverWaitsForAFreeNetworkSlot() async throws {
        let store = PosterDiskStore(root: try makeDiskRoot())
        let cached = try #require(URL(string: "https://example.com/disk-hit-\(UUID()).png"))
        let blocker = try #require(URL(string: "https://example.com/blocker-\(UUID()).png"))
        await store.store(Self.validPNG, for: cached)

        let park = ParkingByteLoader(data: Self.validPNG)
        let loader = PosterImagePreheater(
            byteLoadLimit: 1,
            byteLoader: { url in try await park.load(url) },
            diskStore: store
        )

        let blocked = Task { await loader.prefetch(url: blocker, requiredPixelSize: 200) }
        await park.waitUntilParked()

        let result = await loader.prefetch(url: cached, requiredPixelSize: 200)

        // **Aus der Platte**, nicht nur irgendwie geladen — die Herkunft ist hier die Aussage.
        #expect(result == .loaded(fromDisk: true))
        // Der Netzweg wurde für die gespeicherte Adresse nie betreten.
        #expect(await park.requested == [blocker])

        await park.releaseAll()
        _ = await blocked.value
    }

    /// Der eigentliche Zweck: Ein zweiter Lauf auf demselben Speicher kommt ohne Netz aus. Der
    /// Ladeweg wirft hier absichtlich — käme er zum Zug, fiele der Test.
    @MainActor
    @Test func aSecondRunReadsTheImageFromDiskWithoutAnyNetworkCall() async throws {
        let store = PosterDiskStore(root: try makeDiskRoot())
        let url = try #require(URL(string: "https://example.com/persist-\(UUID()).png"))

        let ersterLauf = PosterImagePreheater(
            byteLoader: { _ in Self.validPNG }, diskStore: store
        )
        #expect(await ersterLauf.prefetch(url: url, requiredPixelSize: 200) == .loaded(fromDisk: false))

        // Größere Anforderung, damit der prozessweite Arbeitsspeicher-Cache nicht antwortet —
        // sonst prüfte der Test ihn statt die Platte.
        let zweiterLauf = PosterImagePreheater(
            byteLoader: { _ in throw PosterTestNetworkForbidden() }, diskStore: store
        )
        #expect(await zweiterLauf.prefetch(url: url, requiredPixelSize: 800) == .loaded(fromDisk: true))
    }

    /// **Eine unbrauchbare Datei darf das Bild nicht sperren.** Ohne den Rückfall setzte der
    /// gescheiterte Dekodierversuch den Fehl-Merker, und das Bild wäre eine halbe Minute lang auch
    /// aus dem Netz nicht zu holen — der Speicher hätte die Anzeige dann verschlechtert.
    @MainActor
    @Test func unreadableDiskBytesFallBackToTheNetworkWithoutBlockingTheImage() async throws {
        let store = PosterDiskStore(root: try makeDiskRoot())
        let url = try #require(URL(string: "https://example.com/corrupt-\(UUID()).png"))
        await store.store(Data("kein Bild".utf8), for: url)

        let counter = ByteLoadCounter(data: Self.validPNG)
        let loader = PosterImagePreheater(
            byteLoader: { url in try await counter.load(url) }, diskStore: store
        )

        // Aus dem NETZ, obwohl eine Datei dalag: Genau das ist der Rückfall.
        #expect(await loader.prefetch(url: url, requiredPixelSize: 200) == .loaded(fromDisk: false))
        #expect(await counter.count == 1)
        // Und die kaputte Datei wurde durch die brauchbare ersetzt, statt liegen zu bleiben.
        #expect(await store.data(for: url) == Self.validPNG)
    }

    /// Der Weg ohne Netz (B-972): gespeichert ja; fehlend oder beschädigt nein — und der Ladeweg wird nie betreten.
    @MainActor
    @Test func thePrefetchWithoutNetworkNeverLoadsWhatTheDiskCannotDeliver() async throws {
        let store = PosterDiskStore(root: try makeDiskRoot())
        let (stored, missing, corrupt) = (
            try #require(URL(string: "https://example.com/lokal-\(UUID()).png")),
            try #require(URL(string: "https://example.com/fehlt-\(UUID()).png")),
            try #require(URL(string: "https://example.com/defekt-\(UUID()).png"))
        )
        await store.store(Self.validPNG, for: stored)
        await store.store(Data("kein Bild".utf8), for: corrupt)
        let counter = ByteLoadCounter(data: Self.validPNG)
        let loader = PosterImagePreheater(byteLoader: { url in try await counter.load(url) }, diskStore: store)
        let size = CGSize(width: 100, height: 150)

        #expect(await loader.prefetchWithoutNetwork(url: stored, targetSize: size, displayScale: 2))
        #expect(await !loader.prefetchWithoutNetwork(url: missing, targetSize: size, displayScale: 2))
        #expect(await !loader.prefetchWithoutNetwork(url: corrupt, targetSize: size, displayScale: 2))
        #expect(await counter.count == 0)
    }

    /// Was aus dem Netz kam, liegt danach auf der Platte — sonst brächte der ganze Speicher nichts.
    @MainActor
    @Test func bytesFromTheNetworkAreKeptOnDisk() async throws {
        let store = PosterDiskStore(root: try makeDiskRoot())
        let url = try #require(URL(string: "https://example.com/keep-\(UUID()).png"))
        let loader = PosterImagePreheater(
            byteLoader: { _ in Self.validPNG }, diskStore: store
        )

        #expect(await loader.prefetch(url: url, requiredPixelSize: 200) == .loaded(fromDisk: false))
        #expect(await store.data(for: url) == Self.validPNG)
    }

    /// Bricht der Abruf, bevor die Platte gelesen wird, muss das als Abbruch ankommen — nicht
    /// als Plattentreffer. Sonst zählt die Messsonde weggescrollte Felder als Erfolg, und der
    /// Arbeitsspeicher füllt sich für eine Karte, die niemand mehr sieht.
    @MainActor
    @Test func anAlreadyCancelledRequestReportsCancellationInsteadOfADiskHit() async throws {
        let store = PosterDiskStore(root: try makeDiskRoot())
        let url = try #require(URL(string: "https://example.com/cancelled-disk-\(UUID()).png"))
        await store.store(Self.validPNG, for: url)

        let loader = PosterImagePreheater(
            byteLoader: { _ in throw PosterTestNetworkForbidden() }, diskStore: store
        )

        let task = Task { @MainActor in
            await loader.prefetch(url: url, requiredPixelSize: 640)
        }
        task.cancel()

        #expect(await task.value == .cancelled)
        #expect(PosterImageCache.shared.image(for: url, minimumPixelSize: 640) == nil)
    }

    /// **Ein Download-Vorschaubild wird nicht ein zweites Mal gespeichert.** Die Downloads-Liste
    /// reicht `file://`-Adressen aus dem Download-Bildspeicher durch denselben Ladeweg. Ohne die
    /// Tür entstünde davon eine Kopie, die gegen die 500-MB-Grenze zählt, echte Poster verdrängt
    /// und nach dem Löschen der Download-Zeile als unerreichbare Karteileiche zurückbleibt.
    @MainActor
    @Test func localFileAddressesAreNeverCopiedIntoThePosterStore() async throws {
        let root = try makeDiskRoot()
        let store = PosterDiskStore(root: root)
        let datei = root.appending(path: "vorschau-\(UUID().uuidString).png")
        try Self.validPNG.write(to: datei)

        let loader = PosterImagePreheater(
            byteLoader: { _ in Self.validPNG }, diskStore: store
        )
        #expect(await loader.prefetch(url: datei, requiredPixelSize: 200) == .loaded(fromDisk: false))

        // Die Quelldatei liegt im selben Testverzeichnis; gezählt wird deshalb der Speicher selbst.
        #expect(await store.data(for: datei) == nil)
    }

    /// Ohne Plattenspeicher verhält sich der Ladeweg exakt wie vorher — die Vorgabe `nil` ist
    /// genau das, worauf sich die zwölf bestehenden Zusagen dieses Typs stützen.
    @MainActor
    @Test func withoutADiskStoreNothingIsWrittenAnywhere() async throws {
        let url = try #require(URL(string: "https://example.com/no-disk-\(UUID()).png"))
        let loader = PosterImagePreheater(byteLoader: { _ in Self.validPNG })

        #expect(await loader.prefetch(url: url, requiredPixelSize: 200) == .loaded(fromDisk: false))
        // **Und wirklich nirgends abgelegt.** Ohne diese Zusicherung bliebe der Test auch dann
        // grün, wenn der Ladeweg bei fehlender Naht heimlich auf den geteilten Speicher zurückfiele
        // und damit im Paket-Test das echte Cache-Verzeichnis beschriebe — genau davor schützt er.
        #expect(await PosterDiskStore.shared.data(for: url) == nil)
    }
}

private struct PosterTestNetworkForbidden: Error {}

/// Ein Ladeweg, der beim ersten Aufruf stehen bleibt, bis er freigegeben wird — damit ein Test den
/// einen Netz-Platz besetzen kann, ohne auf Zeit zu bauen.
private actor ParkingByteLoader {
    private let data: Data
    private(set) var requested: [URL] = []
    private var release: CheckedContinuation<Void, Never>?
    private var parkedSignal: CheckedContinuation<Void, Never>?
    private var didPark = false

    init(data: Data) { self.data = data }

    func load(_ url: URL) async throws -> Data {
        requested.append(url)
        didPark = true
        parkedSignal?.resume()
        parkedSignal = nil
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            release = continuation
        }
        return data
    }

    func waitUntilParked() async {
        if didPark { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            parkedSignal = continuation
        }
    }

    func releaseAll() {
        release?.resume()
        release = nil
    }
}
