import Foundation
import IPTVModels

/// Das Ergebnis eines Abrufs einer externen EPG-Quelle.
enum EPGRefreshOutcome: Equatable, Sendable {
    /// Neuer Stand sichtbar; `truncated`, wenn auf die Sendungsgrenze gekürzt wurde.
    case updated(count: Int, truncated: Bool)
    /// Gescheitert; das Wort steht im Status, der bisherige Stand bleibt sichtbar.
    case failed(EPGProgrammeFailureWord)
    /// Der Auftrag war überholt (Quelle gelöscht, Prüfung verneint): kein Schreiben, kein Wort.
    case superseded
}

/// **Der Abrufweg für EINE externe EPG-Quelle** (B-905, Plan §4.4, §7.2; `refreshEPGSource`).
///
/// Bestand `sourceID = entryID`, nur Programmtabellen. Ablauf: Anmelden → Adresse laden → Download
/// (gezählt, mit Weiterleitungsregel) → Entpacken → XMLTV-Prüfung → neue Generation → Umschwenk
/// mit „Altpool behalten". Fehler setzen ein festes Wort; der bisherige Stand bleibt sichtbar.
///
/// Noch kein Produktivaufrufer: Die Automatik (Koordinator, Fälligkeit) folgt in PR 5. Die
/// Auftragsprüfung hängt an drei Stellen (`EPGOrderGuard`); produktiv ist sie `EPGOrderCheck`
/// (`make`), Tests setzen Attrappen ein.
///
/// **Abbruch setzt nie ein Wort:** `CancellationError` verlässt den Ablauf unverändert, und vor
/// jedem Fehlerwort wird der Abbruch erneut geprüft.
struct EPGSourceRefresher: Sendable {
    let cache: ChannelCacheRepository
    /// Die Adresse dieses Geräts; `nil` heißt „fehlt auf diesem Gerät".
    let loadAddress: @Sendable (UUID) async throws -> String?
    /// Der Transport: Adresse und Byte-Deckel → Temp-Datei. Der Ablauf löscht sie.
    let download: @Sendable (URL, Int) async throws -> URL
    let orderGuard: any EPGOrderGuard
    var limits: EPGExternalLimits = .standard
    var clock: @Sendable () -> Date = { Date() }
    var workingDirectory: URL = FileManager.default.temporaryDirectory
    /// Meldet den Auftrag, sobald er angemeldet ist — noch unter dem Tor (B-905 PR 5c, E-2 (b)).
    var onAdmitted: (@Sendable (EPGOrder) -> Void)?

    /// Der Produktionsweg: mit der echten Auftragsprüfung auf dem Container des Caches.
    static func make(
        cache: ChannelCacheRepository,
        loadAddress: @escaping @Sendable (UUID) async throws -> String?,
        download: @escaping @Sendable (URL, Int) async throws -> URL
    ) -> EPGSourceRefresher {
        EPGSourceRefresher(cache: cache, loadAddress: loadAddress, download: download, orderGuard: cache.orderCheck)
    }

    /// Ein Schritt des Ablaufs: weiter mit einem Wert oder Ende mit einem Ergebnis.
    private enum Step<Value> {
        case next(Value)
        case stop(EPGRefreshOutcome)
    }

    /// Ein heruntergeladener, entpackter und geprüfter Feed samt seinen Temp-Dateien.
    private struct PreparedFeed {
        let feedURL: URL
        let temps: [URL]
        func cleanUp() { for temp in temps { try? FileManager.default.removeItem(at: temp) } }
    }

    func refreshEPGSource(
        entryID: UUID, onBatch: (@Sendable (Int) -> Void)? = nil
    ) async throws -> EPGRefreshOutcome {
        // 1. Anmelden und 2. Adresse lesen — in einem Bereich unter dem Tor der Quelle (Plan §7.2
        // Punkt 1): Kennung, Adressfassung und Adresse stammen aus einem Stand, kein
        // Adresswechsel liegt dazwischen. Die Adresse wird erst nach dem Anmelden gelesen.
        let admission: EPGExternalAdmission?
        do {
            admission = try await cache.beginExternalProgrammeAttempt(
                entryID: entryID, at: clock(), orderGuard: orderGuard, onAdmitted: onAdmitted, loadAddress: loadAddress
            )
        } catch ImportError.sourceRemoved {
            return .superseded
        }
        guard let admission else { return .superseded }
        let order = admission.order
        // Ein Lauf, der während der Anmeldung abgebrochen wurde (Widerruf, Reset), geht nicht weiter.
        try Task.checkCancellation()

        // 3. Download. 4. Entpacken. 5. XMLTV-Prüfung — außerhalb des Tors.
        let address: URL
        switch try await resolveAddress(admission) {
        case .stop(let outcome): return outcome
        case .next(let url): address = url
        }
        let feed: PreparedFeed
        switch try await fetchFeed(from: address, order) {
        case .stop(let outcome): return outcome
        case .next(let prepared): feed = prepared
        }
        defer { feed.cleanUp() }

        // 6. Neue Generation und Umschwenk (Plan §7.2 Punkt 2 und 3).
        do {
            let result = try await cache.replaceExternalProgrammes(
                order: order, feedURL: feed.feedURL, limits: limits, now: clock(), onBatch: onBatch,
                orderGuard: orderGuard
            )
            return .updated(count: result.count, truncated: result.truncated)
        } catch is EPGOrderSuperseded {
            return .superseded
        } catch ImportError.sourceRemoved {
            return .superseded
        } catch {
            return try await failOrCancel(order, error, fallback: .write)
        }
    }

    /// Die Adresse dieses Geräts. Fehlt sie oder ist sie unbrauchbar, gibt es keinen Abruf; das
    /// Vorhandene bleibt lesbar.
    private func resolveAddress(_ admission: EPGExternalAdmission) async throws -> Step<URL> {
        let order = admission.order
        let address: String?
        do {
            address = try admission.address.get()
        } catch {
            return .stop(try await fail(order, EPGFailureDiagnosis(
                word: .addressMissing, errorType: String(describing: type(of: error)),
                code: (error as NSError).code
            )))
        }
        guard let url = EPGFeedAddress.validated(address) else {
            return .stop(try await fail(order, EPGFailureDiagnosis(
                word: .addressMissing, errorType: "none", code: nil
            )))
        }
        return .next(url)
    }

    /// Download (gezählt), Entpacken (Deckel aus `limits`, ab Werk 384 MiB) und die XMLTV-Prüfung. Bei jedem Ausgang
    /// ohne Feed sind die Temp-Dateien bereits gelöscht.
    private func fetchFeed(from url: URL, _ order: EPGOrder) async throws -> Step<PreparedFeed> {
        let downloaded: URL
        do {
            downloaded = try await download(url, limits.downloadBytes)
        } catch {
            return .stop(try await failOrCancel(order, error, fallback: .download))
        }
        var temps = [downloaded]
        let feedURL: URL
        do {
            if let unpacked = try EPGFeedUnpacker.unpackIfNeeded(
                at: downloaded, outputLimit: limits.unpackedBytes, workingDirectory: workingDirectory
            ) {
                temps.append(unpacked)
                feedURL = unpacked
            } else {
                feedURL = downloaded
            }
        } catch {
            PreparedFeed(feedURL: downloaded, temps: temps).cleanUp()
            return .stop(try await failOrCancel(order, error, fallback: .unpack))
        }
        guard EPGFeedUnpacker.mayContainXMLTV(at: feedURL) else {
            PreparedFeed(feedURL: feedURL, temps: temps).cleanUp()
            return .stop(try await fail(order, EPGFailureDiagnosis(
                word: .notXMLTV, errorType: "none", code: nil
            )))
        }
        // Kein CDATA-Abschnitt über dem Deckel: `XMLParser` übergäbe ihn am Stück.
        // Abgelehnt wird vor dem Parsen, der alte Stand bleibt.
        // UTF-16/UTF-32 und unbekannte Kodierungen werden als `notXMLTV` abgelehnt; der
        // Deckel gilt für die UTF-8-Ausgabe des Parsers.
        do {
            let verdict = try EPGFeedCDATAScan.check(feedURL, limit: limits.cdataSectionBytes)
            if verdict != .passes {
                PreparedFeed(feedURL: feedURL, temps: temps).cleanUp()
                let word: EPGProgrammeFailureWord = verdict == .sectionTooLarge ? .tooLarge : .notXMLTV
                return .stop(try await fail(order, EPGFailureDiagnosis(word: word, errorType: "feed", code: nil)))
            }
        } catch {
            PreparedFeed(feedURL: feedURL, temps: temps).cleanUp()
            return .stop(try await failOrCancel(order, error, fallback: .notXMLTV))
        }
        return .next(PreparedFeed(feedURL: feedURL, temps: temps))
    }

    /// Ein Fehler wird zum Wort, ein Abbruch nicht.
    private func failOrCancel(
        _ order: EPGOrder, _ error: Error, fallback: EPGProgrammeFailureWord
    ) async throws -> EPGRefreshOutcome {
        guard let diagnosis = EPGFailureDiagnosis.diagnose(error, fallback: fallback) else {
            throw CancellationError()
        }
        return try await fail(order, diagnosis)
    }

    /// **Fehlerwort schreiben** (Plan §7.2 Punkt 4): nur nach bestandener Prüfung, nie nach einem
    /// Abbruch. Das Protokoll trägt nur Wort, Fehlerart und Nummer.
    private func fail(
        _ order: EPGOrder, _ diagnosis: EPGFailureDiagnosis
    ) async throws -> EPGRefreshOutcome {
        try Task.checkCancellation()
        Log.epgSources.error("epg-extern-fehler \(diagnosis.logLine, privacy: .public)")
        do {
            let recorded = try await cache.recordProgrammeFailure(
                order: order, word: diagnosis.word, orderGuard: orderGuard
            )
            return recorded ? .failed(diagnosis.word) : .superseded
        } catch ImportError.sourceRemoved {
            return .superseded
        }
    }
}
