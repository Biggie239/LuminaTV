import Foundation
import IPTVPresence

extension LocalPresenceLink {

    func handle(_ discovery: LocalLinkDiscovery, generation current: UInt64) {
        guard running, generation == current else { return }
        switch discovery {
        case .found(let name):
            knownServices.insert(name)
            guard !ownServices.contains(name), !foreignServices.contains(name), connectors[name] == nil else { return }
            startConnector(name)
        case .lost(let name):
            knownServices.remove(name)
            connectors.removeValue(forKey: name)?.cancel()
            connectorTokens[name] = nil
        case .permissionDenied:
            // Nur der Browser ist betroffen; der Listener läuft weiter, andere Geräte erreichen uns noch.
            browserDenied = true
        }
    }

    /// Ein Verbindungs-Task je Dienstname: versucht zu verbinden und schläft danach mindestens
    /// `connectInterval` — mehr als ein Versuch je 10 s ist so ausgeschlossen. Er endet, sobald der Dienst
    /// als eigen oder fremd gemerkt wird oder verschwindet.
    func startConnector(_ name: String) {
        connectors[name]?.cancel()
        connectorCounter &+= 1
        let token = connectorCounter
        connectorTokens[name] = token
        connectors[name] = Task { [weak self] in
            await self?.connectorLoop(name)
            await self?.connectorFinished(name, token: token)
        }
    }

    /// Trägt einen beendeten Verbindungs-Task aus — aber nur, wenn nicht schon ein neuerer an seiner Stelle steht.
    private func connectorFinished(_ name: String, token: UInt64) {
        guard connectorTokens[name] == token else { return }
        connectorTokens[name] = nil
        connectors[name] = nil
    }

    private func connectorLoop(_ name: String) async {
        while !Task.isCancelled {
            guard running, !ownServices.contains(name), !foreignServices.contains(name) else { return }
            await connectOnce(name)
            do { try await sleep(timing.connectInterval) } catch { return }
        }
    }

    private func connectOnce(_ name: String) async {
        let hasLiveConnection = connections.values.contains { $0.serviceName == name }
        guard !hasLiveConnection, hasCapacity() else { return }
        let epoch = keyEpoch
        let current = generation
        pendingConnects += 1
        let channel: any LocalLinkChannel
        do {
            channel = try await transport.connect(to: name)
        } catch {
            pendingConnects -= 1
            return
        }
        pendingConnects -= 1
        // Stop oder Schlüsselwechsel während des Verbindens: der Kanal gehört niemandem mehr.
        guard running, generation == current, keyEpoch == epoch, !Task.isCancelled else {
            channel.close()
            return
        }
        admit(channel, role: .initiator, serviceName: name)
    }
}
