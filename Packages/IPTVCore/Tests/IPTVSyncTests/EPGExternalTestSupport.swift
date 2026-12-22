import Foundation
import SwiftData
import IPTVModels
@testable import IPTVSync

/// Gerüst für die Tests der externen EPG-Quellen (B-905 PR 2): ein Gerät mit lokalem Store, ein
/// Cache-Repository auf demselben Container und eine echte externe Quelle samt Adresse.
struct ExternalEPGFixture {
    let device: EPGDevice
    let cache: ChannelCacheRepository
    let entryID: UUID
    let address = "https://user:pass@epg.example.test/guide.xml?token=geheim"

    init() async throws {
        device = try EPGDevice()
        cache = ChannelCacheRepository.make(modelContainer: device.container)
        entryID = try await device.repository.create(name: "Extern", address: address)
    }

    var container: ModelContainer { device.container }

    /// Alle Sendungszeilen dieser `sourceID` — auch unsichtbare. Frischer Kontext, sonst sähe er
    /// die Änderungen des Aktors nicht.
    func rowCount(sourceID: UUID?) throws -> Int {
        try ModelContext(container).fetchCount(
            FetchDescriptor<CachedProgramme>(predicate: #Predicate { $0.sourceID == sourceID })
        )
    }

    func titles(sourceID: UUID) async throws -> [String] {
        try await cache.programmes(sourceID: sourceID).map(\.title).sorted()
    }

    func meta(sourceID: UUID) throws -> CachedSourceMeta? {
        try ModelContext(container).fetch(
            FetchDescriptor<CachedSourceMeta>(predicate: #Predicate { $0.sourceID == sourceID })
        ).first
    }

    func status(sourceID: UUID) async throws -> EPGProgrammeAttemptStatus {
        try await cache.programmeAttemptStatus(sourceID: sourceID)
    }

    /// Ein Abrufweg mit Attrappen: `payload` ist der „Download", `address` die Adresse dieses Geräts.
    func refresher(
        guard orderGuard: any EPGOrderGuard = EPGOrderGuardAlwaysValid(),
        limits: EPGExternalLimits = .standard,
        now: Date = EPGExternalFixtures.now,
        address: String? = nil,
        download: @escaping @Sendable (URL, Int) async throws -> URL
    ) -> EPGSourceRefresher {
        let resolvedAddress = address ?? self.address
        return EPGSourceRefresher(
            cache: cache, loadAddress: { _ in resolvedAddress }, download: download,
            orderGuard: orderGuard, limits: limits, clock: { now }
        )
    }
}

enum EPGExternalFixtures {
    /// Ein fester „Jetzt"-Zeitpunkt, damit Vorschau und Aufbewahrung nicht an der Uhr hängen.
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    static func xmltvDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMddHHmmss"
        return formatter.string(from: date) + " +0000"
    }

    /// Ein XMLTV-Feed mit `count` Sendungen auf einem Sender; Sendung i beginnt `offset + i * 600 s`
    /// nach `now`.
    static func xmltv(
        count: Int, titlePrefix: String = "Sendung", offset: TimeInterval = 60,
        title: ((Int) -> String)? = nil, desc: ((Int) -> String?)? = nil
    ) -> String {
        var xml = "<tv>\n"
        for index in 0..<count {
            let start = now.addingTimeInterval(offset + Double(index) * 600)
            let stop = start.addingTimeInterval(600)
            xml += "<programme start=\"\(xmltvDate(start))\" stop=\"\(xmltvDate(stop))\" channel=\"ex.de\">"
            xml += "<title>\(title?(index) ?? "\(titlePrefix) \(index)")</title>"
            if let text = desc?(index) { xml += "<desc>\(text)</desc>" }
            xml += "</programme>\n"
        }
        return xml + "</tv>"
    }

    /// Legt `text` als Temp-Datei ab, so wie ein Download sie liefert (der Ablauf löscht sie).
    static func downloaded(_ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("epg-test-\(UUID().uuidString).xml")
        try Data(text.utf8).write(to: url)
        return url
    }

    static func downloaded(data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("epg-test-\(UUID().uuidString).bin")
        try data.write(to: url)
        return url
    }
}

/// Ein Wächter, der jeden Aufruf aufschreibt und je Stelle verneinen kann.
final class RecordingOrderGuard: EPGOrderGuard, @unchecked Sendable {
    enum Call: Equatable { case attempt, marker, failureWord }

    private let lock = NSLock()
    private var calls: [Call] = []
    private var denied: Set<String> = []
    private var callHook: (@Sendable (Call) -> Void)?

    var recorded: [Call] { lock.withLock { calls } }
    func deny(_ call: Call) { lock.withLock { _ = denied.insert("\(call)") } }
    func onCall(_ hook: @escaping @Sendable (Call) -> Void) { lock.withLock { callHook = hook } }

    private func visit(_ call: Call) -> Bool {
        let hook = lock.withLock { () -> (@Sendable (Call) -> Void)? in
            calls.append(call)
            return callHook
        }
        hook?(call)
        return lock.withLock { !denied.contains("\(call)") }
    }

    func admitAttempt(_ order: EPGOrder) throws -> Bool { visit(.attempt) }
    func admitMarker(_ order: EPGOrder) throws -> Bool { visit(.marker) }
    func admitFailureWord(_ order: EPGOrder) throws -> Bool { visit(.failureWord) }
}

struct TransportFailure: Error {}

/// Der Fehler „Quelle entfernt": `ImportError` ist nicht `Equatable`, also prüft der Aufrufer den Fall.
func isSourceRemoved(_ error: any Error) -> Bool {
    if case ImportError.sourceRemoved = error { return true }
    return false
}
