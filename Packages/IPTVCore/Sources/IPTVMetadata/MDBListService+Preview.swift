#if DEBUG
import Foundation
import IPTVModels
import IPTVSync
import SwiftData

/// **Nur DEBUG, nur für die Sichtprüfung** (Startargument `-MDBListPreviewTransport`, B-909 PR 4): ein Dienst ohne
/// Netzkontakt und ohne echten Schlüssel — der Transport beantwortet den Kontoabruf mit erfundenen Daten
/// (ein Schlüssel mit „bad“ bekommt `401`), der Schlüssel liegt nur im Arbeitsspeicher. So lassen sich die
/// Zustände der Karte im Simulator zeigen, ohne MDBList zu erreichen. Kommt nie in einen Release-Build.
///
/// **Vollständig von den echten App-Daten getrennt**: eigener In-Memory-Container für den
/// Wertungsspeicher und eine **eigene `UserDefaults`-Suite** für Kontozustand, Abdruck, Zähler und Merker.
/// Der Dienst fasst weder den regulären Container noch `UserDefaults.standard` an; ein `reconcile()` im Testmodus
/// sieht deshalb nie den echten Kontozustand neben dem leeren Test-Schlüsselbund und räumt ihn nie ab. Die Suite
/// wird bei jedem Start geleert, der Testmodus beginnt immer leer.
extension MDBListService {
    /// Name der eigenen Suite des Testmodus.
    public static let previewSuiteName = "de.lokalwerk.iptv.mdblist-preview"

    /// Warum der Testmodus nicht starten kann. **Es gibt keinen Ersatz:** weder den regulären Dienst noch
    /// `UserDefaults.standard` oder `UserDefaults()` — der Aufrufer zeigt MDBList als nicht
    /// verfügbar.
    public enum PreviewError: Error, Equatable {
        case suiteUnavailable
        case containerUnavailable
    }

    /// Ein frischer Testmodus-Dienst. Wirft, wenn die eigene Suite oder der eigene Container sich nicht öffnen lassen.
    public static func preview(
        openSuite: () -> UserDefaults? = { UserDefaults(suiteName: previewSuiteName) },
        makeContainer: () throws -> ModelContainer = { try ModelContainerFactory.makeInMemoryContainer() }
    ) throws -> MDBListService {
        guard let opened = openSuite() else { throw PreviewError.suiteUnavailable }
        // `UserDefaults` ist dokumentiert threadsicher, aber nicht als `Sendable` markiert.
        nonisolated(unsafe) let defaults = opened
        defaults.removePersistentDomain(forName: previewSuiteName)
        let container: ModelContainer
        do {
            container = try makeContainer()
        } catch {
            throw PreviewError.containerUnavailable
        }
        return previewService(container: container, defaults: defaults)
    }

    private static func previewService(container: ModelContainer, defaults: sending UserDefaults) -> MDBListService {
        MDBListService(
            modelContainer: container,
            defaults: defaults,
            transport: MDBListTransport { url in
                if url.query?.contains("bad") == true {
                    return MDBListTransport.Response(statusCode: 401, data: Data("{}".utf8))
                }
                let json = """
                {"username":"erfundener_nutzer","name":null,"plan":"Free","store_account_token":"erfundenes-token",
                 "rate_limit":1000,"rate_limit_remaining":997,"rate_limit_reset":\(Int(Date().timeIntervalSince1970) + 3_600)}
                """
                return MDBListTransport.Response(statusCode: 200, data: Data(json.utf8))
            },
            keyStore: PreviewKeyStore()
        )
    }
}

private final class PreviewKeyStore: CredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [UUID: Data] = [:]

    func save(credentialRef: UUID, secret: Data) throws { lock.withLock { storage[credentialRef] = secret } }

    func load(credentialRef: UUID) throws -> Data {
        try lock.withLock {
            guard let data = storage[credentialRef] else { throw KeychainCredentialStoreError.notFound }
            return data
        }
    }

    func delete(credentialRef: UUID) { lock.withLock { _ = storage.removeValue(forKey: credentialRef) } }
}
#endif
