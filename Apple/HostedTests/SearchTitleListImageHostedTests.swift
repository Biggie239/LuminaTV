import SwiftUI
import Testing
import UIKit
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P6-2 (Plan §30.d SH-B): Bildtest der Suche in Betriebsart — eine Karte je Titel, iPhone und iPad, hell und
/// dunkel, Standard und AX3. Der Test prüft die Kartenzahl und schreibt die Bilder in den Ordner der Umgebungsvariable
/// `SHB_DIR` (über `TEST_RUNNER_SHB_DIR` gesetzt); ohne sie bleibt es bei der Prüfung der Kartenzahl.
@MainActor
@Suite(.serialized) struct SearchTitleListImageHostedTests {
    struct Variant: Sendable, CustomTestStringConvertible {
        let device: String
        let size: CGSize
        let dark: Bool
        let ax3: Bool
        var testDescription: String { "\(device)-\(dark ? "dunkel" : "hell")-\(ax3 ? "AX3" : "Standard")" }
    }

    nonisolated static let variants: [Variant] = [("iPhone", CGSize(width: 393, height: 852)), ("iPad", CGSize(width: 820, height: 1_180))].flatMap { device in
        [false, true].flatMap { dark in [false, true].map { Variant(device: device.0, size: device.1, dark: dark, ax3: $0) } }
    }

    @Test(arguments: variants)
    func shBOneCardPerTitle(variant: Variant) async throws {
        let bed = try await SearchBed(
            gateOpen: true, interfaceStyle: variant.dark ? .dark : .light, size: variant.size,
            dynamicType: variant.ax3 ? .accessibility3 : .large
        )
        defer { bed.tearDown() }
        try await bed.type("Moon")
        await bed.waitShown(1)
        #expect(bed.shown.last?.cards.count == 1, "eine Karte je Titel")
        for _ in 0..<10 { await bed.settle() }
        guard let directory = ProcessInfo.processInfo.environment["SHB_DIR"] else { return }
        let url = URL(fileURLWithPath: directory).appendingPathComponent("SH-B-\(variant.testDescription).png")
        try #require(bed.image().pngData()).write(to: url)
    }
}
#endif
