import CoreGraphics
import Foundation
import IPTVModels
@testable import IPTVDesignSystem

/// Netz der Icon-Tests: Antwort und Zähler je Adresse.
actor IconTestNet {
    private var responses: [URL: Data] = [:]
    private var counts: [URL: Int] = [:]
    private var heldURLs: Set<URL> = []
    private var parked: [CheckedContinuation<Void, Never>] = []

    func set(_ url: URL, _ data: Data?) { responses[url] = data }
    func count(_ url: URL) -> Int { counts[url, default: 0] }
    var total: Int { counts.values.reduce(0, +) }
    var parkedCount: Int { parked.count }

    /// Abrufe dieser Adresse warten, bis `release()` sie freigibt.
    func hold(_ url: URL) { heldURLs.insert(url) }

    func release() {
        heldURLs.removeAll()
        let waiting = parked
        parked.removeAll()
        for continuation in waiting { continuation.resume() }
    }

    func load(_ url: URL) async throws -> Data {
        counts[url, default: 0] += 1
        if heldURLs.contains(url) { await withCheckedContinuation { parked.append($0) } }
        await Task.yield()
        guard let data = responses[url] else { throw URLError(.cannotConnectToHost) }
        return data
    }
}

/// Leser der Icon-Tests: feste Antworten, Zähler, auf Wunsch angehalten.
@MainActor
final class IconReaderStub {
    var answers: [EPGIconKey: EPGIconAnswer] = [:]
    private(set) var calls = 0
    private var held: [CheckedContinuation<Void, Never>] = []
    var holds = false

    var reader: ChannelLogoStore.IconReader {
        { [self] key in await answer(for: key) }
    }

    var waiting: Int { held.count }

    func answer(for key: EPGIconKey) async -> EPGIconAnswer {
        calls += 1
        // Die Antwort steht beim Fragen fest, wie bei einer echten Lesung.
        let answer = answers[key] ?? EPGIconAnswer(outcome: .noAnswer, generation: nil, readNumber: 0)
        if holds { await withCheckedContinuation { held.append($0) } }
        return answer
    }

    func release() {
        holds = false
        let waiting = held
        held.removeAll()
        for continuation in waiting { continuation.resume() }
    }
}

/// Aufbau eines Speichers mit Icon-Weg; jede Adresse ist eindeutig (der Bildspeicher ist
/// prozessweit).
@MainActor
struct IconFixture {
    let providerNet = IconTestNet()
    let iconNet = IconTestNet()
    let reader = IconReaderStub()
    let store: ChannelLogoStore
    let source = UUID()
    let generation = UUID()
    let key: EPGIconKey
    let providerURL: URL
    let iconURL: URL
    /// Zeilenfeld iPhone (72 × 48 bei @3).
    let slot = ChannelLogoSlot(width: 72, height: 48, plateInset: 4, plateRadius: 8, clipRadius: 4)

    init(withReader: Bool = true) {
        let providerNet = providerNet
        let iconNet = iconNet
        store = ChannelLogoStore(
            preheater: PosterImagePreheater(
                failureLifetime: ChannelLogoStore.failureLifetime,
                byteLoadLimit: ChannelLogoStore.byteLoadLimit,
                byteLoader: { try await providerNet.load($0) }
            ),
            iconPreheater: PosterImagePreheater(
                failureLifetime: ChannelLogoStore.failureLifetime,
                byteLoadLimit: ChannelLogoStore.iconByteLoadLimit,
                byteLoader: EPGIconByteLoader(transport: { try await iconNet.load($0) }).load
            )
        )
        key = EPGIconKey(sourceID: source, channelID: "sender-\(UUID())", channelNames: [])
        providerURL = URL(string: "https://anbieter.example/\(UUID()).png")!
        iconURL = URL(string: "https://epg.example/\(UUID()).png")!
        if withReader { store.setIconReader(reader.reader) }
    }

    func request(url: URL? = nil, useProvider: Bool = true, key: EPGIconKey? = nil, slot: ChannelLogoSlot? = nil)
        -> ChannelLogoStore.LogoRequest {
        ChannelLogoStore.LogoRequest(
            url: useProvider ? (url ?? providerURL) : nil, epgIcon: key ?? self.key,
            slot: slot ?? self.slot, displayScale: 3
        )
    }

    func answer(_ address: String?, readNumber: UInt64 = 1, generation: UUID? = nil) -> EPGIconAnswer {
        EPGIconAnswer(
            outcome: address.map { EPGIconAnswer.Outcome.address($0) } ?? EPGIconAnswer.Outcome.none,
            generation: generation ?? self.generation, readNumber: readNumber
        )
    }

    /// 100 × 41: im Zeilenfeld @3 Faktor 2,16 — deutlich zu klein.
    static let smallLogo = ChannelLogoTestImages.png(width: 100, height: 41, fill: TestRGB(200, 30, 30), coverage: 1)!
    /// 110 × 45: Faktor 1,96 — nicht deutlich besser als 2,16.
    static let slightlyBiggerLogo = ChannelLogoTestImages.png(width: 110, height: 45, fill: TestRGB(30, 30, 200), coverage: 1)!
    /// 400 × 164: deutlich besser.
    static let largeLogo = ChannelLogoTestImages.png(width: 400, height: 164, fill: TestRGB(30, 200, 30), coverage: 1)!
}

/// Kurzform der Ergebnisse; Bilder sind nicht `Sendable`, Tests vergleichen nur Herkunft und Breite.
enum ResolvedShape: Equatable {
    case provider(width: Int, followUp: FollowUpShape?)
    case icon(width: Int, followUp: FollowUpShape?)
    case fallback
    case cancelled

    enum FollowUpShape: Equatable { case loadIcon, retryProvider }

    init(_ resolution: ChannelLogoStore.LogoResolution) {
        switch resolution {
        case let .show(logo, origin, followUp):
            let shape: FollowUpShape? = switch followUp {
            case .loadIcon: .loadIcon
            case .retryProvider: .retryProvider
            case nil: nil
            }
            self = origin == .icon
                ? .icon(width: logo.image.width, followUp: shape)
                : .provider(width: logo.image.width, followUp: shape)
        case .fallback: self = .fallback
        case .cancelled: self = .cancelled
        }
    }

    var followUpKind: FollowUpShape? {
        switch self {
        case let .provider(_, followUp), let .icon(_, followUp): followUp
        default: nil
        }
    }

    var isIcon: Bool { if case .icon = self { true } else { false } }
    var isProvider: Bool { if case .provider = self { true } else { false } }
}
