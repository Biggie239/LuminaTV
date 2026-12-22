import Foundation
import OSLog
import IPTVMetadata
import IPTVModels
import IPTVSync
import IPTVTopShelf

// B-908 P6-5-2b (Plan §30.b F 3, §30.e R9): Der Ablauf eines Bühnenlaufs, **ohne tvOS prüfbar**. Wie die Abbildung bewusst
// NICHT `#if os(tvOS)`; nur das Schreiben der Datei und der Anstoß an `TVServices` bleiben im Publisher.

extension TopShelfStageMapping {
    /// Die Hände eines Laufs: alles, was wartet oder sich während des Laufs ändern kann. Produktiv sind es der Bildspeicher, die
    /// Erfassung und die Ausblendungsmarke **von jetzt** (synchron frisch gelesen), der Sperrstand der Bühne und der Nachweis;
    /// in Tests stehen hier Haken, die zwischen den Schritten eingreifen.
    struct Hands {
        /// Besorgt die Bilder der Anfragen (Wartepunkt).
        var ensureImages: ([ImageRequest]) async -> [TopShelfDeepLink: TopShelfImageFile]
        /// Die Erfassung von jetzt; `nil` heißt „keine Betriebsart“ (nur für Aufträge ohne Erfassung gelesen).
        var captureNow: @MainActor () -> TitleListCapture?
        /// Die Ausblendungsmarke von jetzt; `nil` heißt Lesefehler.
        var markNow: @MainActor () -> Set<HiddenGroupKey>?
        /// Der Sperrstand der Bühne von jetzt.
        var locksNow: @MainActor () -> ContentLockSnapshot
        /// Der unveränderte Nachweis (`proven`).
        var prove: LockProof
        /// Ob der Lauf überholt wurde: Abbruch der Aufgabe oder eine neuere Kennung des `restartingTask`, aus dem der Auftrag
        /// kommt (B-984). Die Marke ist nötig, weil SwiftUI den Abbruch erst später zustellen kann; die Warteschlange reicht sie
        /// über ihren erbenden `Task` durch. Steht an beiden Prüfstellen von `settle`, also auch direkt vor Schreiben und Leeren.
        var isCancelled: @MainActor () -> Bool = { Task.isCancelled || !RestartingTaskRun.isCurrentRun }
    }

    /// **Der Lauf:** Auftrag (nach dem Rückfall bei nicht lesbarer Marke) → Bilder → Abbruch → Datei → `mayWrite` → der
    /// **unveränderte Nachweis** `proven` → Abbruch → erneut `mayWrite`. Jedes `await` ist von Prüfungen umgeben, die
    /// **synchron frisch** lesen: Wird zwischen Auftrag und Schreiben wieder gesperrt, ändert sich der Auslöser oder die
    /// Ausblendungsmarke, schreibt dieser Lauf nichts (`.skip`; die alte Bühne bleibt, der nächste Reihenbau veröffentlicht neu).
    /// Ohne Betriebsart (Auftrag ohne Erfassung) gilt wörtlich der heutige Ablauf: weder Marke noch Erfassung werden gelesen.
    ///
    /// **Asymmetrie der Marke:** Nur am **Anfang** führt eine nicht lesbare Marke zum Rückfall (ungebündelte Basis). Wird sie erst
    /// **mitten im Lauf** unlesbar (nach den Bildern oder dem Nachweis), ist `mayWrite` falsch und der Lauf schreibt nichts
    /// (`.skip`); ein Lesefehler ändert keinen Auslöser, also folgt kein eigener Nachfolger, die alte, gültig nachgewiesene Bühne
    /// bleibt bis zum nächsten Reihenbau. **Zeitstempel:** `now` stammt vom Aufruf (vor den Bildern), nicht von nach den Bildern.
    @MainActor
    static func settle(
        order: Order, policy: EnrichmentPolicy, now: Date, hands: Hands
    ) async -> LockOutcome {
        let signpost = TopShelfSettleSignpost.begin()
        defer { TopShelfSettleSignpost.end(signpost) }
        // Nicht lesbare Marke: „nur der eigene Stand“, ungebündelt (Nutzerentscheid), Sperre und Auslöser werden weiter geprüft.
        // Ohne Betriebsart (keine Erfassung) wird nichts frisch gelesen: keine Marke, keine Erfassung.
        let effective = order.capture == nil ? order : effective(order: order, markNow: hands.markNow())
        func stillValid() -> Bool {
            guard !hands.isCancelled() else { return false }
            guard effective.capture != nil else { return true }
            return mayWrite(order: effective, captureNow: hands.captureNow(), markNow: hands.markNow())
        }
        let requests = imageRequests(
            continueCards: effective.continueCards, discoverCards: effective.discoverCards, policy: policy,
            titleIdentity: effective.identities
        )
        let images = await hands.ensureImages(requests)
        guard stillValid() else { return .skip }
        let file = file(
            continueCards: effective.continueCards, discoverCards: effective.discoverCards, generatedAt: now, policy: policy,
            imageFile: { card in deepLink(for: card.target).flatMap { images[$0] } }
        )
        let outcome = await proven(file, locks: hands.locksNow(), prove: hands.prove)
        // Der Nachweis ist ein Wartepunkt: Ein überholter Lauf oder ein inzwischen anderer Stand schreibt nichts.
        guard stillValid() else { return .skip }
        return outcome
    }
}

/// Messpunkt „Ablauf der Top-Shelf-Bühne“ (`TopShelfSettle`): ein fester Name, keine Inhalte (Plan §30.o).
enum TopShelfSettleSignpost {
    private static let signposter = OSSignposter(subsystem: "de.lokalwerk.iptv", category: "TopShelfTitles")

    static func begin() -> OSSignpostIntervalState {
        signposter.beginInterval("TopShelfSettle", id: signposter.makeSignpostID())
    }

    static func end(_ state: OSSignpostIntervalState) { signposter.endInterval("TopShelfSettle", state) }
}
