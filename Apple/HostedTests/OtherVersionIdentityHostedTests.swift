import Foundation
import SwiftData
import SwiftUI
import Testing
import UIKit
import IPTVModels
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-908 P4e-2: „Eine Fehleraktion, ein Schließrücklauf oder eine Dialogaktion wirkt nur unter der Identität
/// ihrer Entstehung.“ Je Weg W1 bis W5 und der Standlauf der Zielseite; die Seite läuft mit der Prüfnaht, der Dialog ist der
/// echte native Dialog im Fenster, und W5 ändert das echte Jugendschutzmodell.
@Suite(.serialized) @MainActor struct OtherVersionIdentityHostedTests: DetailVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    private func open(
        ids: [String] = ["a", "b"], model: ParentalControlModel? = nil, reader: DetailVersionDeckReader = DetailVersionDeckReader(),
        override: ParentalGateResolveOverride? = nil, recordsOnly: Bool = true, native: Bool = false
    ) async throws -> (DetailVersionHosted, DetailVersionDeckReader) {
        provide(reader, ids: ids)
        let hosted = try host(reader: reader, model: model, override: override, attachScene: native)
        hosted.probe.recordsOnly = recordsOnly
        await settle { hosted.probe.play != nil && shownID(hosted) == "a" }
        return (hosted, reader)
    }

    private func start(_ hosted: DetailVersionHosted) throws -> PlayerVersionOffer? {
        let press = try #require(hosted.probe.play)
        press(.automatic)
        return hosted.probe.otherVersion.offer?()
    }

    /// Die beiden Rückrufe eines Covers, **einzeln** zugestellt: erst `onDismiss` (ungebunden), dann das Verschwinden mit der Kennung.
    private func dismissOnly(_ hosted: DetailVersionHosted) throws {
        let dismiss = try #require(hosted.probe.otherVersion.dismissed)
        dismiss()
    }

    private func disappear(_ hosted: DetailVersionHosted, _ closed: UUID?) throws {
        guard let closed else { return }
        let disappeared = try #require(hosted.probe.otherVersion.disappeared)
        disappeared(closed)
    }

    private func dismissed(_ hosted: DetailVersionHosted, _ closed: UUID?) throws {
        try dismissOnly(hosted)
        try disappear(hosted, closed)
    }

    private func closedByPress(_ hosted: DetailVersionHosted) -> UUID? { hosted.probe.otherVersion.closedByPress }
    private func recorded(_ hosted: DetailVersionHosted) -> UUID? { hosted.probe.otherVersion.recordedPresentation }
    private func openedCount(_ hosted: DetailVersionHosted) -> Int { hosted.probe.opened.count }
    private func token(_ hosted: DetailVersionHosted) -> DetailVersionToken? { hosted.probe.frames.last?.presentation?.token }

    /// Ein neues, gültiges Deck unter neuem Stempel (Katalogwechsel), die Darstellung steht wieder.
    private func renewDeck(_ hosted: DetailVersionHosted, _ model: ParentalControlModel) async {
        let old = token(hosted)
        model.noteCatalogChanged()
        await settle { token(hosted) != nil && token(hosted) != old }
    }

    private func plainModel() -> ParentalControlModel {
        ParentalControlModel(store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false)
    }

    // MARK: W1: Druck auf der Seite

    @Test func w1AlteAktionStelltUnterNeuemDeckKeinTicketAus() async throws {
        try await withDebugGate(true) {
            let model = plainModel()
            let (hosted, _) = try await open(ids: ["a", "b", "c"], model: model)
            let old = try #require(try start(hosted))
            await renewDeck(hosted, model)
            let fresh = try #require(hosted.probe.otherVersion.offer?(), "das Angebot von jetzt besteht")
            old.choose(.init(episode: nil)) // die gespeicherte Aktion des alten Knopfs, gleiche Player-Kennung
            #expect(closedByPress(hosted) == nil, "kein Ticket, der Player wurde nicht geschlossen")
            try dismissed(hosted, recorded(hosted))
            await settle()
            #expect(shownID(hosted) == "a" && openedCount(hosted) == 1)
            #expect(hosted.probe.otherVersion.dialogs.allSatisfy { $0.entries == nil }, "kein Dialog")
            _ = fresh
            await hosted.close()
        }
    }

    @Test func w1NeueAktionWirktUnterNeuemDeck() async throws {
        try await withDebugGate(true) {
            let model = plainModel()
            let (hosted, _) = try await open(ids: ["a", "b"], model: model)
            _ = try #require(try start(hosted))
            await renewDeck(hosted, model)
            let fresh = try #require(hosted.probe.otherVersion.offer?())
            fresh.choose(.init(episode: nil))
            try dismissed(hosted, closedByPress(hosted))
            await settle { openedCount(hosted) == 2 }
            #expect(shownID(hosted) == "b" && openedCount(hosted) == 2, "die neue Aktion wechselt und startet einmal")
            await hosted.close()
        }
    }

    // MARK: W3: Schließrücklauf

    @Test func w3TicketAMitErsatzpraesentationAbschlussAFuehrtNichtsAus() async throws {
        try await withDebugGate(true) {
            let (hosted, _) = try await open()
            let offerA = try #require(try start(hosted))
            offerA.choose(.init(episode: nil))             // Ticket A, Präsentation A schließt
            let closedA = closedByPress(hosted)
            _ = try start(hosted)                           // Ersatzpräsentation Q ist offen
            try dismissed(hosted, closedA)                  // der Abschluss von A kommt jetzt
            await settle()
            #expect(shownID(hosted) == "a", "kein Wechsel")
            #expect(openedCount(hosted) == 2, "kein Autostart: nur die beiden Starts der Seite A")
            #expect(hosted.probe.otherVersion.dialogs.allSatisfy { $0.entries == nil })
            await hosted.close()
        }
    }

    @Test func w3SpaeterAbschlussAVerbrauchtTicketBNichtBWartetAufSeinenEigenen() async throws {
        try await withDebugGate(true) {
            let (hosted, _) = try await open()
            let offerA = try #require(try start(hosted))
            offerA.choose(.init(episode: nil))              // Ticket A
            let closedA = closedByPress(hosted)
            let offerB = try #require(try start(hosted))   // Q
            offerB.choose(.init(episode: nil))              // Ticket B überschreibt A
            let closedB = closedByPress(hosted)
            #expect(closedA != closedB)
            try dismissed(hosted, closedA)                  // später Abschluss von A
            await settle()
            #expect(shownID(hosted) == "a" && openedCount(hosted) == 2, "B ist nicht verbraucht, nichts geschieht")
            try dismissed(hosted, closedB)                  // der eigene Abschluss von B
            await settle { openedCount(hosted) == 3 }
            #expect(shownID(hosted) == "b" && openedCount(hosted) == 3, "B wechselt und startet auf seinem eigenen Abschluss")
            await hosted.close()
        }
    }

    @Test func w3VerschwindenVorOnDismissWirktGleich() async throws {
        try await withDebugGate(true) {
            let (hosted, _) = try await open()
            let offer = try #require(try start(hosted))
            offer.choose(.init(episode: nil))
            try disappear(hosted, closedByPress(hosted)) // erst das Verschwinden mit der eigenen Kennung löst auf
            await settle { openedCount(hosted) == 2 }
            try dismissOnly(hosted)                       // das ungebundene onDismiss danach: ohne Wirkung
            await settle()
            #expect(shownID(hosted) == "b" && openedCount(hosted) == 2, "genau eine Auflösung")
            await hosted.close()
        }
    }

    /// Verschachtelt: A schließt noch, B hat sein Ticket reserviert. Die Rückrufe fremder Covers lösen nichts auf.
    private func nested(_ order: [String]) async throws {
        try await withDebugGate(true) {
            let (hosted, _) = try await open()
            let offerA = try #require(try start(hosted))
            offerA.choose(.init(episode: nil))
            let closedA = closedByPress(hosted)
            let offerB = try #require(try start(hosted))
            offerB.choose(.init(episode: nil)) // Ticket B
            let closedB = closedByPress(hosted)
            for step in order {
                switch step {
                case "dismiss": try dismissOnly(hosted)
                case "A": try disappear(hosted, closedA)
                default:
                    #expect(openedCount(hosted) == 2 && shownID(hosted) == "a", "vor dem eigenen Verschwinden von B: kein Verbrauch, kein Start")
                    #expect(hosted.probe.otherVersion.dialogs.allSatisfy { $0.entries == nil })
                    try disappear(hosted, closedB)
                }
                await settle()
            }
            await settle { openedCount(hosted) == 3 }
            #expect(shownID(hosted) == "b" && openedCount(hosted) == 3, "danach genau eine Auflösung")
            await hosted.close()
        }
    }

    @Test func w3VerschachteltOnDismissAdannOnDisappearB() async throws { try await nested(["dismiss", "B"]) }

    @Test func w3VerschachteltOnDismissBdannDisappearAdannDisappearB() async throws { try await nested(["dismiss", "A", "B"]) }

    @Test func w3ReguaresCoverOhneMerkKennungVorDemTicketCoverHatKeinenEinfluss() async throws {
        try await withDebugGate(true) {
            let (hosted, _) = try await open()
            TitleGroupingReadGate.setDebugOverride(false) // Lese-Tor zu: Der Start trägt keine Merk-Kennung
            _ = try start(hosted)
            let plain = recorded(hosted)
            TitleGroupingReadGate.setDebugOverride(true)
            await settle { shownID(hosted) == "a" }
            let offer = try #require(try start(hosted))
            offer.choose(.init(episode: nil))                // Ticket des zweiten Covers
            try dismissed(hosted, plain)                     // das reguläre Cover schließt zuerst
            await settle()
            #expect(shownID(hosted) == "a" && openedCount(hosted) == 2, "ohne Einfluss: nichts verbraucht, nichts gestartet")
            try dismissed(hosted, closedByPress(hosted))     // das Ticket-Cover schließt
            await settle { openedCount(hosted) == 3 }
            #expect(shownID(hosted) == "b" && openedCount(hosted) == 3, "genau eine Auflösung")
            await hosted.close()
        }
    }

    // MARK: Standlauf der Zielseite

    @Test func standlaufErsetztVorBereitschaftKeinStart() async throws {
        try await withDebugGate(true) {
            let (hosted, _) = try await open()
            let offer = try #require(try start(hosted))
            hosted.standReader.holdNext(1)                   // der erste Lauf der Zielseite steht an
            offer.choose(.init(episode: nil))
            try dismissed(hosted, closedByPress(hosted))
            await settle { shownID(hosted) == "b" }
            TitleGroupingReadGate.setDebugOverride(false)    // der erste Lauf wird ersetzt (neuer Lauf, neuer Stempel)
            TitleGroupingReadGate.setDebugOverride(true)
            await settle { hosted.standReader.calls.count >= 2 }
            hosted.standReader.release()                     // der erste Lauf wird quittiert
            await settle()
            #expect(openedCount(hosted) == 1, "kein Start: Der Auftrag gehörte dem ersten Lauf")
            await hosted.close()
        }
    }
}

/// W4: Dialogaktionen (B-951: mit Fenster in der Szene der App).
extension OtherVersionIdentityHostedTests {
    /// **Verlauf der Dialog-Frames für Fehlermeldungen** (B-951): Kennung (4 Zeichen, `nil` = geschlossen) und Eintragszahl
    /// (`∅` = kein Inhalt) je Frame, die Reihenfolge der Cover-Rückrufe und jedes Schließen eines Dialogs (Weg, Treffer `+`).
    ///
    /// **Ursache des Wackelns (B-951, gemessen 2026-12-06):** UIKit zeigt je Fenster nur eine Darstellung. Öffnet B, solange
    /// A noch steht oder ausblendet (gemessen bis 1 s), lehnt UIKit B ab, und SwiftUI schreibt `isPresented = false` über den
    /// Setter von B (`B:binding+`): B schließt. Ohne Szene scheitert jede Darstellung, das Fenster war dort beliebig eng.
    /// In der App liegt zwischen A und B immer ein Player-Cover, das selbst auf A wartet. Deshalb läuft W4 mit Szene und
    /// öffnet B erst, wenn A nativ verschwunden ist; die Identitätsprüfung der späten Rückläufe bleibt der Gegenstand.
    private func short(_ id: UUID?) -> String { id.map { String($0.uuidString.prefix(4)) } ?? "nil" }

    /// Ob **im eigenen Testfenster** ein nativer Dialog präsentiert ist (B-951): Der Szenenkontext ist erst
    /// belegt, wenn UIKit den Dialog wirklich zeigt; ein grüner Zustand der Prüfnaht allein beweist das nicht.
    /// Liefert den Controller, damit ein Test A und B **als eigene Controller** unterscheiden kann:
    /// Die Schließanimation von A kann noch laufen, wenn B schon im Zustand steht.
    private func nativeDialog(_ hosted: DetailVersionHosted) -> UIAlertController? {
        var presented = hosted.window.rootViewController?.presentedViewController
        while let controller = presented {
            if let alert = controller as? UIAlertController, !alert.isBeingDismissed { return alert }
            presented = controller.presentedViewController
        }
        return nil
    }

    /// Wartet, bis im eigenen Testfenster keine Darstellung mehr steht (auch keine ausblendende), höchstens 6 s.
    private func waitUntilNothingPresented(_ hosted: DetailVersionHosted) async {
        for _ in 0..<120 where hosted.window.rootViewController?.presentedViewController != nil {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func dialogHistory(_ hosted: DetailVersionHosted) -> String {
        hosted.probe.otherVersion.dialogs.map { f in
            short(f.id) + (f.entries.map { "\($0.count)" } ?? "∅")
        }.joined(separator: " ") + " | cb " + hosted.probe.otherVersion.callbackOrder.joined(separator: ",")
            + " | close " + hosted.probe.otherVersion.closeLog.map { short($0.id) + ":" + $0.via.rawValue + ($0.hit ? "+" : "-") }
                .joined(separator: ",")
    }

    @Test func w4AlterDialogRueckrufTrifftDenNeuerenDialogNicht() async throws {
        try await withDebugGate(true) {
            let (hosted, _) = try await open(ids: ["a", "b", "c"], native: true)
            let offerA = try #require(try start(hosted))
            offerA.choose(.init(episode: nil))
            try dismissed(hosted, closedByPress(hosted))
            await settle { hosted.probe.otherVersion.dialogs.last?.entries != nil }
            let frameA = try #require(hosted.probe.otherVersion.dialogs.last)
            await settle { nativeDialog(hosted) != nil }
            let alertA = try #require(nativeDialog(hosted), "Dialog A steht nativ im eigenen Testfenster")
            frameA.cancel()                                  // Dialog A abgebrochen
            await settle { hosted.probe.otherVersion.dialogs.last?.entries == nil }
            await waitUntilNothingPresented(hosted)          // wie in der App: B erst, wenn A nativ verschwunden ist
            #expect(hosted.window.rootViewController?.presentedViewController == nil, "A ist nativ verschwunden")
            let offerB = try #require(try start(hosted))     // identisches Token
            offerB.choose(.init(episode: nil))
            try dismissed(hosted, closedByPress(hosted))
            await settle { hosted.probe.otherVersion.dialogs.last?.entries != nil }
            let frameB = try #require(hosted.probe.otherVersion.dialogs.last)
            await settle { nativeDialog(hosted).map { $0 !== alertA } ?? false }
            let alertB = try #require(nativeDialog(hosted), "Dialog B steht nativ im eigenen Testfenster")
            #expect(alertB !== alertA, "B ist ein eigener nativer Dialog, nicht der verschwindende A")
            let historyAtB = dialogHistory(hosted)
            #expect(frameB.id != frameA.id && frameB.entries == frameA.entries, "gleiche Einträge, eigene Identität")
            frameA.choose("b")                               // beide späten Rückläufe von A
            frameA.cancel()
            await settle()
            let now = try #require(hosted.probe.otherVersion.dialogs.last)
            #expect(
                now.id == frameB.id && now.entries == frameB.entries,
                "B behält Namen, Gruppen und Aktionen; A=\(short(frameA.id)) B=\(short(frameB.id)) bei B: \(historyAtB) jetzt: \(dialogHistory(hosted))"
            )
            #expect(
                !hosted.probe.otherVersion.closeLog.contains { $0.id == frameB.id && $0.hit }, "nichts hat B geschlossen: \(dialogHistory(hosted))"
            )
            #expect(shownID(hosted) == "a" && openedCount(hosted) == 2, "kein Wechsel, kein Autostart")
            frameB.choose("c")
            await settle { openedCount(hosted) == 3 }
            #expect(shownID(hosted) == "c" && openedCount(hosted) == 3, "B wirkt; Verlauf: \(dialogHistory(hosted))")
            await hosted.close()
        }
    }
}

/// W5: die echte Änderung des Jugendschutzmodells (PIN, Sperrliste, Sitzung) und die sichtbare Oberfläche.
extension OtherVersionIdentityHostedTests {
    /// Alle sichtbaren Texte aller Fenster (UIKit-Beschriftungen): auch die Schaltflächen des nativen Dialogs.
    private func visibleTexts() -> [String] {
        var out: [String] = []
        func visit(_ view: UIView) {
            if let label = view as? UILabel, !label.isHidden, let text = label.text ?? label.attributedText?.string { out.append(text) }
            if let text = view.accessibilityLabel, !text.isEmpty { out.append(text) }
            if let button = view as? UIButton, let title = button.currentTitle ?? button.currentAttributedTitle?.string { out.append(title) }
            let name = String(describing: type(of: view))
            if name.contains("Alert") || name.contains("Action") { out.append("«\(name)»") }
            view.subviews.forEach(visit)
        }
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).forEach(visit)
        return out
    }

    private func realModel() async throws -> (ParentalControlModel, ParentalPIN) {
        let model = ParentalControlModel(
            store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true
        )
        await model.load()
        #expect(await model.setUpPINForVersionTests("1234") == .saved)
        let pin = try #require(ParentalPIN("1234"))
        #expect(await model.verify(pin) == .verified)
        model.relock() // Sitzung gesperrt: Die Sperrliste greift
        return (model, pin)
    }

    private func readerHonoringLocks(ids: [String]) -> DetailVersionDeckReader {
        let reader = DetailVersionDeckReader()
        provide(reader, ids: ids)
        let source = sourceSnapshot.id
        reader.hides { locks, group in
            switch locks {
            case .enforced(let list): list.lockedGroups.contains(HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: group))
            case .lockEverything: true
            default: false
            }
        }
        return reader
    }

    /// Sperrt eine Kategorie über den echten Weg des Modells: Sitzung öffnen, Kategorie sperren, Sitzung schließen.
    private func lockGroup(_ title: String, model: ParentalControlModel, pin: ParentalPIN) async {
        #expect(await model.verify(pin) == .verified)
        #expect(await model.closeLock(group: HiddenGroupKey(sourceID: sourceSnapshot.id, kind: .vod, groupTitle: title), isRecognized: false))
        model.relock()
    }

    private var allowAll: ParentalGateResolveOverride { ParentalGateResolveOverride { _, _, _ in .allowed } }

    @Test func w5EchteSperreEinerAnderenFassungNimmtNamenGruppenAnzahlUndSchaltflaechenVomSichtbarenDialog() async throws {
        try await withDebugGate(true) {
            let (model, pin) = try await realModel()
            let reader = readerHonoringLocks(ids: ["a", "b", "c"])
            let (hosted, _) = try await open(ids: ["a", "b", "c"], model: model, reader: reader, override: allowAll, native: true)
            let offer = try #require(try start(hosted))
            offer.choose(.init(episode: nil))
            try dismissed(hosted, closedByPress(hosted))
            await settle { hosted.probe.otherVersion.dialogs.last?.entries != nil }
            let entries = try #require(hosted.probe.otherVersion.dialogs.last?.entries)
            #expect(entries.count == 2)
            await settle { entries.allSatisfy { visibleTexts().contains($0.label) } }
            #expect(entries.allSatisfy { visibleTexts().contains($0.label) }, "der native Dialog zeigt beide weiteren Fassungen")

            await lockGroup(row("c").groupTitle ?? "", model: model, pin: pin) // echte Änderung des Modells

            await settle { entries.allSatisfy { !visibleTexts().contains($0.label) } }
            #expect(entries.allSatisfy { !visibleTexts().contains($0.label) }, "weder Name noch Gruppe der gesperrten noch der bleibenden Fassung")
            #expect(hosted.probe.otherVersion.dialogs.last?.entries == nil, "kein Dialog mehr (nur noch eine weitere Fassung)")
            #expect(shownID(hosted) == "a" && openedCount(hosted) == 1)
            await hosted.close()
        }
    }

    @Test func w5EchteSperreDerAktuellenFassungNimmtDenDialogVonDerOberflaeche() async throws {
        try await withDebugGate(true) {
            let (model, pin) = try await realModel()
            let reader = readerHonoringLocks(ids: ["a", "b", "c"])
            let (hosted, _) = try await open(ids: ["a", "b", "c"], model: model, reader: reader, override: allowAll, native: true)
            let offer = try #require(try start(hosted))
            offer.choose(.init(episode: nil))
            try dismissed(hosted, closedByPress(hosted))
            await settle { hosted.probe.otherVersion.dialogs.last?.entries != nil }
            let entries = try #require(hosted.probe.otherVersion.dialogs.last?.entries)
            await settle { entries.allSatisfy { visibleTexts().contains($0.label) } }
            #expect(entries.allSatisfy { visibleTexts().contains($0.label) })

            await lockGroup(row("a").groupTitle ?? "", model: model, pin: pin) // die gezeigte Fassung wird gesperrt

            await settle { entries.allSatisfy { !visibleTexts().contains($0.label) } }
            #expect(entries.allSatisfy { !visibleTexts().contains($0.label) }, "keine Namen, Gruppen oder Schaltflächen mehr")
            #expect(hosted.probe.otherVersion.dialogs.last?.entries == nil)
            await hosted.close()
        }
    }

    /// Das Angebot für den Player bei **durchgehend offener** Präsentation: vor der echten Sperre da, danach weg.
    @Test func w5EchteSperreDerEinzigenAlternativeNimmtDasAngebotBeiDurchgehendOffenemPlayer() async throws {
        try await withDebugGate(true) {
            let (model, pin) = try await realModel()
            let reader = readerHonoringLocks(ids: ["a", "b"])
            let (hosted, _) = try await open(ids: ["a", "b"], model: model, reader: reader, override: allowAll)
            _ = try start(hosted) // Die Präsentation bleibt offen, es wird nichts geschlossen.
            #expect(hosted.probe.otherVersion.offer?() != nil, "vor der Sperre: Angebot vorhanden")
            await lockGroup(row("b").groupTitle ?? "", model: model, pin: pin)
            await settle { hosted.probe.otherVersion.offer?() == nil }
            #expect(recorded(hosted) != nil, "die Präsentation ist weiterhin offen")
            #expect(hosted.probe.otherVersion.offer?() == nil, "nach der Sperre: Angebot weg")
            await hosted.close()
        }
    }

    /// Die Reihenfolge der Rückrufe des echten Covers (belegt): erst `onDismiss`, dann verschwindet der Inhalt.
    @Test func schliessrueckrufReihenfolgeDesEchtenCovers() async throws {
        try await withDebugGate(true) {
            let (hosted, _) = try await open(ids: ["a", "b", "c"], recordsOnly: false, native: true)
            let press = try #require(hosted.probe.play)
            press(.automatic) // ein echter Player im echten Cover
            await settle { hosted.probe.otherVersion.offer?() != nil }
            let offer = try #require(hosted.probe.otherVersion.offer?(), "das Angebot für den offenen Player")
            offer.choose(.init(episode: nil)) // schließt das echte Cover
            await settle { hosted.probe.otherVersion.callbackOrder.count >= 2 }
            #expect(
                Array(hosted.probe.otherVersion.callbackOrder.prefix(2)) == ["dismiss", "disappear"],
                "belegt auf iOS: erst onDismiss, dann onDisappear des Covers"
            )
            // Mit beiden Signalen öffnet sich der echte native Dialog nach dem echten Schließen.
            await settle { hosted.probe.otherVersion.dialogs.last?.entries != nil }
            let entries = try #require(hosted.probe.otherVersion.dialogs.last?.entries)
            await settle { entries.allSatisfy { visibleTexts().contains($0.label) } }
            #expect(entries.allSatisfy { visibleTexts().contains($0.label) }, "der native Dialog steht nach dem echten Schließen: \(visibleTexts())")
            await hosted.close()
        }
    }
}
#endif
