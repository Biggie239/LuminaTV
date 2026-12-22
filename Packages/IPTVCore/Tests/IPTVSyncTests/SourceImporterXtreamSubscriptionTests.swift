import Testing
import Foundation
import IPTVModels
@testable import IPTVProviders
@testable import IPTVSync

/// B-892: Abo-Laufzeit im Xtream-Import — eigene Datei, weil `SourceImporterXtreamTests` am
/// `type_body_length`-Deckel steht. Fixtures wie dort, keine echten Zugangsdaten.
private let xtreamAuthSuccessJSON = """
{
  "user_info": { "username": "demo_user", "auth": 1, "status": "Active", "exp_date": "1893456000", "is_trial": "0" }
}
"""

/// B-892: Das frühere Beispiel für abgelehnte Zugangsdaten war in Wahrheit ein abgelaufener Zugang
/// (`status` „Expired"). Es lebt hier als eigener Fall weiter.
private let xtreamAuthExpiredJSON = """
{
  "user_info": { "username": "demo_user", "auth": 0, "status": "Expired", "exp_date": "0", "is_trial": "0" }
}
"""

private let xtreamLiveStreamsJSON = """
[
  { "num": 1, "name": "BBC One", "stream_type": "live", "stream_id": 101, "category_id": "1" }
]
"""

private let xtreamLiveCategoriesJSON = """
[
  { "category_id": "1", "category_name": "News", "parent_id": 0 }
]
"""

@Suite struct SourceImporterXtreamSubscriptionTests {
    private func makeSnapshot() -> SourceSnapshot {
        SourceSnapshot(id: UUID(), kind: .xtream, displayName: "Xtream-Quelle", credentialRef: UUID(), createdAt: Date())
    }

    private func makePayload() -> XtreamCredentialPayload {
        XtreamCredentialPayload(host: "provider.example", port: 8080, username: "demo_user", password: "secret", https: false)
    }

    private func stubTransport(routes: [String?: Data]) -> HTTPTransport {
        HTTPTransport { url in
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let action = components?.queryItems?.first(where: { $0.name == "action" })?.value
            guard let data = routes[action] else { throw URLError(.fileDoesNotExist) }
            return data
        }
    }

    /// B-892: Ein abgelaufener Zugang meldet sich eigens, und der vorhandene Bestand bleibt stehen.
    @Test func importXtreamWithExpiredAccountThrowsAccountExpiredAndKeepsCatalog() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())

        let first = SourceImporter(transport: stubTransport(routes: [
            nil: Data(xtreamAuthSuccessJSON.utf8),
            "get_live_categories": Data(xtreamLiveCategoriesJSON.utf8),
            "get_live_streams": Data(xtreamLiveStreamsJSON.utf8)
        ]), store: store, cache: cache)
        _ = try await first.import(source)
        let before = try await cache.channels(sourceID: source.id).count
        #expect(before > 0)

        let expired = SourceImporter(
            transport: stubTransport(routes: [nil: Data(xtreamAuthExpiredJSON.utf8)]),
            store: store, cache: cache
        )
        do {
            _ = try await expired.import(source)
            Issue.record("import(_:) hätte werfen müssen")
        } catch ImportError.accountExpired {
            // erwartet
        } catch {
            Issue.record("Falscher Fehlertyp: \(error)")
        }
        #expect(try await cache.channels(sourceID: source.id).count == before)
    }

    /// B-994: Antwortet der Server auf die Anmeldung mit 404, meldet der Import das eigens, und der
    /// vorhandene Bestand bleibt stehen.
    @Test func importXtreamWithLoginAnswered404ThrowsLoginNotAcceptedAndKeepsCatalog() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())

        _ = try await SourceImporter(transport: stubTransport(routes: [
            nil: Data(xtreamAuthSuccessJSON.utf8),
            "get_live_categories": Data(xtreamLiveCategoriesJSON.utf8),
            "get_live_streams": Data(xtreamLiveStreamsJSON.utf8)
        ]), store: store, cache: cache).import(source)
        let before = try await cache.channels(sourceID: source.id).count
        #expect(before > 0)

        let refused = SourceImporter(
            transport: HTTPTransport { _ in throw URLError.badServerResponse(status: 404) },
            store: store, cache: cache
        )
        do {
            _ = try await refused.import(source)
            Issue.record("import(_:) hätte werfen müssen")
        } catch ImportError.loginNotAccepted {
            // erwartet
        } catch {
            Issue.record("Falscher Fehlertyp: \(error)")
        }
        #expect(try await cache.channels(sourceID: source.id).count == before)
    }

    /// B-892: Die Anmeldung legt Ablaufdatum und Testzugang auf der lokalen Meta-Zeile ab; ein
    /// späteres `exp_date: null` (unbefristet) löscht das Datum wieder.
    @Test func importXtreamStoresSubscriptionAndClearsItWhenProviderDropsDate() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let store = InMemoryCredentialStore()
        let source = makeSnapshot()
        try seedSource(source, in: container)
        try store.save(credentialRef: try #require(source.credentialRef), secret: try makePayload().encoded())

        let trialJSON = """
        { "user_info": { "auth": 1, "status": "Active", "exp_date": 1893456000, "is_trial": "1" } }
        """
        let routes: [String?: Data] = [
            "get_live_categories": Data(xtreamLiveCategoriesJSON.utf8),
            "get_live_streams": Data(xtreamLiveStreamsJSON.utf8)
        ]
        var withTrial = routes
        withTrial[nil] = Data(trialJSON.utf8)
        _ = try await SourceImporter(transport: stubTransport(routes: withTrial), store: store, cache: cache)
            .import(source)
        let stored = try #require(try await cache.storedSubscription(sourceID: source.id))
        #expect(stored == ProviderSubscription(expiresAt: Date(timeIntervalSince1970: 1_893_456_000), isTrial: true))

        let unlimitedJSON = """
        { "user_info": { "auth": 1, "status": "Active", "exp_date": null, "is_trial": "0" } }
        """
        var unlimited = routes
        unlimited[nil] = Data(unlimitedJSON.utf8)
        _ = try await SourceImporter(transport: stubTransport(routes: unlimited), store: store, cache: cache)
            .import(source)
        #expect(try await cache.storedSubscription(sourceID: source.id) == ProviderSubscription(expiresAt: nil, isTrial: false))
    }

    /// Ein Schreiber ohne Laufzeit lässt die gespeicherte stehen; ein Wert ohne Datum entfernt sie (B-892).
    @Test func storingALimitKeepsOrReplacesTheSubscription() async throws {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        let cache = ChannelCacheRepository.make(modelContainer: container)
        let source = makeSnapshot()
        try seedSource(source, in: container)
        let soon = ProviderSubscription(expiresAt: Date(timeIntervalSince1970: 1_893_456_000), isTrial: false)
        try await cache.storeConnectionLimit(sourceID: source.id, accountDigest: "a", maxConnections: 1, subscription: soon)
        try await cache.storeConnectionLimit(sourceID: source.id, accountDigest: "a", maxConnections: 1, subscription: nil)
        #expect(try await cache.storedSubscription(sourceID: source.id) == soon)

        let removed = ProviderSubscription(expiresAt: nil, isTrial: false)
        try await cache.storeConnectionLimit(sourceID: source.id, accountDigest: "a", maxConnections: 1, subscription: removed)
        #expect(try await cache.storedSubscription(sourceID: source.id) == removed)
    }
}
