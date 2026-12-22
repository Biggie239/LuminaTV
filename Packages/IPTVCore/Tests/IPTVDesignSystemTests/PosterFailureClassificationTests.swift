import Foundation
import Testing
@testable import IPTVDesignSystem

/// B-753: **Die Trennlinie der Fehlerarten.**
///
/// Die Ersatzkette der Katalog-Kacheln haengt an dieser einen Unterscheidung. Fiele sie weg,
/// verdraengte ein einziger Netzaussetzer ein intaktes Anbieter-Cover fuer den Rest der Sitzung
/// — das Gegenteil der Entscheidung „Anbieter zuerst". Was der Aufrufer daraus macht, steht in
/// `PosterFailureMemo`; hier steht nur, wer welche Art bekommt.
///
/// Eigene Suite statt Anbau an `PosterImagePreheaterTests`: Jene Datei lag am Laengen-Gate, und
/// die Klassifikation ist ohnehin eine eigene Zusage.
@Suite struct PosterFailureClassificationTests {
    /// Kamen Bytes an, die kein Bild ergeben, ist die **Adresse** das Problem — genau der Fall
    /// einer Anbieter-Adresse, die auf eine Fehlerseite zeigt. Das darf dauerhaft gemerkt werden.
    @MainActor
    @Test func bytesThatAreNoImageAreADefinitiveFailure() async throws {
        let counter = ByteLoadCounter(data: Data("<html>404</html>".utf8))
        let url = try #require(URL(string: "https://example.com/not-an-image-\(UUID()).png"))
        let loader = PosterImagePreheater(failureLifetime: .seconds(30)) { url in
            try await counter.load(url)
        }

        let result = await loader.prefetch(
            url: url, targetSize: CGSize(width: 100, height: 150), displayScale: 2
        )

        #expect(result == .terminalFailure(.definitive))
        // Auch die aus dem Merker beantwortete Wiederholung nennt dieselbe Art — sonst leitete
        // der Aufrufer aus demselben Sachverhalt zwei verschiedene Entscheidungen ab.
        let wiederholung = await loader.prefetch(
            url: url, targetSize: CGSize(width: 100, height: 150), displayScale: 2
        )
        #expect(wiederholung == .terminalFailure(.definitive))
        #expect(await counter.count == 1)
    }

    /// Kamen gar keine Bytes an, sagt das ueber die Adresse **nichts**. Der Aufrufer darf das
    /// nur auf Zeit merken.
    @MainActor
    @Test func aFailedConnectionIsATransientFailure() async throws {
        let counter = ByteLoadCounter(error: URLError(.notConnectedToInternet))
        let url = try #require(URL(string: "https://example.com/offline-\(UUID()).png"))
        let loader = PosterImagePreheater(failureLifetime: .seconds(30)) { url in
            try await counter.load(url)
        }

        let result = await loader.prefetch(
            url: url, targetSize: CGSize(width: 100, height: 150), displayScale: 2
        )

        #expect(result == .terminalFailure(.transient))
    }

    /// Eine abgelaufene Frist ist ebenfalls kein Urteil ueber die Adresse — der haeufigste Fall
    /// bei einem langsamen Anbieter-Server.
    @MainActor
    @Test func anExpiredDeadlineIsATransientFailure() async throws {
        let counter = ByteLoadCounter(data: PosterImagePreheaterTests.validPNG, delay: .seconds(30))
        let url = try #require(URL(string: "https://example.com/slow-\(UUID()).png"))
        let loader = PosterImagePreheater(
            failureLifetime: .seconds(30), byteLoadTimeout: .milliseconds(40)
        ) { url in
            try await counter.load(url)
        }

        let result = await loader.prefetch(
            url: url, targetSize: CGSize(width: 100, height: 150), displayScale: 2
        )

        #expect(result == .terminalFailure(.transient))
    }
}
