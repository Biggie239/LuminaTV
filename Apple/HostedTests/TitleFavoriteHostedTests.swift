import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import IPTVModels
@testable import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// **Der Titel-Stern der gehosteten Filmseite** (B-908 P5b-2b, Plan §29.17.7, §29.21.8, §29.22 C4): TF-H1 bis TF-H6,
/// TF-H10 und TF-H9a bis d am **echten Stern der Seite**. Der Stern ist nicht antippbar; die Seite meldet Zustand und
/// Tipp-Weg an die Prüfnaht. **Schreibende Tests lösen den Tipp innerhalb von `TitleGroupingReleaseGate.$testOverride`
/// aus** (der Task erbt die Öffnung). Ordnung nur über Halter, Quittungen und Zähler, nie über Wartezeiten.
@Suite(.serialized) @MainActor struct TitleFavoriteHostedTests: DetailVersionWorld {
    let sourceSnapshot = SourceSnapshot(
        id: UUID(), kind: .m3uURL, displayName: "Test", credentialRef: UUID(), createdAt: Date()
    )

    fileprivate func ready(_ hosted: DetailVersionHosted) async {
        await settle { hosted.probe.favoriteFrames.last != nil }
    }

    fileprivate func finished(_ hosted: DetailVersionHosted, outcomes: Int = 1) async {
        await settle { hosted.probe.favoriteOutcomes.count >= outcomes }
    }

    // MARK: - TF-H1, TF-H2: Anzeige

    @Test func tfH1SternGefuelltUeberEineAndereFassung() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a", "b"])
            let (hosted, _) = try favHost(ids: ["a", "b"], reader: reader, rows: ["b"])
            await ready(hosted)
            #expect(hosted.probe.favoriteFrames.last?.isFavorite == true, "die Zeile liegt auf Fassung b, die Seite zeigt a")
            await hosted.close()
        }
    }

    @Test func tfH1bTippMitMitgliedEntferntDenTitel() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a", "b"])
            let (hosted, container) = try favHost(ids: ["a", "b"], reader: reader, rows: ["b"])
            await ready(hosted)
            favTap(hosted)
            await finished(hosted)
            #expect(hosted.probe.favoriteOutcomes == [.applied], "Absicht aus den Mitgliedern von jetzt: entfernen")
            #expect(try favRows(container).isEmpty)
            await settle { hosted.probe.favoriteFrames.last?.isFavorite == false }
            #expect(hosted.probe.favoriteFrames.last?.isFavorite == false)
            await hosted.close()
        }
    }

    @Test func tfH1cTippOhneMitgliedSetztDenUrsprung() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a", "b"])
            let (hosted, container) = try favHost(ids: ["a", "b"], reader: reader)
            await ready(hosted)
            favTap(hosted)
            await finished(hosted)
            #expect(hosted.probe.favoriteOutcomes == [.applied])
            #expect(try favRows(container) == ["a"])
            await settle { hosted.probe.favoriteFrames.last?.isFavorite == true }
            #expect(hosted.probe.favoriteFrames.last?.isFavorite == true)
            await hosted.close()
        }
    }

    @Test func tfH2GesperrteFassungFuelltNicht() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true
            )
            await model.load()
            #expect(await model.setUpPINForVersionTests("1234") == .saved)
            let pin = try #require(ParentalPIN("1234"))
            #expect(await model.verify(pin) == .verified)
            let blocked = HiddenGroupKey(sourceID: sourceSnapshot.id, kind: .vod, groupTitle: "EN | Movies b")
            #expect(await model.closeLock(group: blocked, isRecognized: false))
            model.relock()
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a", "b", "c"])
            let source = sourceSnapshot.id
            reader.hides { locks, group in
                if case .enforced(let list) = locks { return list.lockedGroups.contains(HiddenGroupKey(sourceID: source, kind: .vod, groupTitle: group)) }
                return false
            }
            let (hosted, _) = try favHost(ids: ["a", "b", "c"], reader: reader, rows: ["b"], model: model)
            await ready(hosted)
            #expect(hosted.probe.favoriteFrames.last?.isFavorite == false, "die Zeile liegt auf einer gesperrten Fassung")
            await hosted.close()
        }
    }

    // MARK: - TF-H3, TF-H4: Fassungswechsel bei wartendem Tipp

    @Test func tfH3TippDannSeitenwechselSchreibtNichts() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a", "b"])
            let (hosted, container) = try favHost(ids: ["a", "b"], reader: reader)
            await ready(hosted)
            let holder = TitleFavoriteGateHolder(source: sourceSnapshot.id)
            await favWaitHolder(holder)
            favTap(hosted)
            await favWaitQueued(source: sourceSnapshot.id)
            let (pick, choose) = try #require(choice(hosted, "b"))
            choose(pick)
            await settle { shownID(hosted) == "b" }
            await holder.finish()
            await finished(hosted)
            #expect(hosted.probe.favoriteOutcomes == [.rejected(.round)])
            #expect(try favRows(container).isEmpty)
            await hosted.close()
        }
    }

    @Test func tfH4AbaSchreibtNichtsFuerDenAltenTipp() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a", "b"])
            let (hosted, container) = try favHost(ids: ["a", "b"], reader: reader)
            await ready(hosted)
            let holder = TitleFavoriteGateHolder(source: sourceSnapshot.id)
            await favWaitHolder(holder)
            favTap(hosted)
            await favWaitQueued(source: sourceSnapshot.id)
            let (toB, chooseA) = try #require(choice(hosted, "b"))
            chooseA(toB)
            await settle { shownID(hosted) == "b" }
            let (toA, chooseB) = try #require(choice(hosted, "a"))
            chooseB(toA)
            await settle { shownID(hosted) == "a" }
            await holder.finish()
            await finished(hosted)
            #expect(hosted.probe.favoriteOutcomes == [.rejected(.round)], "auch auf der Ausgangsfassung bleibt der alte Tipp entwertet")
            #expect(try favRows(container).isEmpty)
            await hosted.close()
        }
    }

    // MARK: - TF-H5: Schreib-Öffner zu und wieder auf

    @Test func tfH5SchreibOeffnerZuAufMitWartendemTippSchreibtNichts() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a", "b"])
            let (hosted, container) = try favHost(ids: ["a", "b"], reader: reader)
            await ready(hosted)
            let holder = TitleFavoriteGateHolder(source: sourceSnapshot.id)
            await favWaitHolder(holder)
            favTap(hosted)
            await favWaitQueued(source: sourceSnapshot.id)
            TitleGroupingReleaseGate.setDebugWriteOverride(false)
            TitleGroupingReleaseGate.setDebugWriteOverride(nil)
            await holder.finish()
            await finished(hosted)
            #expect(hosted.probe.favoriteOutcomes == [.rejected(.gate)], "die Generation des Öffners wich ab")
            #expect(try favRows(container).isEmpty)
            await hosted.close()
        }
    }

    // MARK: - TF-H6: ohne Fassungswahl der Basis-Stern

    @Test func tfH6SeiteOhneFassungswahlHatDenBasisSternUndNullAufrufe() async throws {
        try await withDebugGate(false) {
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a", "b"])
            let (hosted, _) = try favHost(ids: ["a", "b"], reader: reader)
            await settle()
            #expect(reader.calls.isEmpty, "Lese-Tor zu: kein Leseraufruf")
            #expect(hosted.probe.favoriteFrames.isEmpty && hosted.probe.favoriteTaps.isEmpty, "kein Titel-Stern")
            #expect(hosted.sink.frames["detail.actions"] != nil, "die Seite steht wie heute")
            await hosted.close()
        }
    }

    @Test func tfH6bEineFassungBehaeltDenBasisStern() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a"])
            let (hosted, _) = try favHost(ids: ["a"], reader: reader)
            await settle { reader.calls.count == 1 }
            await settle()
            #expect(hosted.probe.favoriteFrames.isEmpty, "nur eine freie Fassung: heutiger Stern")
            await hosted.close()
        }
    }

    @Test func tfH6cSchreibGateZuHatDenBasisStern() async throws {
        try await withDebugGate(true, write: false) {
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a", "b"])
            let (hosted, _) = try favHost(ids: ["a", "b"], reader: reader)
            hosted.probe.titleStarGate = { TitleGroupingReleaseGate.snapshot.isOpen }
            // Erst die tatsächlich angebotene Fassungswahl abwarten: sonst bestünde die Prüfung auch ohne Deck.
            await settle { choice(hosted, "b") != nil }
            await settle()
            #expect(choice(hosted, "b") != nil, "die Fassungswahl steht")
            #expect(hosted.probe.favoriteFrames.isEmpty, "Build-Gate zu: kein Titel-Stern gebaut")
            #expect(hosted.probe.baseStarFrames > 0, "der Basis-Stern selbst steht")
            await hosted.close()
        }
    }

    @Test func tfH6dNutzerschalterAusHatDenBasisStern() async throws {
        try await withDebugGate(true) {
            let defaults = UserDefaults.standard
            let previous = defaults.object(forKey: TitleGroupingUserSetting.key) as? Bool
            TitleGroupingUserSetting.setEnabled(false)
            defer {
                if let previous { TitleGroupingUserSetting.setEnabled(previous) } else {
                    TitleGroupingUserSetting.reset()
                }
            }
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a", "b"])
            // Die Betriebsart der Hülle ist an (Fassungswahl arbeitet); nur der Nutzerschalter der Stern-Auswahl ist aus.
            let (hosted, _) = try favHost(ids: ["a", "b"], reader: reader)
            await settle { choice(hosted, "b") != nil }
            await settle()
            #expect(choice(hosted, "b") != nil, "die Fassungswahl steht")
            #expect(hosted.probe.favoriteFrames.isEmpty, "Schalter aus: kein Titel-Stern gebaut")
            #expect(hosted.probe.baseStarFrames > 0, "der Basis-Stern selbst steht")
            await hosted.close()
        }
    }

    // MARK: - TF-H10: veraltete Darstellung

    @Test func tfH10TippAufVeralteterDarstellungSchreibtNichts() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false
            )
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a", "b"])
            let (hosted, container) = try favHost(ids: ["a", "b"], reader: reader, model: model)
            await ready(hosted)
            let stale = hosted.probe.favoriteFrames.count - 1
            model.noteCatalogChanged()
            await settle { reader.calls.count >= 2 && hosted.probe.favoriteFrames.count > stale + 1 }
            favTap(hosted, index: stale)
            await settle()
            #expect(hosted.probe.favoriteTaps == [false], "Prüfung am Tipp (S-S1) lehnt ab")
            #expect(hosted.probe.favoriteOutcomes.isEmpty)
            #expect(try favRows(container).isEmpty)
            await hosted.close()
        }
    }

}

extension TitleFavoriteHostedTests {
    // MARK: - TF-H4b, TF-H4c: Aktion des alten Sterns nach dem Wechsel

    /// Die Aktion des Sterns von A, **im selben Hauptakteur-Zug** nach dem erfolgreichen Wechsel zu B ausgelöst: Die Seite
    /// von A steht noch, ihr Token passt zu ihr selbst. Erst die lebende Besuchsprüfung lehnt ab, bevor eine Runde entsteht.
    @Test func tfH4bAlteAktionImSelbenZugNachDemWechselSchreibtNichts() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a", "b"])
            let (hosted, container) = try favHost(ids: ["a", "b"], reader: reader)
            await ready(hosted)
            let staleA = hosted.probe.favoriteFrames.count - 1
            let (toB, choose) = try #require(choice(hosted, "b"))
            choose(toB)
            favTap(hosted, index: staleA)   // derselbe Zug: SwiftUI hat die Seite noch nicht ersetzt
            #expect(hosted.probe.favoriteTaps == [false], "kein Ticket, keine Runde aus dem alten Besuch")
            await settle { shownID(hosted) == "b" }
            await settle()
            #expect(hosted.probe.favoriteOutcomes.isEmpty)
            #expect(try favRows(container).isEmpty)
            await hosted.close()
        }
    }

    /// A→B→A: Die Aktion des ersten A-Sterns verdrängt den wartenden Tipp des lebenden A-Besuchs nicht.
    @Test func tfH4cAlteAktionVerdraengtDenAktuellenTippNicht() async throws {
        try await withDebugGate(true) {
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a", "b"])
            let (hosted, container) = try favHost(ids: ["a", "b"], reader: reader)
            await ready(hosted)
            let staleA = hosted.probe.favoriteFrames.count - 1
            let (toB, chooseFromA) = try #require(choice(hosted, "b"))
            chooseFromA(toB)
            await settle { shownID(hosted) == "b" }
            let (toA, chooseFromB) = try #require(choice(hosted, "a"))
            let framesOnB = hosted.probe.favoriteFrames.count
            chooseFromB(toA)
            await settle { shownID(hosted) == "a" }
            await settle { hosted.probe.favoriteFrames.count > framesOnB }
            let holder = TitleFavoriteGateHolder(source: sourceSnapshot.id)
            await favWaitHolder(holder)
            favTap(hosted)
            await favWaitQueued(source: sourceSnapshot.id)
            favTap(hosted, index: staleA)
            #expect(hosted.probe.favoriteTaps == [true, false], "der lebende Tipp gilt, der alte lehnt am Tipp ab")
            await holder.finish()
            await finished(hosted)
            #expect(hosted.probe.favoriteOutcomes == [.applied], "die Runde des lebenden Tipps blieb die jüngste")
            #expect(try favRows(container) == ["a"])
            await hosted.close()
        }
    }
}

extension TitleFavoriteHostedTests {
    // MARK: - TF-H9a bis d: Hintergrund bei wartendem Tipp

    @Test func tfH9aSperreAusDerTippLaeuftBeiHintergrundZuEnde() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: false
            )
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a", "b"])
            let (hosted, container) = try favHost(ids: ["a", "b"], reader: reader, model: model)
            await ready(hosted)
            let holder = TitleFavoriteGateHolder(source: sourceSnapshot.id)
            await favWaitHolder(holder)
            favTap(hosted)
            await favWaitQueued(source: sourceSnapshot.id)
            model.appEnteredBackground()
            await holder.finish()
            await finished(hosted)
            #expect(hosted.probe.favoriteOutcomes == [.applied], "kein Sperrstand ändert sich")
            #expect(try favRows(container) == ["a"])
            await hosted.close()
        }
    }

    @Test func tfH9bBereitsGesperrtDerTippLaeuftBeiHintergrundZuEnde() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true
            )
            await model.load()
            #expect(await model.setUpPINForVersionTests("1234") == .saved)
            model.relock()
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a", "b"])
            let (hosted, container) = try favHost(ids: ["a", "b"], reader: reader, model: model)
            await ready(hosted)
            let holder = TitleFavoriteGateHolder(source: sourceSnapshot.id)
            await favWaitHolder(holder)
            favTap(hosted)
            await favWaitQueued(source: sourceSnapshot.id)
            let before = model.snapshotBox.reading.revision
            model.appEnteredBackground()
            #expect(model.snapshotBox.reading.revision == before, "schon gesperrt: der Hintergrund ändert nichts")
            await holder.finish()
            await finished(hosted)
            #expect(hosted.probe.favoriteOutcomes == [.applied])
            #expect(try favRows(container) == ["a"])
            await hosted.close()
        }
    }

    @Test func tfH9cEntsperrtWechselVorDerAnmeldungLehntAb() async throws {
        try await withDebugGate(true) {
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true
            )
            await model.load()
            #expect(await model.setUpPINForVersionTests("1234") == .saved)
            let pin = try #require(ParentalPIN("1234"))
            #expect(await model.verify(pin) == .verified)
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a", "b"])
            let (hosted, container) = try favHost(ids: ["a", "b"], reader: reader, model: model)
            await ready(hosted)
            let holder = TitleFavoriteGateHolder(source: sourceSnapshot.id)
            await favWaitHolder(holder)
            favTap(hosted)
            await favWaitQueued(source: sourceSnapshot.id)
            let before = model.snapshotBox.reading.revision
            model.appEnteredBackground()
            #expect(model.snapshotBox.reading.revision == before + 1, "offene Sitzung: der Hintergrund sperrt")
            await holder.finish()
            await finished(hosted)
            #expect(hosted.probe.favoriteOutcomes == [.rejected(.lockChanged)])
            #expect(try favRows(container).isEmpty)
            await hosted.close()
        }
    }

    @Test func tfH9dEntsperrtTippSchonAngemeldetSpeichertVorDemWechsel() async throws {
        let log = SO6Log()
        let watchdog = SO6Watchdog(label: "tfh9d", log: log)
        defer { watchdog.disarm() }
        try await withDebugGate(true) {
            let model = ParentalControlModel(
                store: InMemoryParentalControlStore(), authenticator: DetailVersionAuthenticator(), isOffered: true
            )
            await model.load()
            #expect(await model.setUpPINForVersionTests("1234") == .saved)
            let pin = try #require(ParentalPIN("1234"))
            #expect(await model.verify(pin) == .verified)
            let reader = DetailVersionDeckReader()
            favProvide(reader, ids: ["a", "b"])
            let (hosted, container) = try favHost(ids: ["a", "b"], reader: reader, model: model)
            await ready(hosted)
            let registered = SO6Flag()
            let pending = SO6Latch()
            model.snapshotBox.installTrace { step in if step == .changePending { pending.release(times: 1) } }
            let probe = FavoriteRepository.TitleFavoriteProbe(afterAccept: {
                registered.set()
                pending.wait() // der Wechsel steht an, während der Abschnitt angemeldet ist
            })
            let before = model.snapshotBox.reading.revision
            FavoriteRepository.TitleFavoriteProbe.$current.withValue(probe) { favTap(hosted) }
            await settle { registered.isSet }
            #expect(registered.isSet)
            model.appEnteredBackground() // blockiert in `store`, bis der Abschnitt abgemeldet ist
            #expect(model.snapshotBox.reading.revision == before + 1)
            await finished(hosted)
            #expect(hosted.probe.favoriteOutcomes == [.applied], "ein angemeldeter Schreibvorgang schließt ab")
            #expect(try favRows(container) == ["a"])
            await hosted.close()
        }
    }

    // MARK: - TF-HS: Bildbelege (E9)

    @Test func tfHSBildbelegeDesTitelSterns() async throws {
        try await withDebugGate(true) {
            struct Variant { let name: String; let dark: Bool; let size: DynamicTypeSize }
            let variants = [
                Variant(name: "hell", dark: false, size: .large), Variant(name: "dunkel", dark: true, size: .large),
                Variant(name: "gross", dark: false, size: .accessibility5)
            ]
            for variant in variants {
                for filled in [false, true] {
                    let reader = DetailVersionDeckReader()
                    favProvide(reader, ids: ["a", "b"])
                    let (hosted, _) = try favHost(
                        ids: ["a", "b"], reader: reader, rows: filled ? ["b"] : [], typeSize: variant.size,
                        attachScene: true, dark: variant.dark
                    )
                    await ready(hosted)
                    #expect(hosted.probe.favoriteFrames.last?.isFavorite == filled)
                    await favShot(hosted.window, name: "tfhs-\(filled ? "gefuellt" : "leer")-\(variant.name)")
                    await hosted.close()
                }
            }
        }
    }
}
#endif
