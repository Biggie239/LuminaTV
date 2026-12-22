import Foundation
import SwiftData
import SwiftUI
import Testing
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P4e-2 (Plan §28.8 HE1 bis HE8, HE10, §28.17 A5 und A7): „Andere Fassung wählen“ aus der Fehleransicht der Filmseite.
/// Die Seite läuft mit der Prüfnaht `recordsOnly` (kein echter Player): Der Test ruft das Angebot, das die Seite dem Player
/// gäbe, wie die Fehleransicht (Druck), und dann den echten `onDismiss`-Rückruf der Seite (S-E1) — beides ihre eigenen Wege.
@Suite(.serialized) @MainActor struct OtherVersionFilmHostedTests: DetailVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    private func open(
        ids: [String] = ["a", "b"], model: ParentalControlModel? = nil, reader: DetailVersionDeckReader = DetailVersionDeckReader(),
        visit: DetailVersionVisit? = DetailVersionVisit(kind: .vod, gateOpen: true, userEnabled: true)
    ) async throws -> (DetailVersionHosted, DetailVersionDeckReader) {
        provide(reader, ids: ids)
        let hosted = try host(reader: reader, visit: visit, model: model)
        hosted.probe.recordsOnly = true
        await settle { hosted.probe.play != nil && shownID(hosted) == (ids.count > 1 ? "a" : nil) }
        return (hosted, reader)
    }

    /// Der Start der Seite, dann das Angebot, das der Player von jetzt hätte.
    private func start(_ hosted: DetailVersionHosted) async throws -> PlayerVersionOffer? {
        let press = try #require(hosted.probe.play)
        press(.automatic)
        return hosted.probe.otherVersion.offer?()
    }

    private func dismissed(_ hosted: DetailVersionHosted) throws {
        let id = hosted.probe.otherVersion.closedByPress ?? hosted.probe.otherVersion.recordedPresentation
        let dismiss = try #require(hosted.probe.otherVersion.dismissed)
        dismiss() // auf iOS und tvOS belegt: erst onDismiss …
        if let id {
            let disappeared = try #require(hosted.probe.otherVersion.disappeared)
            disappeared(id) // … dann das Verschwinden des Covers mit seiner Kennung (das allein löst auf)
        }
    }

    private func openedCount(_ hosted: DetailVersionHosted) -> Int { hosted.probe.opened.count }

    // MARK: HE1, HE10: Wann es den Knopf gibt

    @Test func he1KnopfNurMitWeitererFreierFassung() async throws {
        try await withDebugGate(true) {
            let (two, _) = try await open(ids: ["a", "b"])
            #expect(try await start(two) != nil, "zwei Fassungen: Angebot")
            await two.close()
            let (one, _) = try await open(ids: ["a"])
            #expect(try await start(one) == nil, "eine Fassung: kein Angebot")
            await one.close()
        }
    }

    @Test func he10SeiteOhneFassungswahlKeinAngebot() async throws {
        try await withDebugGate(true) {
            let (hosted, _) = try await open(visit: DetailVersionVisit(kind: .vod, gateOpen: true, userEnabled: false))
            #expect(try await start(hosted) == nil)
            #expect(hosted.probe.began == nil, "kein Anspruch, kein neuer Weg")
            await hosted.close()
        }
    }

    // MARK: HE5: Wechsel und genau ein Start (E3, E9)

    @Test func he5FilmEineWeitereFassungWechseltDirektUndStartetGenauEinmal() async throws {
        try await withDebugGate(true) {
            let (hosted, _) = try await open()
            let offer = try #require(try await start(hosted))
            #expect(openedCount(hosted) == 1)
            offer.choose(.init(episode: nil))
            #expect(hosted.probe.otherVersion.recordedPresentation == nil, "Der Druck schließt den Player")
            try dismissed(hosted)
            await settle { openedCount(hosted) == 2 }
            #expect(shownID(hosted) == "b", "Wechsel auf die einzige weitere Fassung ohne Dialog")
            #expect(hosted.probe.opened.last?.streamID == "b" && hosted.probe.opened.last?.policy == .automatic)
            await settle()
            #expect(openedCount(hosted) == 2, "genau ein Start")
            #expect(hosted.probe.otherVersion.dialogs.allSatisfy { $0.entries == nil }, "kein Dialog")
            await hosted.close()
        }
    }

    // MARK: HE3, A5: Dialog

    @Test func he3DialogNenntNurDeckFassungenOhneDieGezeigte() async throws {
        try await withDebugGate(true) {
            let (hosted, _) = try await open(ids: ["a", "b", "c"])
            let offer = try #require(try await start(hosted))
            offer.choose(.init(episode: nil))
            try dismissed(hosted)
            await settle { hosted.probe.otherVersion.dialogs.last?.entries != nil }
            let entries = try #require(hosted.probe.otherVersion.dialogs.last?.entries)
            #expect(entries.map(\.id) == ["b", "c"], "ohne die gezeigte Fassung, nur Fassungen des Decks")
            #expect(entries.allSatisfy { !$0.label.isEmpty })
            #expect(shownID(hosted) == "a", "noch kein Wechsel")
            #expect(openedCount(hosted) == 1, "und kein Start")
            await hosted.close()
        }
    }

    @Test func dialogKnopfWechseltUndStartetEinmal() async throws {
        try await withDebugGate(true) {
            let (hosted, _) = try await open(ids: ["a", "b", "c"])
            let offer = try #require(try await start(hosted))
            offer.choose(.init(episode: nil))
            try dismissed(hosted)
            await settle { hosted.probe.otherVersion.dialogs.last?.entries != nil }
            let frame = try #require(hosted.probe.otherVersion.dialogs.last)
            frame.choose("c")
            await settle { openedCount(hosted) == 2 }
            #expect(shownID(hosted) == "c")
            #expect(hosted.probe.opened.last?.streamID == "c")
            await hosted.close()
        }
    }

    @Test func he4VeralteterDialogknopfWechseltNichts() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false
            )
            let (hosted, reader) = try await open(ids: ["a", "b", "c"], model: model)
            let offer = try #require(try await start(hosted))
            offer.choose(.init(episode: nil))
            try dismissed(hosted)
            await settle { hosted.probe.otherVersion.dialogs.last?.entries != nil }
            let stale = try #require(hosted.probe.otherVersion.dialogs.last)
            model.noteCatalogChanged()
            provide(reader, ids: ["a", "b", "c"])
            await settle { hosted.probe.otherVersion.dialogs.last?.entries == nil }
            stale.choose("b")
            await settle()
            #expect(shownID(hosted) == "a", "der alte Knopf scheitert an S2")
            #expect(openedCount(hosted) == 1, "und startet nichts")
            await hosted.close()
        }
    }

    /// A5: Bei Entwertung zeichnet der Dialog nie alte Namen, Kategorien, Anzahl oder VoiceOver-Texte — der Inhalt ist `nil`
    /// (geschlossen) in jedem Bild nach dem Ereignis.
    private func expectDialogClosesOn(
        _ event: (ParentalControlModel, DetailVersionDeckReader) -> Void, ids: [String] = ["a", "b", "c"],
        deckAfter: [String]? = nil, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false
            )
            let (hosted, reader) = try await open(ids: ids, model: model)
            let offer = try #require(try await start(hosted))
            offer.choose(.init(episode: nil))
            try dismissed(hosted)
            await settle { hosted.probe.otherVersion.dialogs.last?.entries != nil }
            #expect(hosted.probe.otherVersion.dialogs.last?.entries != nil, "Dialog steht", sourceLocation: sourceLocation)
            let before = hosted.probe.otherVersion.dialogs.count
            if let deckAfter { provide(reader, ids: deckAfter) }
            event(model, reader)
            await settle()
            let after = hosted.probe.otherVersion.dialogs.dropFirst(before)
            #expect(hosted.probe.otherVersion.dialogs.last?.entries == nil, "geschlossen", sourceLocation: sourceLocation)
            #expect(after.allSatisfy { $0.entries == nil }, "nie ein Bild mit alten Inhalten danach", sourceLocation: sourceLocation)
            await hosted.close()
        }
    }

    @Test func a5SperreEinerAnderenFassungSchliesstDenDialog() async throws {
        try await expectDialogClosesOn({ model, _ in model.noteCatalogChanged() }, deckAfter: ["a", "b"])
    }

    @Test func a5KatalogwechselSchliesstDenDialog() async throws {
        try await expectDialogClosesOn({ model, _ in model.noteCatalogChanged() })
    }

    @Test func a5DeckOhneDieGezeigteFassungSchliesstDenDialog() async throws {
        try await expectDialogClosesOn({ model, _ in model.noteCatalogChanged() }, deckAfter: ["b", "c"])
    }

    @Test func a5DebugTorZuSchliesstDenDialog() async throws {
        try await expectDialogClosesOn({ _, _ in TitleGroupingReadGate.setDebugOverride(false) })
    }

    // MARK: HE2, A5: Knopf bei offener Fehleransicht

    @Test func he2SperreDerEinzigenAlternativeNimmtDenKnopfUndEntwertetDenAltenDruck() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false
            )
            let (hosted, reader) = try await open(model: model)
            let offer = try #require(try await start(hosted))
            provide(reader, ids: ["a"])
            model.noteCatalogChanged()
            await settle { hosted.probe.otherVersion.offer?() == nil }
            #expect(hosted.probe.otherVersion.offer?() == nil, "Knopf weg, solange der Player offen ist")
            offer.choose(.init(episode: nil)) // ein alter Druck
            try dismissed(hosted)
            await settle()
            #expect(shownID(hosted) == nil && openedCount(hosted) == 1, "kein Dialog, kein Wechsel, kein Start")
            #expect(hosted.probe.otherVersion.dialogs.allSatisfy { $0.entries == nil })
            await hosted.close()
        }
    }

    @Test func debugTorZuNimmtDenKnopf() async throws {
        try await withDebugGate(true) {
            let (hosted, _) = try await open()
            _ = try await start(hosted)
            #expect(hosted.probe.otherVersion.offer?() != nil)
            TitleGroupingReadGate.setDebugOverride(false)
            await settle { hosted.probe.otherVersion.offer?() == nil }
            #expect(hosted.probe.otherVersion.offer?() == nil)
            await hosted.close()
        }
    }

}

/// Ticket-Tests in einer Erweiterung (Typlängen-Grenze).
extension OtherVersionFilmHostedTests {
    // MARK: S-E1: Das Ticket gilt nur unter dem Stand des Drucks

    @Test func sE1AlternativeEntfaelltZwischenDruckUndOnDismissKeinWechselKeinDialog() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false
            )
            let (hosted, reader) = try await open(ids: ["a", "b", "c"], model: model)
            let offer = try #require(try await start(hosted))
            offer.choose(.init(episode: nil)) // gültiger Druck: Ticket steht
            provide(reader, ids: ["a"])      // danach: Alternativen gesperrt
            model.noteCatalogChanged()
            await settle { hosted.probe.frames.last?.presentation == nil }
            try dismissed(hosted)
            await settle()
            #expect(shownID(hosted) == nil && openedCount(hosted) == 1, "kein Wechsel, kein Start")
            #expect(hosted.probe.otherVersion.dialogs.allSatisfy { $0.entries == nil }, "kein Dialog")
            await hosted.close()
        }
    }

    @Test func sE1KatalogwechselZwischenDruckUndOnDismissEntwertetDasTicketAuchBeiGleichemDeck() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false
            )
            let (hosted, reader) = try await open(ids: ["a", "b"], model: model)
            let offer = try #require(try await start(hosted))
            let oldToken = hosted.probe.frames.last?.presentation?.token
            offer.choose(.init(episode: nil))
            model.noteCatalogChanged()
            provide(reader, ids: ["a", "b"])
            // Das Deck ist neu gelesen und die Darstellung besteht wieder — aber unter einem anderen Stempel.
            await settle { hosted.probe.frames.last?.presentation != nil && hosted.probe.frames.last?.presentation?.token != oldToken }
            #expect(hosted.probe.frames.last?.presentation?.token != oldToken)
            try dismissed(hosted)
            await settle()
            #expect(shownID(hosted) == "a" && openedCount(hosted) == 1, "das Ticket entstand unter dem alten Stempel")
            await hosted.close()
        }
    }

    // MARK: Tickets

    @Test func playerSchliesstOhneFehlerKeinTicket() async throws {
        try await withDebugGate(true) {
            let (hosted, _) = try await open(ids: ["a", "b", "c"])
            _ = try await start(hosted)
            try dismissed(hosted) // Schließen ohne Druck
            await settle()
            #expect(hosted.probe.otherVersion.dialogs.allSatisfy { $0.entries == nil } && shownID(hosted) == "a")
            #expect(openedCount(hosted) == 1)
            await hosted.close()
        }
    }

    @Test func zweiFehlerNacheinanderNurDasJuengsteTicketGiltUndWirdVerbraucht() async throws {
        try await withDebugGate(true) {
            let (hosted, _) = try await open(ids: ["a", "b", "c"])
            let first = try #require(try await start(hosted))
            let second = try #require(try await start(hosted)) // neuer Start ersetzt die Präsentation
            first.choose(.init(episode: nil))                    // Druck der ersetzten Präsentation: abgelehnt
            try dismissed(hosted)
            await settle()
            #expect(hosted.probe.otherVersion.dialogs.allSatisfy { $0.entries == nil }, "das alte Ticket gibt es nie")
            _ = try await start(hosted)
            second.choose(.init(episode: nil))                   // gehört nicht mehr der offenen Präsentation
            try dismissed(hosted)
            await settle()
            #expect(hosted.probe.otherVersion.dialogs.allSatisfy { $0.entries == nil })
            let third = try #require(try await start(hosted))
            third.choose(.init(episode: nil))
            try dismissed(hosted)
            await settle { hosted.probe.otherVersion.dialogs.last?.entries != nil }
            #expect(hosted.probe.otherVersion.dialogs.last?.entries?.count == 2)
            let shown = hosted.probe.otherVersion.dialogs.count
            try dismissed(hosted) // zweiter Rückruf ohne Druck: nichts
            await settle()
            #expect(hosted.probe.otherVersion.dialogs.count == shown)
            await hosted.close()
        }
    }

}

/// Der Autostart des Films (S-A, A7) — in einer Erweiterung, damit der Typrumpf unter der Längengrenze bleibt.
extension OtherVersionFilmHostedTests {
    // MARK: A7: Autostart

    @Test func he6ZaehlerwechselVorKnopfBereitKeinStart() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false
            )
            let (hosted, _) = try await open(model: model)
            let offer = try #require(try await start(hosted))
            hosted.standReader.holdNext(1) // der Knopf der neuen Seite ist noch nicht bereit
            offer.choose(.init(episode: nil))
            try dismissed(hosted)
            await settle { shownID(hosted) == "b" || hosted.probe.frames.last?.presentation?.options.first(where: \.isSelected)?.id == "b" }
            model.noteCatalogChanged()
            hosted.standReader.release()
            await settle()
            #expect(openedCount(hosted) == 1, "Zähler gewechselt, bevor der Knopf bereit war: kein Start")
            await hosted.close()
        }
    }

    @Test func he7AZuBZuAStartetNicht() async throws {
        try await withDebugGate(true) {
            let (hosted, _) = try await open()
            let offer = try #require(try await start(hosted))
            hosted.standReader.holdNext(1)
            offer.choose(.init(episode: nil))
            try dismissed(hosted)
            await settle { shownID(hosted) == "b" }
            let (back, menu) = try #require(choice(hosted, "a"))
            menu(back)
            await settle { shownID(hosted) == "a" }
            hosted.standReader.release()
            await settle()
            #expect(openedCount(hosted) == 1, "der Auftrag gehörte dem Besuch des Wechsels")
            await hosted.close()
        }
    }

    @Test func ersatzwechselVerbrauchtDenAuftrag() async throws {
        try await withDebugGate(true) {
            let (hosted, _) = try await open(ids: ["a", "b", "c"])
            let offer = try #require(try await start(hosted))
            hosted.standReader.holdNext(1)
            offer.choose(.init(episode: nil))
            try dismissed(hosted)
            await settle { hosted.probe.otherVersion.dialogs.last?.entries != nil }
            let frame = try #require(hosted.probe.otherVersion.dialogs.last)
            frame.choose("b")
            await settle { shownID(hosted) == "b" }
            let (other, menu) = try #require(choice(hosted, "c")) // ein Ersatz: normaler Wechsel ohne Auftrag
            menu(other)
            await settle { shownID(hosted) == "c" }
            hosted.standReader.release()
            await settle()
            #expect(openedCount(hosted) == 1, "kein Start der Ersatzfassung")
            await hosted.close()
        }
    }

    @Test func manuellerStartVorBereitschaftVerbrauchtDenAuftrag() async throws {
        try await withDebugGate(true) {
            let (hosted, _) = try await open()
            let offer = try #require(try await start(hosted))
            hosted.standReader.holdNext(1)
            offer.choose(.init(episode: nil))
            try dismissed(hosted)
            await settle { shownID(hosted) == "b" }
            let manual = try #require(hosted.probe.play)
            manual(.automatic) // der Nutzer startet selbst
            #expect(openedCount(hosted) == 2)
            hosted.standReader.release()
            await settle()
            #expect(openedCount(hosted) == 2, "der Auftrag startet danach nicht noch einmal")
            await hosted.close()
        }
    }

    @Test func hintergrundVerbrauchtDenAuftragOhneStart() async throws {
        try await withDebugGate(true) {
            let (hosted, _) = try await open()
            let offer = try #require(try await start(hosted))
            hosted.standReader.holdNext(1)
            offer.choose(.init(episode: nil))
            try dismissed(hosted)
            await settle { shownID(hosted) == "b" }
            hosted.navigator.phase = .background
            await settle()
            hosted.navigator.phase = .active
            hosted.standReader.release()
            await settle()
            #expect(openedCount(hosted) == 1, "Hintergrund: verbraucht, kein Start auch nach der Rückkehr")
            await hosted.close()
        }
    }

    @Test func he8PlayerDerNeuenSeiteSchliesstKeinZweiterStart() async throws {
        try await withDebugGate(true) {
            let (hosted, _) = try await open()
            let offer = try #require(try await start(hosted))
            offer.choose(.init(episode: nil))
            try dismissed(hosted)
            await settle { openedCount(hosted) == 2 }
            try dismissed(hosted) // der Player der neuen Seite schließt
            await settle()
            #expect(openedCount(hosted) == 2)
            await hosted.close()
        }
    }
}
#endif
