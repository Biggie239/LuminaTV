import Foundation
import IPTVPresence

extension LocalPresenceLink {

    /// Bittet ein anderes Gerät um Vorfahrt auf einem Konto. Eine offene Anfrage je Verbindung und Richtung.
    ///
    /// **Nach Fristablauf schließt der Absender die Verbindung.** Eine späte Antwort kann so nie einer
    /// neuen Anfrage zugeordnet werden — das ersetzt eine Korrelationskennung im Protokoll. Ohne erreichbares
    /// Gerät (oder ohne freie Verbindung) kehrt der Aufruf sofort mit `.unreachable` zurück.
    ///
    /// **Das Tor `gate` bindet die Wirkung an eine Startfreigabe** (B-907 PR 3b, S7): Ticket, Wecker,
    /// `pendingYield` und der Versand liegen im Körper, den das Tor nur ausführt, solange die Freigabe gilt.
    /// Ist es zu, kehrt der Aufruf sofort mit `.unreachable` zurück und hinterlässt nichts — keinen Rahmen,
    /// keinen Wecker, keine offene Anfrage. Der Körper ist kurz und synchron; ein gescheiterter Versand
    /// schließt die Verbindung erst nach dem Körper.
    public func requestYield(
        to device: PresenceDeviceID, account: String, sendingIf gate: @Sendable (() -> Void) -> Bool
    ) async -> LocalYieldOutcome {
        let candidates = connections.values.filter {
            $0.phase == .authenticated && $0.peerDeviceID == device && $0.pendingYield == nil
        }
        guard let id = candidates.map(\.id).min() else { return .unreachable }
        let deadline = timing.yieldDeadline
        let sleep = self.sleep
        return await withCheckedContinuation { (continuation: CheckedContinuation<LocalYieldOutcome, Never>) in
            var sendFailed = false
            let opened = gate {
                nextYieldTicket &+= 1
                let ticket = nextYieldTicket
                let timer = Task { [weak self] in
                    do { try await sleep(deadline) } catch { return }
                    await self?.yieldExpired(id, ticket: ticket)
                }
                connections[id]?.pendingYield = LocalConnection.PendingYield(
                    ticket: ticket, continuation: continuation, timer: timer
                )
                do {
                    try send(.yieldRequest(account: account, reason: .playback), on: id)
                } catch {
                    sendFailed = true
                }
            }
            guard opened else {
                continuation.resume(returning: .unreachable)
                return
            }
            // Schließen löst die offene Anfrage mit `.unreachable` auf.
            if sendFailed { close(id) }
        }
    }

    private func yieldExpired(_ id: Int, ticket: UInt64) {
        guard connections[id]?.pendingYield?.ticket == ticket else { return }
        close(id)
    }

    /// Die Antwort auf unsere offene Anfrage. Ohne offene Anfrage ist eine Antwort ein Verstoß.
    func resolveYield(on id: Int, with result: PresenceYieldResult) throws {
        guard let pending = connections[id]?.pendingYield else { throw violation() }
        connections[id]?.pendingYield = nil
        pending.timer.cancel()
        let outcome: LocalYieldOutcome
        switch result {
        case .granted: outcome = .granted
        case .refused: outcome = .refused
        case .notApplicable: outcome = .notApplicable
        }
        pending.continuation.resume(returning: outcome)
    }

    /// Eine Anfrage des Gegenübers: Die Antwort kommt vom Center und darf dauern; die Empfangsschleife
    /// blockiert nicht darauf. Eine zweite Anfrage, solange die erste läuft, ist ein Verstoß.
    func startIncomingYield(account: String, on id: Int, from peer: PresenceDeviceID) throws {
        guard connections[id]?.incomingYieldActive == false else { throw violation() }
        connections[id]?.incomingYieldActive = true
        let task = Task { [weak self] in
            guard let self else { return }
            let result = await ports.yieldRequested(account, peer)
            await finishIncomingYield(on: id, with: result)
        }
        connections[id]?.incomingYieldTask = task
    }

    private func finishIncomingYield(on id: Int, with result: PresenceYieldResult) {
        guard connections[id] != nil else { return }
        connections[id]?.incomingYieldActive = false
        do { try send(.yieldReply(result), on: id) } catch { close(id) }
    }
}
