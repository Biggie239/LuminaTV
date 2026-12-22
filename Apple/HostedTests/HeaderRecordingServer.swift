import Foundation
import Network
import os
import Testing
import UIKit
import IPTVModels
import IPTVPlayback
import VLCKit
@testable import IPTVPlayer_iOS

// MARK: - B-893: Header kommen beim Anbieter wirklich an

/// Lokaler HTTP-Server für den Beleg, dass VLC die Anfrage-Header (B-893) auf JEDER HLS-Ebene
/// sendet. Er hält keine Fixture-Dateien: Playlists und Segmente entstehen im Code. Er
/// protokolliert je Anfrage Pfad, User-Agent und Referer.
final class HeaderRecordingServer: @unchecked Sendable {
    struct Request: Sendable, Equatable {
        let path: String
        let userAgent: String?
        let referer: String?
        /// B-930 D1: der `Range`-Kopf der Anfrage; `nil` oder `bytes=0-` heißt „von vorn".
        var range: String?

        /// Beginnt die Anfrage am Dateianfang? Nur ein neues Öffnen tut das — ein Sprung oder
        /// Nachladen fragt ab einem späteren Byte.
        var startsAtByteZero: Bool {
            guard let range else { return true }
            return range.hasPrefix("bytes=0-")
        }
    }

    typealias ServedFile = HeaderServedFile

    private let queue = DispatchQueue(label: "de.lokalwerk.iptv.b893-header-server")
    private let log = OSAllocatedUnfairLock<[Request]>(initialState: [])
    private let replies = OSAllocatedUnfairLock<[String: HeaderFixtureReply]>(initialState: [:])
    private let files = OSAllocatedUnfairLock<[String: ServedFile]>(initialState: [:])
    /// Gehaltene Verbindungen je Datei — erst NACHDEM die Teilantwort erfolgreich gesendet wurde
    /// (ein aktiver, bedienter Socket).
    private let heldConnections = OSAllocatedUnfairLock<[String: [HeldConnection]]>(initialState: [:])
    private let sentBytes = OSAllocatedUnfairLock<[String: Int]>(initialState: [:])
    /// Bestätigte Abrisse je Datei: `resets` erst, wenn die Verbindung tatsächlich abgebrochen ist
    /// (`.cancelled`), `fins` erst, wenn das finale Senden bestätigt wurde.
    private let resets = OSAllocatedUnfairLock<[String: Int]>(initialState: [:])
    private let fins = OSAllocatedUnfairLock<[String: Int]>(initialState: [:])
    /// Verbindungen, deren Abbruch (`forceCancel`) läuft und beim Endzustand als Reset zählt.
    private let pendingResets = OSAllocatedUnfairLock<[ObjectIdentifier: String]>(initialState: [:])
    /// Dateien, deren Verbindung abgerissen wurde: Weitere Anfragen werden sofort abgebrochen, VLC
    /// kann den Rest also nicht einfach nachladen (sonst bliebe der Abriss folgenlos).
    private let refused = OSAllocatedUnfairLock<Set<String>>(initialState: [])

    /// Annahme und Schließen der Verbindungen (B-930 D2-4b, H7c).
    private let recorder = ConnectionRecorder()

    /// Liefert unter `path` die Datei aus (B-930 D1). Jede Anfrage steht trotzdem in `requests`.
    func serve(file: ServedFile, at path: String) {
        files.withLock { $0[path] = file }
    }

    func redirect(at path: String, to url: URL) {
        replies.withLock { $0[path] = HeaderFixtureReply(status: "302 Found", type: "text/plain", body: Data(), location: url) }
    }

    func serve(playlist: String, at path: String) {
        replies.withLock {
            $0[path] = HeaderFixtureReply(status: "200 OK", type: "application/vnd.apple.mpegurl", body: Data(playlist.utf8))
        }
    }

    private let listener: NWListener
    /// Erst nach `start()` gesetzt.
    private let portStorage = OSAllocatedUnfairLock<UInt16>(initialState: 0)
    var port: UInt16 { portStorage.withLock { $0 } }

    var requests: [Request] { log.withLock { $0 } }

    /// Angenommene, noch offene Verbindungen: `stop()` bricht sie mit ab,
    /// damit auch eine Verbindung mit unvollständigem HTTP-Kopf den Test nicht überlebt.
    private let active = OSAllocatedUnfairLock<[ObjectIdentifier: NWConnection]>(initialState: [:])
    var activeConnectionCount: Int { active.withLock { $0.count } }

    /// Startet den Listener; den Port vergibt das System (Muster `LinkTransportConnectHostedTests`).
    /// Der Verbindungs-Handler muss VOR dem Start stehen, sonst scheitert der Listener mit EINVAL.
    static func start() async throws -> HeaderRecordingServer {
        let server = try HeaderRecordingServer(listener: NWListener(using: .tcp, on: .any))
        let listener = server.listener
        // Schwach gefasst: Der Server besitzt den Listener, der Handler soll ihn nicht festhalten.
        listener.newConnectionHandler = { [weak server] connection in
            guard let server else { connection.cancel(); return }
            server.serve(connection)
        }
        let port: UInt16
        do {
            port = try await withCheckedThrowingContinuation { continuation in
                // Nur der erste endgültige Zustand setzt die Fortsetzung fort.
                let pending = OSAllocatedUnfairLock<CheckedContinuation<UInt16, Error>?>(initialState: continuation)
                listener.stateUpdateHandler = { state in
                    let result: Result<UInt16, Error>
                    switch state {
                    case .ready: result = .success(listener.port?.rawValue ?? 0)
                    case .failed(let error): result = .failure(error)
                    case .cancelled: result = .failure(CancellationError())
                    default: return
                    }
                    pending.withLock { current in
                        current?.resume(with: result)
                        current = nil
                    }
                }
                listener.start(queue: server.queue)
            }
        } catch {
            // Auch ein gescheiterter Start räumt vollständig ab.
            server.stop()
            throw error
        }
        server.portStorage.withLock { $0 = port }
        return server
    }

    private init(listener: NWListener) {
        self.listener = listener
    }

    /// Bricht Listener und alle noch offenen Verbindungen ab und löst die Handler-Bindungen.
    func stop() {
        listener.newConnectionHandler = nil
        listener.stateUpdateHandler = nil
        listener.cancel()
        let open = active.withLock { current in
            defer { current.removeAll() }
            return Array(current.values)
        }
        open.forEach { $0.cancel() }
    }

    private func serve(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        active.withLock { $0[key] = connection }
        // Jede Verbindung meldet sich beim endgültigen Zustand selbst ab.
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .cancelled, .failed:
                _ = self?.active.withLock { $0.removeValue(forKey: key) }
                self?.noteConnection(connection, path: nil, open: false)
                if case .cancelled = state, let path = self?.pendingResets.withLock({ $0.removeValue(forKey: key) }) {
                    self?.resets.withLock { $0[path, default: 0] += 1 }
                }
            default:
                break
            }
        }
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                self.respond(to: buffer[..<end.lowerBound], on: connection)
            } else if error != nil || isComplete {
                connection.cancel()
            } else {
                self.receive(connection, buffer: buffer)
            }
        }
    }

    /// Liefert eine registrierte Datei aus (B-930 D1): mit Bereich, Verzögerung, Halten oder Abriss.
    private func respond(withFile file: ServedFile, path: String, headers: [String: String], on connection: NWConnection) {
        if refused.withLock({ $0.contains(path) }) { connection.cancel(); return }
        // Ein Bereichswunsch („bytes=N-") wird bedient, damit VLC spulen kann, ohne neu zu öffnen.
        let start = headers["range"].flatMap { Self.rangeStart($0) } ?? 0
        let status = start > 0 ? "206 Partial Content" : "200 OK"
        let remaining = max(file.announcedLength - start, 0)
        let last = max(file.announcedLength - 1, 0)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: video/mp4\r\nAccept-Ranges: bytes\r\nContent-Length: \(remaining)\r\n"
            + "Content-Range: bytes \(start)-\(last)/\(file.announcedLength)\r\nConnection: close\r\n\r\n"
        let payload = start < file.sentBytes ? file.body[start..<file.sentBytes] : Data()
        let response = Data(head.utf8) + payload
        let deliver: @Sendable () -> Void = { [self] in
            let delivered = response.count - head.utf8.count
            let count: @Sendable () -> Void = { [self] in sentBytes.withLock { $0[path, default: 0] += max(delivered, 0) } }
            if file.holdsOpen {
                let info = HeldConnectionInfo(rangeStart: start, deliveredBytes: max(delivered, 0))
                connection.send(content: response, completion: .contentProcessed { error in
                    guard error == nil else { return }
                    count()
                    self.heldConnections.withLock {
                        $0[path, default: []].append(HeldConnection(connection: connection, info: info))
                    }
                    if file.watchesClose { self.cancelWhenClientCloses(connection) }
                })
            } else if file.resets {
                connection.send(content: response, completion: .contentProcessed { _ in count(); connection.cancel() })
            } else {
                connection.send(content: response, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                    count()
                    self.drainUntilClosed(connection)
                })
            }
        }
        if file.responseDelay > 0 {
            queue.asyncAfter(deadline: .now() + file.responseDelay, execute: deliver)
        } else {
            deliver()
        }
    }

    private func respond(to head: Data, on connection: NWConnection) {
        let lines = (String(bytes: head, encoding: .utf8) ?? "").components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        guard parts.count >= 2 else { connection.cancel(); return }
        let path = String(parts[1])
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let entry = Request(path: path, userAgent: headers["user-agent"], referer: headers["referer"], range: headers["range"])
        log.withLock { $0.append(entry) }
        noteConnection(connection, path: path, open: true)
        if let file = files.withLock({ $0[path] }) {
            respond(withFile: file, path: path, headers: headers, on: connection)
            return
        }
        let reply = replies.withLock { $0[path] } ?? Self.content(for: path)
        let response = reply.response
        guard path.hasPrefix("/b891/") else {
            connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            return
        }
        // B-891 PR 3c: Eine Datei mit Körper wird geordnet beendet (FIN), erst danach abgebrochen.
        // Ein sofortiges `cancel()` setzt die Verbindung zurück, bevor VLC den Körper gelesen hat
        // („connection failed"), und die Übertragung käme nie an ihr Ende.
        connection.send(content: response, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            self.drainUntilClosed(connection)
        })
    }

    /// Beginn eines Bereichs aus `bytes=N-` oder `bytes=N-M`; sonst `nil`.
    private static func rangeStart(_ header: String) -> Int? {
        guard header.hasPrefix("bytes=") else { return nil }
        return Int(header.dropFirst("bytes=".count).prefix { $0.isNumber })
    }

    private func drainUntilClosed(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] _, _, isComplete, error in
            guard let self, !isComplete, error == nil else { connection.cancel(); return }
            self.drainUntilClosed(connection)
        }
    }

    /// /<x>/master.m3u8 → /<x>/media.m3u8 → /<x>/seg0.ts, seg1.ts.
    private static func content(for path: String) -> HeaderFixtureReply {
        let prefix = path.split(separator: "/").first.map(String.init) ?? ""
        let hls = "application/vnd.apple.mpegurl"
        if path.hasSuffix("/master.m3u8") {
            let text = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=800000\n/\(prefix)/media.m3u8\n"
            return HeaderFixtureReply(status: "200 OK", type: hls, body: Data(text.utf8))
        }
        if path.hasSuffix("/media.m3u8") {
            let text = """
            #EXTM3U
            #EXT-X-VERSION:3
            #EXT-X-TARGETDURATION:2
            #EXT-X-MEDIA-SEQUENCE:0
            #EXTINF:1.0,
            /\(prefix)/seg0.ts
            #EXTINF:1.0,
            /\(prefix)/seg1.ts
            #EXT-X-ENDLIST

            """
            return HeaderFixtureReply(status: "200 OK", type: hls, body: Data(text.utf8))
        }
        if path.hasSuffix(".ts") {
            // Gültige, leere MPEG-TS-Pakete (Sync 0x47, PID 0x1FFF = Füllpakete).
            var packet = Data([0x47, 0x1F, 0xFF, 0x10])
            packet.append(Data(repeating: 0xFF, count: 184))
            return HeaderFixtureReply(status: "200 OK", type: "video/mp2t", body: Data((0..<200).flatMap { _ in packet }))
        }
        return HeaderFixtureReply(status: "404 Not Found", type: "text/plain", body: Data())
    }
}

private struct HeaderFixtureReply {
    let status: String
    let type: String
    let body: Data
    var location: URL?

    var response: Data {
        let locationHeader = location.map { "Location: \($0.absoluteString)\r\n" } ?? ""
        let head = "HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\n"
        return Data("\(head)\(locationHeader)Connection: close\r\n\r\n".utf8) + body
    }
}

extension HeaderRecordingServer {
    /// Buchung einer bedienten, zum Schnitt gehaltenen Verbindung (Pfad-Bytebereich und Nutzdaten in derselben Sperre).
    struct HeldConnectionInfo: Sendable, Equatable {
        let rangeStart: Int
        let deliveredBytes: Int
    }

    private struct HeldConnection {
        let connection: NWConnection
        let info: HeldConnectionInfo
    }

    /// Wie viele Bytes der Datei unter `path` insgesamt ausgeliefert wurden (alle Anfragen).
    func deliveredBytes(at path: String) -> Int { sentBytes.withLock { $0[path] ?? 0 } }
    /// Bediente, aktuell zum Schnitt registrierte Verbindungen unter `path` (gemeinsame Buchung mit `cutHeldConnections`).
    func heldConnectionInfos(at path: String) -> [HeldConnectionInfo] {
        heldConnections.withLock { ($0[path] ?? []).map(\.info) }
    }
    /// Bestätigt per Force Cancel abgebrochene Verbindungen (TCP-Reset) unter `path`.
    func resetCount(at path: String) -> Int { resets.withLock { $0[path] ?? 0 } }
    /// Bestätigt geordnet geschlossene Verbindungen (FIN, finales Senden bestätigt) unter `path`.
    func finCount(at path: String) -> Int { fins.withLock { $0[path] ?? 0 } }

    /// Beendet alle gehaltenen, erfolgreich bedienten Verbindungen der Datei unter `path` vor dem
    /// zugesagten Ende: hart (`abruptly`: `forceCancel()`, bei TCP ein Reset) oder geordnet (finales
    /// Senden, dann FIN — Antwort kürzer als `Content-Length`). Gezählt wird erst, wenn der Abbruch
    /// bzw. das finale Senden bestätigt ist (`resetCount`/`finCount`).
    /// - Returns: Wie viele Verbindungen angesprochen wurden.
    @discardableResult
    func cutHeldConnections(at path: String, abruptly: Bool) -> Int {
        let open = heldConnections.withLock { current in
            defer { current[path] = nil }
            return current[path] ?? []
        }
        refused.withLock { _ = $0.insert(path) }
        for entry in open {
            let connection = entry.connection
            if abruptly {
                pendingResets.withLock { $0[ObjectIdentifier(connection)] = path }
                connection.forceCancel()
            } else {
                connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { error in
                    if error == nil { self.fins.withLock { $0[path, default: 0] += 1 } }
                    self.drainUntilClosed(connection)
                })
            }
        }
        return open.count
    }

    /// Annahme und Schließen jeder Verbindung mit gelesener Anfrage, in der Reihenfolge ihres Eintretens.
    var connectionEvents: [ConnectionRecorder.Event] { recorder.events }

    private func noteConnection(_ connection: NWConnection, path: String?, open: Bool) {
        recorder.note(ObjectIdentifier(connection), path: path, open: open)
    }

    /// Wartet auf das Schließen durch den Client (FIN oder Abbruch) und schließt dann die eigene Seite: Erst dann meldet der Verbindungszustand das Ende.
    private func cancelWhenClientCloses(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] _, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            if isComplete || error != nil { connection.cancel() } else { self.cancelWhenClientCloses(connection) }
        }
    }
}

/// Führt Buch über Annahme und Schließen der Verbindungen, mit monotoner Uhr (`systemUptime`).
final class ConnectionRecorder: @unchecked Sendable {
    struct Event: Sendable, Equatable {
        let path: String
        let isOpen: Bool
        let uptime: TimeInterval
    }

    private let log = OSAllocatedUnfairLock<[Event]>(initialState: [])
    private let paths = OSAllocatedUnfairLock<[ObjectIdentifier: String]>(initialState: [:])

    var events: [Event] { log.withLock { $0 } }

    func note(_ key: ObjectIdentifier, path: String?, open: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        if open, let path {
            paths.withLock { $0[key] = path }
            log.withLock { $0.append(Event(path: path, isOpen: true, uptime: now)) }
        } else if !open, let path = paths.withLock({ $0.removeValue(forKey: key) }) {
            log.withLock { $0.append(Event(path: path, isOpen: false, uptime: now)) }
        }
    }
}

/// B-930 D1: Eine Datei, die der Server mit `Content-Length` ausliefert — auf Wunsch verkürzt
/// (weniger Bytes, als die Länge zusagt) und mit Abriss statt geordnetem Ende.
struct HeaderServedFile: Sendable {
    let body: Data
    /// Was `Content-Length` zusagt.
    var announcedLength: Int
    /// Wie viele Bytes tatsächlich folgen.
    var sentBytes: Int
    /// `true`: Verbindung wird hart abgebrochen (RST); `false`: geordnetes Ende (FIN).
    var resets: Bool
    /// `true`: Nach den gelieferten Bytes bleibt die Verbindung OFFEN, bis `cutHeldConnections`
    /// sie abbricht — der Abriss geschieht dann, wann der Test es will (z. B. nach belegtem
    /// Wiedergabefortschritt).
    var holdsOpen = false
    /// `true` (nur mit `holdsOpen`): Der Server beobachtet die gehaltene Verbindung und schließt sie, sobald der Client sie schließt — so lässt
    /// sich am Server ablesen, wann eine Anbieterverbindung wirklich zu ist (B-930 D2-4b, H7c).
    var watchesClose = false
    /// Sekunden, die der Server mit der Antwort wartet — die Engine bleibt so im Laden, während
    /// der Test sie pausiert (B-930 D1, H5).
    var responseDelay: TimeInterval = 0

    init(body: Data, truncatedTo sentBytes: Int? = nil, resets: Bool = false) {
        self.body = body
        self.announcedLength = body.count
        self.sentBytes = min(sentBytes ?? body.count, body.count)
        self.resets = resets
    }
}
