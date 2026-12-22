import Foundation
import IPTVModels
import IPTVParsing
import IPTVProviders
import os

/// Geschlossenes Ergebnis eines Verbindungstests — bewusst KEIN roher `Error` als Payload:
/// `URLError` trägt die credential-behaftete fehlgeschlagene URL im `userInfo` (ADR 0002 /
/// `ImportError.network`-Lektion aus PR #11). Der Tester bildet jeden Fehlerfall auf einen der
/// festen Fälle ab, bevor er nach außen dringt.
public enum ConnectionTestOutcome: Sendable, Equatable {
    /// Xtream: `channelCount` ist `nil` (Auth prüft keine Kanalliste). M3U: Anzahl geparster Einträge.
    case success(channelCount: Int?)
    /// Anbieter lehnt die Zugangsdaten ab (Xtream `auth != 1`).
    case rejected
    /// Der Anbieter meldet den Zugang als abgelaufen (B-892).
    case expired
    /// Der Server nimmt die Anmeldung nicht an (Xtream, 401 oder 404; B-994).
    case loginNotAccepted
    /// Netz-/Server-Fehler oder Timeout.
    case unreachable
    /// Antwort ist unlesbar (kaputtes JSON, kaputte/leere Playlist).
    case badResponse
    /// Eingabe/Payload selbst ist unbrauchbar (auch `.stalker`, noch nicht unterstützt).
    case invalidInput
}

/// Prüft Zugangsdaten/Playlist-URL, bevor eine Quelle gespeichert wird. Konsumiert dasselbe
/// Secret-Encoding wie `AddSourceView.encodeSecret()` (M3U: URL-UTF-8, Xtream:
/// `XtreamCredentialPayload`-JSON) — keine doppelte Encoding-Logik.
public struct ConnectionTester: Sendable {
    private let transport: HTTPTransport
    private let timeout: Duration

    public init(transport: HTTPTransport, timeout: Duration = .seconds(10)) {
        self.transport = transport
        self.timeout = timeout
    }

    /// Führt den Test durch. Wirft nie — die UI braucht keinen `catch`, sondern schaltet
    /// direkt auf das passende `ConnectionTestOutcome`. Läuft im Timeout-Race: antwortet der
    /// Anbieter nicht innerhalb von `timeout`, gilt die Quelle als `.unreachable`.
    public func test(kind: SourceKind, secret: Data) async -> ConnectionTestOutcome {
        switch kind {
        case .xtream:
            return await race { await testXtream(secret: secret) }
        case .m3uURL:
            return await race { await testM3U(secret: secret) }
        case .stalker:
            return .invalidInput
        }
    }

    /// Race Probe vs. Timeout über eine Continuation statt `withTaskGroup`: eine Task-Gruppe
    /// wartet beim Scope-Ende auf ALLE Kinder — ein Transport, der Cancellation ignoriert
    /// (festgefahrener Callback), würde den Timeout-Gewinn also doch blockieren. Hier resümiert
    /// der erste Gewinner die Continuation; ein hängender Probe-Task wird verwaist (per
    /// `cancel()` benachrichtigt, aber nicht abgewartet) statt den Aufrufer zu blockieren.
    private func race(_ probe: @escaping @Sendable () async -> ConnectionTestOutcome) async -> ConnectionTestOutcome {
        let timeout = self.timeout
        return await withCheckedContinuation { continuation in
            // Genau-einmal-Resume: wer das Flag zuerst kippt, darf resümieren.
            let hasResumed = OSAllocatedUnfairLock(initialState: false)
            @Sendable func claimResume() -> Bool {
                hasResumed.withLock { resumed in
                    if resumed { return false }
                    resumed = true
                    return true
                }
            }

            let probeTask = Task {
                let outcome = await probe()
                if claimResume() { continuation.resume(returning: outcome) }
            }
            Task {
                try? await Task.sleep(for: timeout)
                if claimResume() {
                    probeTask.cancel()
                    continuation.resume(returning: .unreachable)
                }
            }
        }
    }

    private func testM3U(secret: Data) async -> ConnectionTestOutcome {
        guard let url = try? ProviderAccess.m3uPlaylistURL(secret: secret),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return .invalidInput
        }
        let data: Data
        do {
            data = try await transport.data(url)
        } catch {
            return .unreachable
        }
        // Kaputte ODER leere Playlist → unbrauchbare Antwort; sonst Kanalzahl als Bonus-Info.
        guard let items = try? M3UParser().parse(data), !items.isEmpty else {
            return .badResponse
        }
        return .success(channelCount: items.count)
    }

    private func testXtream(secret: Data) async -> ConnectionTestOutcome {
        guard let client = try? ProviderAccess.xtreamClient(secret: secret, transport: transport) else {
            return .invalidInput
        }
        do {
            _ = try await client.authenticate()
            return .success(channelCount: nil)
        } catch let error as XtreamError {
            return outcome(for: error)
        } catch {
            return .unreachable
        }
    }

    private func outcome(for error: XtreamError) -> ConnectionTestOutcome {
        switch error {
        case .authFailed:
            return .rejected
        case .accountExpired:
            return .expired
        case .loginNotAccepted:
            return .loginNotAccepted
        case .transport:
            return .unreachable
        case .decoding, .invalidURL:
            return .badResponse
        }
    }
}
