import CloudKit
import CoreData
import Foundation
import Testing
@testable import IPTVSync

@Suite struct CloudKitSyncFailureTests {
    private enum TestError: Error {
        case userDefaultsUnavailable
    }

    private func makeDefaults() throws -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "CloudKitSyncFailureTests.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw TestError.userDefaultsUnavailable
        }
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    /// Alle gerätelokalen Schlüssel dieses Bereichs beginnen mit `icloud.`.
    private func icloudKeys(in defaults: UserDefaults) -> [String] {
        defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("icloud.") }.sorted()
    }

    // MARK: - Kein Fremdtext

    /// Der Kern des Datenschutz-Fundes: Egal welche der drei Textquellen etwas trägt und egal
    /// wie der Record heißt — in der Zeile stehen nur Domänen und Nummern.
    @Test func summaryCarriesNoForeignTextFromAnySource() {
        let geheimnisse = [
            "RECORD-NAME-DARF-NICHT-AUFTAUCHEN",
            "https://anbieter.example/live?username=bart&password=hunter2",
            "zone=Weiterschauen-Wohnzimmer",
            "abcdef0123456789",
        ]
        let teilfehler = NSError(
            domain: CKError.errorDomain,
            code: CKError.Code.serverRecordChanged.rawValue,
            userInfo: [
                NSDebugDescriptionErrorKey: geheimnisse[0] + " " + geheimnisse[1],
                NSLocalizedFailureReasonErrorKey: geheimnisse[2],
                NSLocalizedDescriptionKey: geheimnisse[3],
            ]
        )
        let sammel = NSError(
            domain: CKError.errorDomain,
            code: CKError.Code.partialFailure.rawValue,
            userInfo: [
                CKPartialErrorsByItemIDKey: [
                    CKRecord.ID(recordName: geheimnisse[0]): teilfehler
                ] as [AnyHashable: Error],
                NSDebugDescriptionErrorKey: geheimnisse[1],
            ]
        )

        let detail = CloudKitSyncFailureDetail(error: sammel)
        #expect(detail.domain == CKError.errorDomain)
        #expect(detail.code == CKError.Code.partialFailure.rawValue)
        #expect(detail.relatedCodes == [
            CloudKitSyncFailureCode(
                domain: CKError.errorDomain,
                code: CKError.Code.serverRecordChanged.rawValue
            )
        ])
        for geheimnis in geheimnisse {
            #expect(!detail.summary.contains(geheimnis))
        }
        #expect(detail.summary == "\(CKError.errorDomain)/\(CKError.Code.partialFailure.rawValue)"
            + " | kette=\(CKError.errorDomain)/\(CKError.Code.serverRecordChanged.rawValue)")
    }

    /// Auch die Domäne ist Fremdeingabe. Steht dort Klartext statt einer Framework-Konstante,
    /// fällt sie auf `<andere>` zurück, statt in die Zeile zu wandern.
    @Test func freeTextDomainIsReplaced() {
        let error = NSError(domain: "Fehler: token=hunter2 von bart@example.com", code: 7)
        let detail = CloudKitSyncFailureDetail(error: error)
        #expect(detail.domain == "<andere>")
        #expect(detail.summary == "<andere>/7")
        #expect(CloudKitSyncFailureDetail.safeDomain(CKError.errorDomain) == CKError.errorDomain)
        #expect(CloudKitSyncFailureDetail.safeDomain("") == "<andere>")
        #expect(CloudKitSyncFailureDetail.safeDomain(String(repeating: "a", count: 65)) == "<andere>")
    }

    // MARK: - Die Kette

    /// Alle vier Quellen der Kette landen in `relatedCodes`, sortiert und ohne Dubletten.
    @Test func relatedCodesFromAllSourcesAreSortedAndDeduplicated() {
        let doppelt = CKError.Code.unknownItem.rawValue
        let darunter = NSError(domain: CKError.errorDomain, code: doppelt)
        let einzeln = NSError(domain: NSCocoaErrorDomain, code: 134_419)
        let teilA = NSError(domain: CKError.errorDomain, code: CKError.Code.serverRecordChanged.rawValue)
        let teilB = NSError(domain: CKError.errorDomain, code: doppelt)
        let sammel = NSError(
            domain: CKError.errorDomain,
            code: CKError.Code.partialFailure.rawValue,
            userInfo: [
                NSUnderlyingErrorKey: darunter,
                NSDetailedErrorsKey: [einzeln],
                CKPartialErrorsByItemIDKey: [
                    CKRecord.ID(recordName: "A"): teilA,
                    CKRecord.ID(recordName: "B"): teilB,
                ] as [AnyHashable: Error],
            ]
        )

        let detail = CloudKitSyncFailureDetail(error: sammel)
        #expect(detail.relatedCodes == [
            CloudKitSyncFailureCode(domain: CKError.errorDomain, code: doppelt),
            CloudKitSyncFailureCode(
                domain: CKError.errorDomain,
                code: CKError.Code.serverRecordChanged.rawValue
            ),
            CloudKitSyncFailureCode(domain: NSCocoaErrorDomain, code: 134_419),
        ])
        #expect(detail.relatedCodes == detail.relatedCodes.sorted())
        #expect(CloudKitSyncFailureDetail(error: sammel).summary == detail.summary)
    }

    /// Tiefe gedeckelt: Der fünfte Knoten unter dem obersten fällt weg.
    @Test func chainDepthIsCapped() {
        var innerster = NSError(domain: "Ebene.fuenf", code: 5)
        for ebene in stride(from: 4, through: 1, by: -1) {
            innerster = NSError(
                domain: "Ebene.\(ebene)",
                code: ebene,
                userInfo: [NSUnderlyingErrorKey: innerster]
            )
        }
        let oben = NSError(domain: "Ebene.null", code: 0, userInfo: [NSUnderlyingErrorKey: innerster])

        let detail = CloudKitSyncFailureDetail(error: oben)
        #expect(detail.relatedCodes.map(\.code) == [1, 2, 3, 4])
        #expect(!detail.relatedCodes.contains(CloudKitSyncFailureCode(domain: "Ebene.fuenf", code: 5)))
    }

    /// Anzahl gedeckelt: Ein großer Ausgangskorb sprengt weder Zeile noch Protokoll.
    @Test func chainNodeCountIsCapped() {
        var korb: [AnyHashable: Error] = [:]
        for nummer in 1...100 {
            korb[CKRecord.ID(recordName: "record-\(nummer)")] =
                NSError(domain: CKError.errorDomain, code: nummer)
        }
        let sammel = NSError(
            domain: CKError.errorDomain,
            code: CKError.Code.partialFailure.rawValue,
            userInfo: [CKPartialErrorsByItemIDKey: korb]
        )

        let detail = CloudKitSyncFailureDetail(error: sammel)
        #expect(detail.relatedCodes.count == CloudKitSyncFailureDetail.maxNodes)
        // Sortiert abgestiegen, also die niedrigsten Nummern — und damit bei gleicher
        // Eingabe immer dieselbe Zeile.
        #expect(detail.relatedCodes.map(\.code) == Array(1...CloudKitSyncFailureDetail.maxNodes))
    }

    /// Die API-Grenze: Der oeffentliche Initializer ist der einzige Weg in den Typ, und er
    /// kanonisiert alles. Dass danach nichts mehr veraenderbar ist, haelt der Compiler fest —
    /// alle drei Felder sind `let`, eine Zuweisung von aussen uebersetzt nicht.
    @Test func publicInitCanonicalisesEverythingTheCallerHandsIn() {
        let unsortiert = [
            CloudKitSyncFailureCode(domain: NSCocoaErrorDomain, code: 134_419),
            CloudKitSyncFailureCode(domain: CKError.errorDomain, code: 14),
            CloudKitSyncFailureCode(domain: CKError.errorDomain, code: 14),
            CloudKitSyncFailureCode(domain: "Record CD_Source/GEHEIM?token=hunter2", code: 3),
        ]
        let detail = CloudKitSyncFailureDetail(
            domain: "Konto bart@example.com",
            code: 2,
            relatedCodes: unsortiert
        )

        #expect(detail.domain == "<andere>")
        #expect(detail.relatedCodes == [
            CloudKitSyncFailureCode(domain: "<andere>", code: 3),
            CloudKitSyncFailureCode(domain: CKError.errorDomain, code: 14),
            CloudKitSyncFailureCode(domain: NSCocoaErrorDomain, code: 134_419),
        ])
        #expect(!detail.summary.contains("hunter2"))
        #expect(!detail.summary.contains("GEHEIM"))
        #expect(!detail.summary.contains("bart@example.com"))
    }

    /// Auch eine von Hand uebergebene Kette bleibt gedeckelt.
    @Test func publicInitCapsAHandBuiltChain() {
        let viele = (1...100).map {
            CloudKitSyncFailureCode(domain: CKError.errorDomain, code: $0)
        }
        let detail = CloudKitSyncFailureDetail(domain: CKError.errorDomain, code: 2, relatedCodes: viele)
        #expect(detail.relatedCodes.count == CloudKitSyncFailureDetail.maxNodes)
        #expect(detail.relatedCodes.map(\.code) == Array(1...CloudKitSyncFailureDetail.maxNodes))
    }

    // MARK: - Der Speicher

    @Test @MainActor func storeKeepsFailureInMemoryAndWritesNothingToDisk() throws {
        let (defaults, _) = try makeDefaults()
        let store = CloudKitSyncStatusStore(
            defaults: defaults,
            accountStatusProvider: { .available },
            accountIdentityProvider: { "KONTO-A" }
        )
        let ende = Date(timeIntervalSince1970: 1_787_002_100)
        let fehlschlag = CloudKitSyncFailureDetail(
            domain: CKError.errorDomain,
            code: CKError.Code.partialFailure.rawValue,
            relatedCodes: [
                CloudKitSyncFailureCode(
                    domain: CKError.errorDomain,
                    code: CKError.Code.unknownItem.rawValue
                )
            ]
        )

        store.recordIfSuccessful(
            CloudKitSyncEventSnapshot(kind: .export, succeeded: false, endDate: ende, failure: fehlschlag)
        )
        #expect(store.lastSyncFailure == fehlschlag)
        #expect(store.lastSuccessfulSyncAt == nil)
        // Kern des Konto-Fundes: Ein Fehlschlag hinterlässt gerätelokal nichts, also kann
        // ihn auch kein später angemeldetes Konto erben.
        #expect(icloudKeys(in: defaults).isEmpty)

        store.recordIfSuccessful(
            CloudKitSyncEventSnapshot(kind: .import, succeeded: true, endDate: ende.addingTimeInterval(10))
        )
        #expect(store.lastSyncFailure == nil)
    }

    /// Ein neuer Speicher startet ohne Befund — der Fehlschlag überlebt den Prozess nicht.
    @Test @MainActor func failureDoesNotSurviveANewStore() throws {
        let (defaults, _) = try makeDefaults()
        let erster = CloudKitSyncStatusStore(
            defaults: defaults,
            accountStatusProvider: { .available },
            accountIdentityProvider: { "KONTO-A" }
        )
        erster.recordIfSuccessful(
            CloudKitSyncEventSnapshot(
                kind: .export,
                succeeded: false,
                endDate: Date(timeIntervalSince1970: 1_787_002_100),
                failure: CloudKitSyncFailureDetail(domain: CKError.errorDomain, code: 2)
            )
        )
        #expect(erster.lastSyncFailure != nil)

        let zweiter = CloudKitSyncStatusStore(
            defaults: defaults,
            accountStatusProvider: { .available },
            accountIdentityProvider: { "KONTO-B" }
        )
        #expect(zweiter.lastSyncFailure == nil)
    }

    /// Ohne Fehlerobjekt wird kein `CKError` erfunden, sondern eine eigene Domäne gesetzt.
    @Test @MainActor func failureWithoutErrorObjectIsMarkedAsUnspecified() throws {
        let (defaults, _) = try makeDefaults()
        let store = CloudKitSyncStatusStore(
            defaults: defaults,
            accountStatusProvider: { .available },
            accountIdentityProvider: { nil }
        )

        store.recordIfSuccessful(
            CloudKitSyncEventSnapshot(
                kind: .export, succeeded: false, endDate: Date(timeIntervalSince1970: 1_787_002_100)
            )
        )
        #expect(store.lastSyncFailure == .unspecified)
        #expect(store.lastSyncFailure?.summary == "IPTVSync.kein-fehlerobjekt/0")
    }

    /// Ein fehlgeschlagenes Setup ist kein Abgleichsfehler und bleibt folgenlos.
    @Test @MainActor func failedSetupIsNotRecorded() throws {
        let (defaults, _) = try makeDefaults()
        let store = CloudKitSyncStatusStore(
            defaults: defaults,
            accountStatusProvider: { .available },
            accountIdentityProvider: { nil }
        )

        store.recordIfSuccessful(
            CloudKitSyncEventSnapshot(
                kind: .setup, succeeded: false, endDate: Date(timeIntervalSince1970: 1_787_002_100)
            )
        )
        #expect(store.lastSyncFailure == nil)
    }
}
