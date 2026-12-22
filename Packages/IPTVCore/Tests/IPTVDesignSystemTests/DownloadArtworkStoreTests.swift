import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import IPTVDesignSystem

/// B-677 Teil B: die lokale Ablage der Vorschaubilder.
///
/// Alle Fälle laufen über ein Temp-Verzeichnis und einen injizierten Ladeweg — kein Netz, keine
/// echte Ablage. Geprüft wird das **Verhalten der Ablage**, nicht die Bildqualität.
@Suite("DownloadArtworkStore")
struct DownloadArtworkStoreTests {
    /// Ein winziges, echtes PNG. Ein erfundener Byte-Haufen ginge nicht: Der Store dekodiert das
    /// Geladene und würde ihn zu Recht verwerfen.
    private static func samplePNG(size: Int = 8) -> Data {
        let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 0.4, green: 0.2, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        let image = context.makeImage()!
        let target = NSMutableData()
        let destination = CGImageDestinationCreateWithData(
            target, UTType.png.identifier as CFString, 1, nil
        )!
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        return target as Data
    }

    private static func makeRoot() -> URL {
        let root = URL(filePath: NSTemporaryDirectory())
            .appending(path: "artwork-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        return root
    }

    @Test("Speichert ein Bild und findet es wieder")
    func storesAndFinds() async {
        let store = DownloadArtworkStore(root: Self.makeRoot(), loadBytes: { _ in Self.samplePNG() })
        let rowID = UUID()

        #expect(await store.imageURL(rowID: rowID) == nil)
        await store.storeIfMissing(rowID: rowID, from: URL(string: "https://example.test/a.png")!)

        let url = await store.imageURL(rowID: rowID)
        #expect(url != nil)
        #expect(url?.lastPathComponent == "\(rowID.uuidString).jpg")
    }

    /// Der zweite Aufruf darf nicht erneut laden — sonst zahlte jede Anzeige der Liste erneut.
    @Test("Ein vorhandenes Bild wird nicht noch einmal geholt")
    func doesNotReloadExistingImage() async {
        let zaehler = Zaehler()
        let store = DownloadArtworkStore(root: Self.makeRoot(), loadBytes: { _ in
            await zaehler.hoch()
            return Self.samplePNG()
        })
        let rowID = UUID()
        let adresse = URL(string: "https://example.test/a.png")!

        await store.storeIfMissing(rowID: rowID, from: adresse)
        await store.storeIfMissing(rowID: rowID, from: adresse)

        #expect(await zaehler.stand == 1)
    }

    /// Zwei gleichzeitige Aufrufe für dieselbe Zeile dürfen keine halbe Datei
    /// hinterlassen. Ein doppelter Ladevorgang ist dabei ausdrücklich erlaubt — deshalb prüft der
    /// Test das Ergebnis, nicht die Zahl der Ladevorgänge.
    @Test("Gleichzeitige Aufrufe hinterlassen genau ein vollständiges Bild")
    func concurrentCallsLeaveOneIntactImage() async {
        let store = DownloadArtworkStore(root: Self.makeRoot(), loadBytes: { _ in
            // Die Unterbrechung ist der Punkt: Sie lässt beide Aufrufe an der Existenzprüfung
            // vorbei, also genau in das Fenster, das die Datei zerreißen könnte.
            try? await Task.sleep(for: .milliseconds(10))
            return Self.samplePNG()
        })
        let rowID = UUID()
        let adresse = URL(string: "https://example.test/a.png")!

        await withTaskGroup(of: Void.self) { gruppe in
            for _ in 0..<2 {
                gruppe.addTask { await store.storeIfMissing(rowID: rowID, from: adresse) }
            }
        }

        let url = await store.imageURL(rowID: rowID)
        #expect(url != nil)
        // Vollständig heißt: wieder dekodierbar. Eine halb geschriebene Datei wäre es nicht.
        let data = try? Data(contentsOf: url!)
        #expect(data != nil)
        #expect(decodePosterImage(data: data ?? Data()) != nil)
        // Und keine Baureste: nur die eine Zieldatei liegt im Verzeichnis.
        let verzeichnis = url!.deletingLastPathComponent()
        let inhalt = (try? FileManager.default.contentsOfDirectory(
            at: verzeichnis, includingPropertiesForKeys: nil
        )) ?? []
        #expect(inhalt.count == 1)
    }

    /// Ein Fehlschlag darf sich nicht selbst aussperren — sonst wäre die Heilung an der Anzeige
    /// nach dem ersten misslungenen Versuch für immer tot.
    @Test("Nach einem Fehlschlag ist ein neuer Versuch möglich")
    func failureStaysRetryable() async {
        let fehlschlag = Schalter()
        let store = DownloadArtworkStore(root: Self.makeRoot(), loadBytes: { _ in
            await fehlschlag.an ? nil : Self.samplePNG()
        })
        await fehlschlag.setzen(true)
        let rowID = UUID()
        let adresse = URL(string: "https://example.test/a.png")!

        await store.storeIfMissing(rowID: rowID, from: adresse)
        #expect(await store.imageURL(rowID: rowID) == nil)

        await fehlschlag.setzen(false)
        await store.storeIfMissing(rowID: rowID, from: adresse)
        #expect(await store.imageURL(rowID: rowID) != nil)
    }

    @Test("Entfernen löscht genau dieses Bild")
    func removeDeletesOnlyItsOwnImage() async {
        let store = DownloadArtworkStore(root: Self.makeRoot(), loadBytes: { _ in Self.samplePNG() })
        let bleibt = UUID()
        let geht = UUID()
        let adresse = URL(string: "https://example.test/a.png")!
        await store.storeIfMissing(rowID: bleibt, from: adresse)
        await store.storeIfMissing(rowID: geht, from: adresse)

        await store.remove(rowID: geht)

        #expect(await store.imageURL(rowID: bleibt) != nil)
        #expect(await store.imageURL(rowID: geht) == nil)
    }

    /// Der Kehraus ist die eigentliche Zusage: Zeile weg, Datei noch da → nächster Start räumt.
    @Test("Der Kehraus entfernt Bilder ohne Zeile")
    func sweepRemovesOrphans() async {
        let store = DownloadArtworkStore(root: Self.makeRoot(), loadBytes: { _ in Self.samplePNG() })
        let bekannt = UUID()
        let verwaist = UUID()
        let adresse = URL(string: "https://example.test/a.png")!
        await store.storeIfMissing(rowID: bekannt, from: adresse)
        await store.storeIfMissing(rowID: verwaist, from: adresse)

        await store.sweep(keepingRowIDs: [bekannt])

        #expect(await store.imageURL(rowID: bekannt) != nil)
        #expect(await store.imageURL(rowID: verwaist) == nil)
    }

    /// Das Verzeichnis darf nie im iCloud-Backup landen — dieselbe Regel wie bei den Filmen.
    @Test("Das Verzeichnis ist vom Backup ausgenommen")
    func directoryIsExcludedFromBackup() async throws {
        let store = DownloadArtworkStore(root: Self.makeRoot(), loadBytes: { _ in Self.samplePNG() })
        let rowID = UUID()
        await store.storeIfMissing(rowID: rowID, from: URL(string: "https://example.test/a.png")!)

        let verzeichnis = try #require(await store.imageURL(rowID: rowID)).deletingLastPathComponent()
        let werte = try verzeichnis.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(werte.isExcludedFromBackup == true)
    }


    /// **Die erste Schreibung gewinnt — für immer** (B-696).
    ///
    /// Der Test darüber prüft nur, dass die Datei nicht zerrissen wird; er benutzt zweimal
    /// dasselbe Bild und kann deshalb nicht sagen, WELCHES gewonnen hat. Genau das wird jetzt
    /// wichtig: Seit ein Vorschaubild auch von der Serienseite nachgetragen werden darf, können
    /// zwei Wege **verschiedene** Bilder bringen — und dann wäre ein Ersetzen kein Nachtragen
    /// mehr, sondern ein Austausch.
    ///
    /// Die beiden Aufrufe liefern unterscheidbar große Bilder. Der zweite kommt garantiert
    /// später, läuft aber an der Eingangsprüfung vorbei (sein Ladevorgang startete davor) — die
    /// Garantie muss also in der Schreibstelle sitzen, nicht am Eingang.
    @Test("Ein vorhandenes Bild wird nie ersetzt")
    func anExistingImageIsNeverReplaced() async {
        let zweiter = URL(string: "https://example.test/zweiter.png")!
        let store = DownloadArtworkStore(root: Self.makeRoot(), loadBytes: { url in
            if url == zweiter {
                // Später fertig — und trotzdem an der Eingangsprüfung vorbei, weil sein
                // Ladevorgang vor dem Schreiben des ersten begann.
                try? await Task.sleep(for: .milliseconds(50))
                return Self.samplePNG(size: 64)
            }
            return Self.samplePNG(size: 8)
        })
        let rowID = UUID()

        await withTaskGroup(of: Void.self) { gruppe in
            gruppe.addTask {
                await store.storeIfMissing(
                    rowID: rowID, from: URL(string: "https://example.test/erster.png")!
                )
            }
            gruppe.addTask { await store.storeIfMissing(rowID: rowID, from: zweiter) }
        }

        let url = await store.imageURL(rowID: rowID)
        let daten = try? Data(contentsOf: try #require(url))
        let bild = decodePosterImage(data: daten ?? Data())
        // Das kleine Bild war zuerst da und muss es bleiben.
        #expect(bild?.cgImage.width == 8)

        // Und auch ein späterer, ganz eigener Aufruf ändert daran nichts.
        await store.storeIfMissing(rowID: rowID, from: zweiter)
        let danach = try? Data(contentsOf: try #require(await store.imageURL(rowID: rowID)))
        #expect(decodePosterImage(data: danach ?? Data())?.cgImage.width == 8)
    }

    // MARK: - B-954: Freigabe-Prüfung am Transport- und Schreibpunkt

    @Test("Widerrufene Freigabe vor dem Transport startet keinen Abruf und schreibt nichts")
    func revokedAllowanceBeforeTransportNeverLoadsOrWrites() async {
        let zaehler = Zaehler()
        let store = DownloadArtworkStore(root: Self.makeRoot(), loadBytes: { _ in
            await zaehler.hoch()
            return Self.samplePNG()
        })
        let rowID = UUID()

        await store.storeIfMissing(
            rowID: rowID,
            from: URL(string: "https://example.test/gesperrt.png")!,
            isStillAllowed: { false }
        )

        #expect(await zaehler.stand == 0)
        #expect(await store.imageURL(rowID: rowID) == nil)
    }

    @Test("Widerruf während des Transports verhindert die Dateischreibung; erlaubter Abruf schreibt")
    func revokedAllowanceMidTransportNeverWritesFile() async {
        let freigabe = FreigabeSchalter(anfangs: true)
        let tor = TransportTor()
        let gesperrtURL = URL(string: "https://example.test/adult.png")!
        let erlaubtURL = URL(string: "https://example.test/kino.png")!
        let store = DownloadArtworkStore(root: Self.makeRoot(), loadBytes: { url in
            if url == gesperrtURL {
                await tor.warten()
            }
            return Self.samplePNG(size: 16)
        })
        let gesperrtID = UUID()
        let erlaubtID = UUID()

        let lauf = Task {
            await store.storeIfMissing(
                rowID: gesperrtID,
                from: gesperrtURL,
                isStillAllowed: { freigabe.erlaubt }
            )
        }
        await tor.warteAufEintritt()
        // Sperrwechsel mitten im Transport: Bytes kommen danach noch an, dürfen aber nicht geschrieben werden.
        freigabe.widerrufen()
        await tor.oeffnen()
        await lauf.value

        #expect(await store.imageURL(rowID: gesperrtID) == nil)

        // Gegenprobe: Ein weiterhin erlaubter Download schreibt seine Datei regulär.
        await store.storeIfMissing(
            rowID: erlaubtID,
            from: erlaubtURL,
            isStillAllowed: { true }
        )
        #expect(await store.imageURL(rowID: erlaubtID) != nil)
    }
}

/// Kleine Zähl-/Schalthilfen für die injizierten Ladewege — `Sendable` statt geteilter Variablen.
private actor Zaehler {
    private(set) var stand = 0
    func hoch() { stand += 1 }
}

private actor Schalter {
    private(set) var an = false
    func setzen(_ wert: Bool) { an = wert }
}

/// Synchron lesbare Freigabe für `@Sendable () -> Bool` (B-954).
private final class FreigabeSchalter: @unchecked Sendable {
    private let lock = NSLock()
    private var wert: Bool

    init(anfangs: Bool) { wert = anfangs }

    var erlaubt: Bool {
        lock.withLock { wert }
    }

    func widerrufen() {
        lock.withLock { wert = false }
    }
}

/// Deterministisches Gate für einen einzelnen Transport-Abruf im Test (B-954).
private actor TransportTor {
    private var eingetreten = false
    private var geoeffnet = false
    private var eintrittsWarter: CheckedContinuation<Void, Never>?
    private var torWarter: CheckedContinuation<Void, Never>?

    func warten() async {
        eingetreten = true
        eintrittsWarter?.resume()
        eintrittsWarter = nil
        guard !geoeffnet else { return }
        await withCheckedContinuation { continuation in
            if geoeffnet {
                continuation.resume()
            } else {
                torWarter = continuation
            }
        }
    }

    func warteAufEintritt() async {
        guard !eingetreten else { return }
        await withCheckedContinuation { continuation in
            if eingetreten {
                continuation.resume()
            } else {
                eintrittsWarter = continuation
            }
        }
    }

    func oeffnen() {
        geoeffnet = true
        torWarter?.resume()
        torWarter = nil
    }
}
