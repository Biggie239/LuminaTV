#if DEBUG
import Foundation
import SwiftData
import SwiftUI
import IPTVDesignSystem
import IPTVModels
@testable import IPTVSync

/// **Prüfstand für „TV-Programm“ auf Apple TV** (B-905 PR 7b, Plan §25.10, P7-N6, AT-6):
/// Startargument `-UITestTVEPGSources open` bzw. `-UITestTVEPGSources closed`.
/// Optional `-UITestAppearance light` oder `dark` für Bildschirmfotos in beiden Modi.
///
/// Zeigt die **echte** `TVSettingsSplitView` über einem In-Memory-`ModelContainer` mit erfundenen
/// Daten — ohne Netz, ohne Schlüsselbund, ohne iCloud. Die Schreib-Ports mutieren den
/// In-Memory-Container direkt über `EPGSourceChange`, sodass `@Query` bei Schalter, Intervall,
/// „Nach oben/unten“ und Löschen echt reagiert (T6).
///
/// Kein Produktionsschalter: Im Release-Build gibt es weder Argument noch Code.
enum TVEPGSourcesFixture {
    enum Mode: String {
        case open
        case closed
    }

    static let argument = "-UITestTVEPGSources"
    static let appearanceArgument = "-UITestAppearance"
    static let rejectToggleArgument = "-UITestRejectToggle"

    static func requestedMode(arguments: [String] = ProcessInfo.processInfo.arguments) -> Mode? {
        guard let idx = arguments.firstIndex(of: argument), idx + 1 < arguments.count else { return nil }
        return Mode(rawValue: arguments[idx + 1])
    }

    static func rejectsToggle(arguments: [String] = ProcessInfo.processInfo.arguments) -> Bool {
        arguments.contains(rejectToggleArgument)
    }

    static func requestedColorScheme(arguments: [String] = ProcessInfo.processInfo.arguments) -> ColorScheme? {
        guard let idx = arguments.firstIndex(of: appearanceArgument), idx + 1 < arguments.count else { return nil }
        switch arguments[idx + 1] {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
}

struct TVEPGSourcesHarness: View {
    let mode: TVEPGSourcesFixture.Mode
    private static let firstSourceID = UUID()
    private static let missingSourceID = UUID()
    private static let demoSourceID = UUID()

    @State private var container: ModelContainer
    @State private var epgModel: EPGSourcesModel
    @State private var epgWrite: EPGSourceWriteModel
    @State private var cloudKitSyncStatus = CloudKitSyncStatusStore()
    @State private var router = AppRouter()
    @State private var importController = ImportFlowController()
    @State private var pipHolder = PiPPlaybackHolder()
    private let sourceSwitchCoordinator = SourceSwitchCoordinator.shared
    @State private var parentalControl = ParentalControlModel(
        store: KeychainParentalControlStore(),
        authenticator: TVDeviceOwnerAuthenticator(),
        isOffered: false
    )

    init(mode: TVEPGSourcesFixture.Mode) {
        self.mode = mode
        let schema = Schema([Source.self, EPGSourceChange.self, CachedSourceMeta.self])
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container: ModelContainer
        do {
            container = try ModelContainer(for: schema, configurations: [config])
        } catch {
            preconditionFailure("In-Memory-Container fehlgeschlagen: \(error)")
        }

        let q1 = Self.firstSourceID, q2 = UUID(), q3 = UUID()
        let v1 = UUID(), v2 = UUID(), v3 = UUID()
        let now = Date(timeIntervalSince1970: 1_760_000_000)

        let ctx = ModelContext(container)
        let demo = Source(kind: .m3uURL, displayName: "Demo Playlist")
        // B-908 P7-2: Die aktive Quelle ist ausdrücklich gesetzt (gerätelokale Wahl), nicht aus einem Ersatz abgeleitet.
        // Feste Kennung: Der Initialisierer läuft mehrfach, der Container (`@State`) entsteht nur beim ersten Mal.
        demo.id = Self.demoSourceID
        ctx.insert(demo)
        UserDefaults.standard.set(Self.demoSourceID.uuidString, forKey: ActiveSourceStore.defaultsKey)
        ctx.insert(EPGSourceChange(
            entryID: q1, kindRaw: EPGChangeKind.create.rawValue, counter: 1,
            createdAt: now, displayName: "Quelle Eins", addressVersionID: v1, flag: true, sortIndex: 0
        ))
        ctx.insert(EPGSourceChange(
            entryID: q2, kindRaw: EPGChangeKind.create.rawValue, counter: 2,
            createdAt: now.addingTimeInterval(1), displayName: "Quelle Zwei", addressVersionID: v2, flag: true, sortIndex: 1
        ))
        ctx.insert(EPGSourceChange(
            entryID: q3, kindRaw: EPGChangeKind.create.rawValue, counter: 3,
            createdAt: now.addingTimeInterval(2), displayName: "Quelle Drei", addressVersionID: v3, flag: true, sortIndex: 2
        ))
        try? ctx.save()

        let addressBox = FixtureAddressBox(
            initial: [q1: [v1], q2: [v2], q3: []],
            expectedVersions: [q1: v1, q2: v2, q3: v3]
        )
        let statusBoard = FixtureStatusBoard()
        let model = EPGSourcesModel(ports: .init(
            statusSignals: { statusBoard.stream },
            readStatus: { await statusBoard.current },
            readAddresses: { await addressBox.snapshot() },
            addressSignals: { addressBox.stream }
        ))

        let counterBox = FixtureCounter(start: 10)
        let write = EPGSourceWriteModel(
            ports: Self.inMemoryPorts(
                container: container,
                counter: counterBox,
                statusBoard: statusBoard,
                addressBox: addressBox,
                rejectsToggle: TVEPGSourcesFixture.rejectsToggle()
            )
        )

        _container = State(initialValue: container)
        _epgModel = State(initialValue: model)
        _epgWrite = State(initialValue: write)
    }

    var body: some View {
        content
        .modelContainer(container)
        .environment(cloudKitSyncStatus)
        .environment(router)
        .environment(importController)
        .environment(pipHolder)
        .environment(sourceSwitchCoordinator)
        .environment(parentalControl)
        .preferredColorScheme(TVEPGSourcesFixture.requestedColorScheme())
    }

    @ViewBuilder
    private var content: some View {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-UITestMissingTVEPGAddressSource") {
            addressTestStack(sourceID: Self.missingSourceID, deleteWhileOpen: false)
        } else if arguments.contains("-UITestDeleteTVEPGAddressSource") {
            addressTestStack(sourceID: Self.firstSourceID, deleteWhileOpen: true)
        } else {
            TVSettingsSplitView(
                epgSourcesOffered: mode == .open,
                injectedEPGModel: epgModel,
                injectedEPGWrite: epgWrite
            )
        }
    }

    private func addressTestStack(sourceID: UUID, deleteWhileOpen: Bool) -> some View {
        NavigationStack {
            NavigationLink(value: sourceID) {
                Text(verbatim: "Testquelle öffnen")
            }
            .navigationDestination(for: UUID.self) { id in
                VStack {
                    if deleteWhileOpen {
                        Button {
                            let context = container.mainContext
                            context.insert(EPGSourceChange(
                                entryID: id, kindRaw: EPGChangeKind.delete.rawValue,
                                counter: 100, createdAt: .now
                            ))
                            try? context.save()
                        } label: {
                            Text(verbatim: "Fernlöschung auslösen")
                        }
                    }
                    TVEPGSourceAddressScreen(rowID: id, model: epgModel, write: epgWrite)
                }
            }
        }
    }

    private static func inMemoryPorts(
        container: ModelContainer,
        counter: FixtureCounter,
        statusBoard: FixtureStatusBoard,
        addressBox: FixtureAddressBox,
        rejectsToggle: Bool
    ) -> EPGSourceWriteModel.Ports {
        var ports = EPGSourceWriteModel.Ports(
            setEnabled: { row, enabled, _ in
                if rejectsToggle { throw EPGSourceActionError.parentalLocked }
                await insertChange(in: container, counter: counter) {
                    EPGSourceChange(
                        entryID: row.id, kindRaw: EPGChangeKind.enabled.rawValue,
                        counter: $0, createdAt: .now, flag: enabled
                    )
                }
            },
            setProviderEnabled: { playlist, enabled, _ in
                if rejectsToggle { throw EPGSourceActionError.parentalLocked }
                await insertChange(in: container, counter: counter) {
                    EPGSourceChange(
                        entryID: playlist, kindRaw: EPGChangeKind.providerEnabled.rawValue,
                        counter: $0, createdAt: .now, flag: enabled
                    )
                }
            },
            reorder: { plan, _ in
                guard case .reorder(let entryIDs) = plan else { return .unchanged }
                let base = await counter.reserve(entryIDs.count)
                await MainActor.run {
                    let ctx = container.mainContext
                    for (offset, id) in entryIDs.enumerated() {
                        ctx.insert(EPGSourceChange(
                            entryID: id, kindRaw: EPGChangeKind.order.rawValue,
                            counter: base + offset, createdAt: .now, sortIndex: offset
                        ))
                    }
                    try? ctx.save()
                }
                return .changed
            },
            syncAll: { _ in }
        )
        ports.create = { name, _ in
            let entryID = UUID()
            let versionID = UUID()
            await addressBox.addLocal(entryID: entryID, version: versionID)
            await insertChange(in: container, counter: counter) {
                EPGSourceChange(
                    entryID: entryID, kindRaw: EPGChangeKind.create.rawValue, counter: $0,
                    createdAt: .now, displayName: name, addressVersionID: versionID, flag: true, sortIndex: $0
                )
            }
            return entryID
        }
        ports.setAddress = { row, _, _ in
            await addressBox.markPresent(entryID: row.id)
        }
        ports.setInterval = { row, hours, _ in
            let kind: EPGChangeKind = row.kind == .provider ? .providerInterval : .interval
            await insertChange(in: container, counter: counter) {
                EPGSourceChange(entryID: row.id, kindRaw: kind.rawValue, counter: $0, createdAt: .now, intervalHours: hours)
            }
        }
        ports.delete = { row, _ in
            await insertChange(in: container, counter: counter) {
                EPGSourceChange(entryID: row.id, kindRaw: EPGChangeKind.delete.rawValue, counter: $0, createdAt: .now)
            }
        }
        ports.sync = { target in
            await statusBoard.setRunning(target: target, count: 10)
            return nil
        }
        ports.cancelSync = { target in
            await statusBoard.clear(target: target)
        }
        return ports
    }

    private static func insertChange(
        in container: ModelContainer,
        counter: FixtureCounter,
        make: @Sendable @escaping (Int) -> EPGSourceChange
    ) async {
        let next = await counter.next()
        await MainActor.run {
            let ctx = container.mainContext
            ctx.insert(make(next))
            try? ctx.save()
        }
    }
}

private actor FixtureCounter {
    private var value: Int
    init(start: Int) { value = start }
    func next() -> Int { value += 1; return value }
    func reserve(_ count: Int) -> Int {
        let first = value + 1
        value += count
        return first
    }
}

/// Steuerbares Statusbrett für den tvOS-Prüfstand: meldet Start und Abbruch live ans Detail.
private actor FixtureStatusBoard {
    private var statuses: [EPGRefreshTarget: EPGRunStatus] = [:]
    nonisolated let stream: AsyncStream<[EPGRefreshTarget: EPGRunStatus]>
    private let continuation: AsyncStream<[EPGRefreshTarget: EPGRunStatus]>.Continuation

    init() {
        let (stream, continuation) = AsyncStream.makeStream(of: [EPGRefreshTarget: EPGRunStatus].self)
        self.stream = stream
        self.continuation = continuation
    }

    var current: [EPGRefreshTarget: EPGRunStatus] { statuses }

    func setRunning(target: EPGRefreshTarget, count: Int) {
        statuses[target] = EPGRunStatus(runID: UUID(), target: target, phase: .running(count: count))
        continuation.yield(statuses)
    }

    func clear(target: EPGRefreshTarget) {
        statuses.removeValue(forKey: target)
        continuation.yield(statuses)
    }
}

/// Steuerbarer Adress-Schnappschuss für den tvOS-Prüfstand (PR 7c: Hinzufügen + Adresse eingeben).
private actor FixtureAddressBox {
    private var versions: [UUID: Set<UUID>]
    private var expectedVersions: [UUID: UUID]
    nonisolated let stream: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation

    init(initial: [UUID: Set<UUID>], expectedVersions: [UUID: UUID]) {
        versions = initial
        self.expectedVersions = expectedVersions
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        self.stream = stream
        self.continuation = continuation
    }

    func snapshot() -> EPGSourceAddressSnapshot {
        EPGSourceAddressSnapshot(localVersions: versions)
    }

    func addLocal(entryID: UUID, version: UUID) {
        expectedVersions[entryID] = version
        versions[entryID] = [version]
        continuation.yield(())
    }

    func markPresent(entryID: UUID) {
        if let version = expectedVersions[entryID] {
            versions[entryID] = [version]
        }
        continuation.yield(())
    }
}
#endif
