import Foundation
import SwiftData
import SwiftUI
import IPTVModels
import IPTVSync

/// **Der Lauf der Gone-Lesung, einmal für Stern-Wirt (iPhone, iPad) und Stern-Platz (Apple TV)** (B-908 P6-7b-2): Schlüssel
/// bauen, lesen, übernehmen. `begin` vor dem ersten `await`; ohne fremde Zeile, mit geschlossenem Tor, ausgeschaltetem Schalter
/// oder ohne lebende Seite liest nichts; `finish` als erste Anweisung nach dem `await` gegen einen frisch gebauten Schlüssel.
@MainActor
enum TitleFavoriteGoneRunner {
    static func key(token: DetailVersionToken, deck: TitleFavoriteDeck, rows: [FavoriteChannel]) -> TitleFavoriteGoneKey {
        TitleFavoriteGoneKey(
            token: token, deck: deck, rows: rows, userEnabled: TitleGroupingUserSetting.isEnabled(),
            writeGateGeneration: TitleGroupingReleaseGate.snapshot.generation
        )
    }

    /// Der Schlüssel von jetzt: Token und Deck von der Seite, die Zeilen frisch aus dem Speicher.
    enum Fresh {
        case key(TitleFavoriteGoneKey)
        /// Die Seite lebt nicht mehr: Der Lauf ist überholt.
        case pageGone
        /// Die Zeilen sind nicht lesbar: nur der eigene Stand (`finishUnreadable`).
        case unreadable
    }

    static func freshKey(now: TitleFavoriteNow?, context: ModelContext, probe: (any TitleFavoriteObserving)? = nil) -> Fresh {
        guard let now else { return .pageGone }
        #if DEBUG
        if probe?.goneFreshFetchFails == true { return .unreadable }
        #endif
        let sourceID = now.deck.sourceID
        let kindRaw = now.deck.kind.rawValue
        let descriptor = FetchDescriptor<FavoriteChannel>(
            predicate: #Predicate { $0.sourceID == sourceID && $0.kindRawValue == kindRaw }
        )
        guard let fresh = try? context.fetch(descriptor) else { return .unreadable }
        return .key(key(token: now.token, deck: now.deck, rows: fresh))
    }

    // swiftlint:disable:next function_parameter_count
    static func load(
        _ key: TitleFavoriteGoneKey, deck: TitleFavoriteDeck, now: @MainActor () -> TitleFavoriteNow?,
        readGone: TitleFavoriteGoneReader, context: ModelContext, hold: Binding<TitleFavoriteGoneHold>,
        probe: (any TitleFavoriteObserving)?
    ) async {
        let run = hold.wrappedValue.begin(key)
        guard !key.foreign.isEmpty, key.userEnabled, TitleGroupingReadGate.snapshot.isOpen, let current = now() else {
            #if DEBUG
            probe?.noteGoneRun(.skipped)
            #endif
            return
        }
        #if DEBUG
        await probe?.goneGate.pass()
        defer { probe?.goneGate.ack() }
        #endif
        let result: TitleFavoriteGone?
        do {
            result = try await readGone(context.container, deck, current.lockBox.reading.snapshot, key.userEnabled)
        } catch {
            result = nil
        }
        let outcome: TitleFavoriteGoneRunResult
        switch freshKey(now: now(), context: context, probe: probe) {
        case .key(let fresh):
            outcome = hold.wrappedValue.finish(run: run, now: fresh, result: result, isCancelled: Task.isCancelled || !RestartingTaskRun.isCurrentRun)
        case .pageGone:
            outcome = hold.wrappedValue.finish(run: run, now: nil, result: result, isCancelled: Task.isCancelled || !RestartingTaskRun.isCurrentRun)
        case .unreadable:
            outcome = hold.wrappedValue.finishUnreadable(run: run, isCancelled: Task.isCancelled || !RestartingTaskRun.isCurrentRun)
        }
        #if DEBUG
        probe?.noteGoneRun(outcome)
        #endif
    }
}
