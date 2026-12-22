import Foundation
import Security
import Testing
@testable import IPTVSync

/// B-738: Marker-Ort auf tvOS. Kein Schlüsselbund-Zugriff — der liefert im Paket −34018
/// und entwertete den Test still (B-705). Persistenz läuft app-gehostet.
@Suite struct AppResetKeychainMarkerTests {
    /// Reiner Stringvergleich der drei Produktions-Bereichsnamen. Ein Literal an jeder
    /// Produktionsstelle, hier der Nachweis, dass sie nicht zusammenfallen.
    @Test func resetMarkerServiceIsDisjointFromCredentialsAndInstall() {
        let marker = KeychainAppResetStateStore.productionService
        let credentials = KeychainServiceWideDeletion.productionService
        let install = "de.lokalwerk.iptv.install"

        #expect(marker == FileAppResetStateStore.directoryName)
        #expect(credentials == "de.lokalwerk.iptv.credentials")
        #expect(marker != credentials)
        #expect(marker != install)
        #expect(credentials != install)
    }

    /// Dateiweg wirft Cocoa, Schlüsselbundweg OSStatus — die Karte zeigt den Code
    /// nur, wenn der Bereich in der Positivliste steht. Der Nachweis, dass die
    /// beiden Ablagewege verschiedene Bereichsnamen tragen, nicht nur verschieden
    /// kommentiert sind.
    @Test func keychainMarkerErrorsUseOSStatusDomainNotCocoa() {
        let error = KeychainAppResetStateStore.StoreError(status: errSecDecode)
        let nsError = error as NSError
        #expect(nsError.domain == NSOSStatusErrorDomain)
        #expect(nsError.domain != NSCocoaErrorDomain)
        #expect(nsError.code == Int(errSecDecode))
    }

    @Test func withoutProtectedFileMarkerAcceptsARootThatTheThrowingInitRejects() {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "reset-tvos-fabrik-\(UUID().uuidString)", directoryHint: .isDirectory)
        let marker = root
            .appending(path: FileAppResetStateStore.directoryName, directoryHint: .isDirectory)
            .appending(path: FileAppResetStateStore.fileName)

        #expect(throws: DirectoryTreeResetError.rootContainsResetMarker) {
            try DirectoryTreeReset(roots: [root], protectedURL: marker)
        }

        let reset = DirectoryTreeReset.withoutProtectedFileMarker(roots: [root])
        #expect(reset.roots == [root])
    }
}
