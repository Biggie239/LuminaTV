import Foundation
import os
import IPTVKeyVending
import IPTVMetadata
import SwiftUI

/// Stößt das Abholen des zentralen TMDB-Schlüssels an (`/v1`) — beim Start und bei der Rückkehr in
/// den Vordergrund (B-902, PR 3). TMDB ist in 2.0 ab Werk an (ADR 0013); es gibt keinen Schalter.
///
/// **Bewusst still.** Der Abruf blockiert nichts und meldet nichts. Ein Erststart ohne Netz zeigt
/// keinen Fehler; der Schlüssel kommt, sobald der nächste Anlass gelingt. Im Simulator gibt es keine
/// Echtheitsprüfung: Der Vendor hält dort mit `unsupported` an, und die App zeigt Anbieterdaten.
///
/// **Dies ist der einzige Abholweg (Invariante I4).** Der TheTVDB-Abholweg (`/v2`) entfiel im selben
/// PR. Die Attest-Kennung der Installation (`VendedKeyState.attestKeyIDDefaultsKey`) gehört diesem Weg,
/// und der Dienst verlangt, dass der Zähler jeder Assertion steigt. Zwei Wege, die sich überholen,
/// ließen ihn das Gerät als `untrusted` einstufen — darum darf nie ein zweiter Weg dazukommen.
///
/// **Gelesen wird der Schlüssel ab PR 4a** von den Karten (über die Zugangsfabrik). Bis dahin liegt
/// er nur im Schlüsselbund.
@MainActor
enum TMDBKeyVendingBootstrap {
    static let vendor: MetadataKeyVendor? = {
        guard let url = HTTPKeyVendorTransport.productionURL else { return nil }
        return MetadataKeyVendor(
            keyTransport: HTTPKeyVendorTransport(baseURL: url),
            attestation: DeviceCheckAttestation(),
            store: TMDBKeyConfiguration.vendedKeyStore
        )
    }()

    private static let logger = Log.keyVending

    static func refreshIfNeeded() async {
        logger.info("Ausloeser gefeuert, Dienst=\(vendor != nil, privacy: .public)")
        await vendor?.refreshIfNeeded()
    }

    /// **Ob die Einstellungen einen Hinweis zeigen sollen** (B-794) — `nil`, wenn alles in Ordnung
    /// ist oder der Ausfall den Nutzer nichts angeht. Der brauchbare Schlüssel wird hier aus dem
    /// Schlüsselbund gelesen; die Regel bleibt eine reine, im Paket geprüfte Funktion.
    static func currentNotice() async -> MetadataKeyVendingNotice? {
        KeyVendingNoticeRule.notice(
            for: await vendor?.haltedReason,
            hasUsableKey: TMDBKeyConfiguration.resolvedKey() != nil
        )
    }
}

extension View {
    /// Hängt den Abholweg an den App-Einstieg. Mehrfaches Auslösen ist ausdrücklich in Ordnung —
    /// der Abruf selbst entscheidet, ob etwas zu tun ist, und fasst gleichzeitige Anlässe zusammen.
    ///
    /// `isReleased`: erst nach der Startfreigabe des Resets (`AppEntryView.hasMountedBootstrap`). Der
    /// Vendor prüft zusätzlich selbst Sperre und Reset-Epoche — ein Abruf, der einen Reset überlebt,
    /// trägt nichts nach.
    func vendsTMDBKeyInBackground(scenePhase: ScenePhase, isReleased: Bool) -> some View {
        modifier(TMDBKeyVendingModifier(scenePhase: scenePhase, isReleased: isReleased))
    }
}

private struct TMDBKeyVendingModifier: ViewModifier {
    let scenePhase: ScenePhase
    let isReleased: Bool

    func body(content: Content) -> some View {
        let isActive = scenePhase == .active && isReleased
        content.task(id: isActive) {
            guard isActive else { return }
            await TMDBKeyVendingBootstrap.refreshIfNeeded()
        }
    }
}

/// **Die Zugangsfabrik der TMDB-Datenpfade** (B-902 PR 4a, Plan Abschnitt 4): Schlüssel, Transport und
/// Ablehnungsmeldung in einem Wert für `TMDBAccess`.
///
/// Sie liegt in der App und nicht im Paket, weil `IPTVMetadata` den Abholweg (`IPTVKeyVending`) nicht
/// kennen darf. **Aufgerufen wird sie bei jedem Netzversuch** und erst nach dem Blick in den Cache;
/// der Schlüssel wird jedes Mal frisch gelesen, damit ein erneuerter sofort greift. Der Abdruck reist
/// mit, damit eine verspätete Ablehnung einen neueren Schlüssel nie verwirft. `nil`: kein Schlüssel,
/// also kein Netz — gespeicherte TMDB-Daten erscheinen trotzdem.
enum TMDBAccessFactory {
    static func makeAccess() -> TMDBAccess? {
        makeAccess(resolveKey: { TMDBKeyConfiguration.resolvedKey() }, transport: .live)
    }

    static func makeAccess(resolveKey: () -> ResolvedTMDBKey?, transport: TMDBTransport) -> TMDBAccess? {
        resolveKey().map { key in
            TMDBAccess(key: key, transport: transport, reportRejection: { fingerprint in
                await TMDBKeyVendingBootstrap.vendor?.discardAndRefresh(matching: fingerprint)
            })
        }
    }
}
