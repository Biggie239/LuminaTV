import Foundation
import IPTVMetadata
import IPTVSync
import Testing
@testable import IPTVKeyVending

/// Die Hinweis-Generation (B-822, PR 5b; B-902): Ein Abruf, der **nach** dem ersten Zeichnen der
/// Einstellungen endgültig scheitert, ändert keinen Schlüssel. Ohne eigenen Zähler erführe die offene Seite nie
/// davon und zeigte den Hinweis erst nach Navigation oder Neustart.
@Suite struct MetadataKeyVendorNoticeGenerationTests {
    typealias Fixtures = KeyVendorFixtures
    typealias Transport = KeyVendorFixtures.KeyTransportSpy

    @Test func theKeyIsStableAndDeviceLocalAndSurvivesASourceReset() {
        #expect(TMDBKeyConfiguration.noticeGenerationKey == "tmdbKeyNoticeGeneration")
        #expect(SourceScopedDefaultsReset.preservedKeys.contains(TMDBKeyConfiguration.noticeGenerationKey))
        #expect(!SourceScopedDefaultsReset.matches(TMDBKeyConfiguration.noticeGenerationKey))
    }

    /// „Gesperrt" wechselt den Haltegrund genau einmal. Weitere Anläufe finden einen gehaltenen Vendor
    /// vor und ändern nichts mehr.
    @Test func blockedBumpsTheGenerationExactlyOnce() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorNoticeGenerationTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let transport = Transport()
        await transport.setChallengeResult(.failure(KeyVendingError.blocked))
        let vendor = Fixtures.makeVendor(
            transport: transport, store: Fixtures.Spy(), defaults: isolated.defaults
        )
        #expect(TMDBKeyConfiguration.noticeGeneration(defaults: isolated.defaults) == 0)

        await vendor.refreshIfNeeded()
        #expect(await vendor.haltedReason == .blocked)
        #expect(TMDBKeyConfiguration.noticeGeneration(defaults: isolated.defaults) == 1)

        await vendor.refreshIfNeeded()
        await vendor.refreshIfNeeded()
        #expect(TMDBKeyConfiguration.noticeGeneration(defaults: isolated.defaults) == 1, "gleicher Grund: kein Zählen")
    }

    /// „Nicht ausgewiesen" zählt erst beim **Halt** (nach der Versuchsgrenze), nicht bei den
    /// Zwischenversuchen — die ändern die Auskunft nicht.
    @Test func untrustedBumpsOnlyWhenTheAttemptLimitHalts() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorNoticeGenerationTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let transport = Transport()
        await transport.setChallengeResult(.failure(KeyVendingError.untrusted))
        let uhr = MutableClock()
        let vendor = Fixtures.makeVendor(
            transport: transport, store: Fixtures.Spy(), defaults: isolated.defaults, now: { uhr.value }
        )

        for attempt in 1..<MetadataKeyVendor.untrustedAttemptLimit {
            await vendor.refreshIfNeeded()
            uhr.advance(by: 2000)
            #expect(
                TMDBKeyConfiguration.noticeGeneration(defaults: isolated.defaults) == 0,
                "Zwischenversuch \(attempt) ändert die Auskunft nicht"
            )
        }
        await vendor.refreshIfNeeded()
        #expect(await vendor.haltedReason == .untrusted)
        #expect(TMDBKeyConfiguration.noticeGeneration(defaults: isolated.defaults) == 1)

        for _ in 0..<3 {
            uhr.advance(by: 2000)
            await vendor.refreshIfNeeded()
        }
        #expect(TMDBKeyConfiguration.noticeGeneration(defaults: isolated.defaults) == 1)
    }

    /// „Nicht unterstützt" (kein App Attest) hält ebenfalls, genau einmal.
    @Test func unsupportedBumpsTheGenerationExactlyOnce() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorNoticeGenerationTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let vendor = Fixtures.makeVendor(
            transport: Transport(), attestation: Fixtures.Attest(isSupported: false),
            store: Fixtures.Spy(), defaults: isolated.defaults
        )

        await vendor.refreshIfNeeded()
        await vendor.refreshIfNeeded()

        #expect(await vendor.haltedReason == .unsupported)
        #expect(TMDBKeyConfiguration.noticeGeneration(defaults: isolated.defaults) == 1)
    }

    /// Vorübergehendes (kein Netz, gedrosselt) hält nie und zählt deshalb nie.
    @Test(arguments: [KeyVendingError.unavailable, KeyVendingError.throttled])
    func temporaryFailuresNeverBump(_ outcome: KeyVendingError) async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorNoticeGenerationTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let transport = Transport()
        await transport.setChallengeResult(.failure(outcome))
        let uhr = MutableClock()
        let vendor = Fixtures.makeVendor(
            transport: transport, store: Fixtures.Spy(), defaults: isolated.defaults, now: { uhr.value }
        )

        for _ in 0..<4 {
            await vendor.refreshIfNeeded()
            uhr.advance(by: 2000)
        }

        #expect(TMDBKeyConfiguration.noticeGeneration(defaults: isolated.defaults) == 0)
    }

    /// **Die Regression zum Fund:** Erste Hinweisabfrage (die Seite wird gezeichnet) ergibt `nil`; danach
    /// scheitert der Abruf endgültig. Die Seite sieht nur ihren `@AppStorage`-Zähler. Hier steht der
    /// Vertrag dahinter: Der Zähler wechselt, und die erneute Abfrage mit denselben Eingaben, die die
    /// App benutzt (`haltedReason` und Schlüssel-Verfügbarkeit), liefert jetzt den Hinweis — ohne Schlüsselwechsel.
    ///
    /// Auf dieser Ebene und nicht als Hosted-Test, weil `TMDBKeyVendingBootstrap.currentNotice()` den
    /// Produktions-Vendor mit echtem Dienst und App Attest hält (nicht ersetzbar) und es für `Apple/Shared`
    /// kein UI-Testziel gibt; dass SwiftUI ein geändertes `@AppStorage` neu auswertet, ist Framework-Verhalten.
    @Test func aDelayedFailureAfterTheFirstRenderChangesTheCounterAndYieldsTheNotice() async throws {
        let isolated = try Fixtures.isolatedDefaults("MetadataKeyVendorNoticeGenerationTests")
        defer { isolated.defaults.removePersistentDomain(forName: isolated.name) }
        let transport = Transport()
        await transport.setChallengeResult(.failure(KeyVendingError.blocked))
        let store = Fixtures.Spy()
        let vendor = Fixtures.makeVendor(
            transport: transport, store: store, defaults: isolated.defaults
        )

        // Erstes Zeichnen: noch nichts versucht, also kein Hinweis.
        let noticeGenerationAtRender = TMDBKeyConfiguration.noticeGeneration(defaults: isolated.defaults)
        #expect(KeyVendingNoticeRule.notice(for: await vendor.haltedReason, hasUsableKey: false) == nil)

        await vendor.refreshIfNeeded()

        #expect(TMDBKeyConfiguration.vendedKey(store: store) == nil, "ein Scheitern legt keinen Schlüssel ab")
        #expect(
            TMDBKeyConfiguration.noticeGeneration(defaults: isolated.defaults) != noticeGenerationAtRender,
            "aber den Zähler, den die offene Seite beobachtet"
        )
        #expect(KeyVendingNoticeRule.notice(for: await vendor.haltedReason, hasUsableKey: false) == .blocked)
    }
}
