import Foundation
import Testing
import IPTVSync
@testable import IPTVPlayer_iOS

/// Welchen Satz der iCloud-Bereich zeigt (B-729).
///
/// Die Texte leben im App-Ziel, nicht im Paket — deshalb hier, im gehosteten Bündel.
///
/// **Geprüft wird die Auswahl, nicht der Wortlaut.** Der Wortlaut liegt als
/// `LocalizedStringKey` vor und ist nicht vergleichbar; ein Reflexions-Vergleich über
/// `String(describing:)` prüfte interne Struktur statt Anzeige und täuschte eine Prüfung nur
/// vor. Die Auswahl ist ohnehin die Zusage: Ein ausgeschalteter Abgleich schlägt den
/// Kontostand, und nur der Aus-Fall trägt den Satz über die nicht nachgereichten Änderungen.
@Suite struct CloudKitAccountStatusTextHostedTests {
    private static let alleKontostände: [CloudKitAccountAvailability] = [
        .available, .noAccount, .restricted, .temporarilyUnavailable, .unknown
    ]

    /// Der wichtigste Fall: Aus ist Aus, egal was das Konto sagt. Ohne diese Regel stünde neben
    /// einem angemeldeten Konto der Satz „wird über iCloud abgeglichen", während nichts abgleicht.
    @Test func aDisabledSwitchOutranksEveryAccountState() {
        for stand in Self.alleKontostände {
            #expect(
                CloudKitAccountStatusText.footerCase(for: stand, syncEnabled: false) == .syncDisabled,
                "Kontostand \(stand) hat den ausgeschalteten Abgleich überstimmt."
            )
        }
    }

    @Test func aReadyAccountWithSyncOnReportsSyncing() {
        #expect(CloudKitAccountStatusText.footerCase(for: .available, syncEnabled: true) == .syncing)
    }

    /// „Nicht bereit" heißt „kein Abgleich" und nie „kein Konto" — die Ursache wird nicht geraten.
    @Test func anAccountThatCannotSyncReportsTheNeutralCase() {
        for stand in Self.alleKontostände where !stand.allowsICloudSync {
            #expect(
                CloudKitAccountStatusText.footerCase(for: stand, syncEnabled: true) == .notSyncing,
                "Kontostand \(stand) wurde nicht als neutraler Fall geführt."
            )
        }
    }
}
