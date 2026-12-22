import Foundation
import SwiftData
import Testing
import IPTVModels
@testable import IPTVSync

/// B-905 PR 6b, Plan §24.15 A-4: Die Fassaden-Verzeichnisliste ist **ein** gemeinsamer Zustand des Prozesses; ihre Tests
/// laufen nacheinander und nicht neben anderen, die sie über `shared` berühren.
@Suite(.serialized) struct EPGSourceActionsRegistryTests {
    // MARK: - A-4: eine Schreibstelle je Container

    @Test func twoWindowsCannotBothEnableTheFifthSource() async throws {
        let ctx = try ActionsFixture()
        var ids: [UUID] = []
        for index in 0..<5 { ids.append(try await ctx.addOwn("Q\(index)")) }
        try await ctx.repository.setEnabled(entryID: ids[4], enabled: false)
        let sixth = try await ctx.addOwn("Sechste")
        try await ctx.repository.setEnabled(entryID: sixth, enabled: false)
        let container = ctx.fx.container
        // Zwei Fenster holen sich die Fassade desselben Containers.
        let windowOne = EPGSourceActions.shared(container: container, make: ctx.actions)
        let windowTwo = EPGSourceActions.shared(container: container, make: ctx.actions)
        #expect(windowOne === windowTwo, "eine Schreibstelle je Container")

        async let first: Bool = enable(windowOne, ids[4])
        async let second: Bool = enable(windowTwo, sixth)
        let results = await [first, second]

        #expect(results.filter { $0 }.count == 1, "genau eine der beiden Handlungen gelingt")
        #expect(try await ctx.repository.settings().liveEntries.filter(\.isEnabled).count == 5)
    }

    private func enable(_ actions: EPGSourceActions, _ id: UUID) async -> Bool {
        do {
            try await actions.setEnabled(
                entryID: id, enabled: true, legacyPlaylist: nil, adoptionName: "", proceed: ActionsFixture.allow
            )
            return true
        } catch {
            #expect(error as? EPGSourceError == .limitReached)
            return false
        }
    }

    @Test func aNewContainerReplacesTheRegistryEntryOfTheOldOne() throws {
        weak var old: ModelContainer?
        do {
            let device = try EPGDevice()
            old = device.container
            let actions = EPGSourceActions(
                sources: device.repository, credentials: InMemoryCredentialStore(), isAppleTV: false, isOffered: { true }
            )
            _ = EPGSourceActions.shared(container: device.container, make: actions)
        }
        #expect(old != nil, "das Verzeichnis hält den Container, solange er der aktuelle ist")

        let next = try EPGDevice()
        let replacement = EPGSourceActions(
            sources: next.repository, credentials: InMemoryCredentialStore(), isAppleTV: false, isOffered: { true }
        )
        _ = EPGSourceActions.shared(container: next.container, make: replacement)

        #expect(old == nil, "nach dem Wechsel ist der erste Container freigegeben (Reset, Containerwechsel)")
    }

    private func facade(_ device: EPGDevice) -> EPGSourceActions {
        EPGSourceActions(
            sources: device.repository, credentials: InMemoryCredentialStore(), isAppleTV: false, isOffered: { true }
        )
    }

    @Test func aStillUsedFacadeKeepsItsIdentityAcrossAContainerSwitch() throws {
        let first = try EPGDevice()
        let second = try EPGDevice()
        let held = facade(first)
        #expect(EPGSourceActions.shared(container: first.container, make: held) === held)

        // Ein zweites Fenster bekommt einen anderen Container und löst die erste Fassade im Verzeichnis ab …
        let other = EPGSourceActions.shared(container: second.container, make: facade(second))
        #expect(other !== held)
        // … die erste wird aber noch benutzt: Ein späterer Zugriff auf ihren Container findet genau sie wieder.
        var madeAgain = false
        let again = EPGSourceActions.shared(container: first.container, make: { madeAgain = true; return facade(first) }())
        #expect(again === held, "keine zweite Schreibstelle neben einer lebenden")
        #expect(madeAgain == false, "es wurde keine neue gebaut")
    }

    @Test func anExpiredFacadeIsReplacedByANewOneWithoutALiveOldOne() throws {
        let first = try EPGDevice()
        let second = try EPGDevice()
        weak var old: EPGSourceActions?
        do {
            let held = facade(first)
            old = held
            _ = EPGSourceActions.shared(container: first.container, make: held)
            _ = EPGSourceActions.shared(container: second.container, make: facade(second))
        }
        #expect(old == nil, "niemand hält die abgelöste Fassade mehr")

        let fresh = facade(first)
        #expect(EPGSourceActions.shared(container: first.container, make: fresh) === fresh, "eine neue ist unschädlich")
    }

    @Test func concurrentFirstAccessesCreateOneFacade() async throws {
        let device = try EPGDevice()
        let counter = ActionFlagCounter()
        let results = await withTaskGroup(of: ObjectIdentifier.self) { group in
            for _ in 0..<20 {
                group.addTask {
                    let made = EPGSourceActions.shared(container: device.container, make: {
                        counter.increment()
                        return EPGSourceActions(
                            sources: device.repository, credentials: InMemoryCredentialStore(), isAppleTV: false,
                            isOffered: { true }
                        )
                    }())
                    return ObjectIdentifier(made)
                }
            }
            return await group.reduce(into: Set<ObjectIdentifier>()) { $0.insert($1) }
        }
        #expect(results.count == 1, "alle erhalten dieselbe Fassade")
        #expect(counter.count == 1, "und es wurde genau eine gebaut")
    }
}

final class ActionFlagCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    var count: Int { lock.withLock { value } }
    func increment() { lock.withLock { value += 1 } }
}
