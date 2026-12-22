import Foundation
import IPTVModels
import IPTVSync

// B-908 G2 (Plan §30.r.5, Übernahmevertrag): EINE Stelle, an der eine Fläche die Antwort der Gruppenlesung (`titleFavoriteGroup`)
// übernimmt. Eine Antwort wirkt nur, solange der Lauf, der sie bestellt hat, der aktuelle ist, und nur unter der Sperr-Epoche, unter
// der er begann. Die Fläche baut kein eigenes Gültigkeitstupel und keine eigene Verwerfungsfunktion für Gone-Werte.

/// **Die Basis einer Gone-Lesung** (30.r.5): Auslöser, Erfassung und Anzeige-Basis als EIN Wert. Quelle und Art gehören dazu, ebenso das
/// Schreib-Tor mit Generation (`isOpen` **und** `generation`; vorher verglich der Tab nur `isOpen`).
struct TitleFavoriteBasis: Equatable {
    let sourceID: UUID
    let kind: ChannelKind
    /// `nil` ohne Betriebsart (Lese-Tor zu oder Nutzerschalter aus, `TitleListCapture`).
    let trigger: TitleListTrigger?
    let writeGate: TitleGroupingReleaseGate.Snapshot

    /// Die Betriebsart der Sterne, einmal abgeleitet: ohne Auslöser die Basis ohne Bündelung, sonst Lese-Tor und Schalter des Auslösers
    /// samt Schreib-Tor.
    var star: TitleStarMode {
        guard let trigger else { return .base(writeGate) }
        return TitleStarMode(mode: trigger.mode, writeGate: writeGate)
    }

    /// Die Basis von jetzt, **synchron** gelesen. `nil` für Live und ohne aktive Quelle (dort gibt es nichts zu lesen).
    @MainActor
    static func current(
        sourceID: UUID?, kind: ChannelKind, parentalControl: ParentalControlModel,
        gate: () -> TitleGroupingReleaseGate.Snapshot
    ) -> TitleFavoriteBasis? {
        guard kind != .live, let sourceID else { return nil }
        return TitleFavoriteBasis(
            sourceID: sourceID, kind: kind,
            trigger: TitleListTrigger.current(sourceID: sourceID, parentalControl: parentalControl, repair: .shared),
            writeGate: gate()
        )
    }
}

/// **Ein Lauf:** Basis plus das Flächenspezifische (`extra`: Favoriten-Signatur, Ausblendungs-Tick, Ladezähler …) und die Sperr-Epoche
/// als **eigene** Schutzbedingung. Die Epoche steht nie im Schlüssel: Unter einer Sperre zählt `permitsData`, nicht der Vergleich.
struct TitleFavoriteRun<Extra: Equatable>: Equatable {
    let basis: TitleFavoriteBasis
    let extra: Extra
    let lockEpoch: ContentLockEpoch

    /// Basis und `extra`, ohne Epoche.
    struct Key: Equatable {
        let basis: TitleFavoriteBasis
        let extra: Extra
    }

    var key: Key { Key(basis: basis, extra: extra) }
}

/// **Angezeigter Wert, Schlüssel und Sperr-Epoche als EIN Zustand.** Lesbar nur, wenn beide Bedingungen gelten.
struct TitleFavoriteHeld<Key: Equatable, Value> {
    let key: Key
    let builtFor: ContentLockEpoch
    let value: Value

    /// Der Wert, solange er unter `lockEpoch` gezeigt werden darf (Jugendschutz **zuerst**, eigenständig) und der Schlüssel der von jetzt ist.
    func value(under now: Key, lockEpoch: ContentLockEpoch) -> Value? {
        guard lockEpoch.permitsData(builtFor: builtFor) else { return nil }
        return key == now ? value : nil
    }
}

/// **Eine Wiederholung je fachlichem Auftrag**: Weicht die Marke ab, darf der aktuelle Lauf **einmal** neu laufen. Der fachliche
/// Schlüssel enthält den Ladezähler nicht; ein Zähler setzt die Grenze also nicht zurück. **Jeder fachliche Wechsel setzt sie zurück**
/// (`observe`): Ein anderer Auftrag, den ein aktueller Lauf übernommen hat, auch ohne Wiederholung und auch bei passender Marke, macht
/// die Rückkehr zum früheren Auftrag wieder wiederholbar. Ein ersetzter oder abgebrochener Lauf beobachtet nichts (`settle` ruft
/// `observe` erst nach den Schutzprüfungen), und das Verlassen der Betriebsart setzt den Zustand an der Fläche zurück.
struct TitleFavoriteRetry<FachKey: Equatable> {
    private var current: FachKey?
    private var used = false

    init() {}

    /// Der fachliche Auftrag eines **aktuellen** Laufs: ein neuer Wert setzt die Wiederholung zurück.
    mutating func observe(_ fach: FachKey) {
        guard current != fach else { return }
        current = fach
        used = false
    }

    /// `true` genau einmal je fachlichem Auftrag, bis ein anderer beobachtet wurde.
    mutating func allow(_ fach: FachKey) -> Bool {
        observe(fach)
        if used { return false }
        used = true
        return true
    }
}

/// **Die Übernahme der Gruppenlesung.** Die Reihenfolge ist fest und für Erfolg und Fehler dieselbe, jede Größe synchron frisch gelesen.
@MainActor
enum TitleFavoriteSettle {
    enum Discard: Equatable, Sendable {
        /// Abbruch (auch ein `CancellationError` der Lesung): setzt nichts, keinen Nachfolger.
        case cancelled
        /// Die Sperr-Epoche lässt die Daten nicht mehr zu: Die Fläche leert ihren Gone-Anteil; der Nachfolger kommt aus dem Sperr-Weg.
        case lock
        /// Der Lauf wurde ersetzt (anderer Schlüssel): wirkungslos, auch ein später Fehler.
        case replaced
        /// Auch die Basislesung scheiterte: kein Nachfolger aus dem Ladezähler.
        case baseFailed
    }

    enum Outcome<Value> {
        /// Übernehmen (gebündelt, ungebündelt gültig oder mit Gruppenfehler).
        case adopt(Value)
        /// Einmal die sperrbewusste Basislesung (`star = .base`), dann `settleBase`.
        case needsBase
        /// Der aktuelle Lauf, Marke weicht ab, Wiederholung erlaubt: Ladezähler +1.
        case retry
        /// Nichts setzen.
        case discard(Discard)
    }

    /// Die Größen von jetzt, bei jedem Aufruf frisch.
    struct Now<Key> {
        let key: () -> Key
        let lockEpoch: () -> ContentLockEpoch
        /// Die Ausblendungsmarke von jetzt; `nil` bei Abruffehler (nie „leere Menge“).
        let mark: () -> Set<HiddenGroupKey>?
    }

    // swiftlint:disable function_parameter_count
    /// 1. Abbruch. 2. Jugendschutz (`permitsData`, eigenständig). 3. Zugehörigkeit zum aktuellen Auftrag (Schlüssel). 4. Fehler:
    /// `CancellationError` → Abbruch, sonst `.needsBase`. 5. Ungebündelt (`stand == nil`) → übernehmen. 6. Marke: unlesbar →
    /// `.needsBase`, abweichend → einmal `.retry`, dann `.needsBase`. 7. Sonst übernehmen (auch bei `gone == .failed`: das ist der gültige
    /// eigene Stand, E46). Die sieben Größen sind der Vertrag (Plan §30.r.5); ein Bündel würde sie nur verstecken.
    static func settle<Key: Equatable, Fach: Equatable, Value>(
        _ result: Result<TitleFavoriteGroupReading, any Error>, runKey: Key, runEpoch: ContentLockEpoch, fach: Fach,
        now: Now<Key>, retry: inout TitleFavoriteRetry<Fach>, map: (TitleFavoriteGroupReading) -> Value
    ) -> Outcome<Value> {
        if let discard = gates(runKey: runKey, runEpoch: runEpoch, now: now) { return .discard(discard) }
        retry.observe(fach)
        let reading: TitleFavoriteGroupReading
        switch result {
        case .failure(let error):
            return error is CancellationError ? .discard(.cancelled) : .needsBase
        case .success(let value):
            reading = value
        }
        guard let stand = reading.stand else { return .adopt(map(reading)) }
        guard let fresh = now.mark() else { return .needsBase }
        if fresh == stand.hiddenMark { return .adopt(map(reading)) }
        return retry.allow(fach) ? .retry : .needsBase
    }

    // swiftlint:enable function_parameter_count

    /// Nach dem zweiten `await` erneut Abbruch, Sperre und Schlüssel. Ein zweiter Lesefehler ist `.baseFailed`; es gibt nur `.adopt` oder
    /// `.discard`.
    static func settleBase<Key: Equatable, Value>(
        _ result: Result<TitleFavoriteGroupReading, any Error>, runKey: Key, runEpoch: ContentLockEpoch,
        now: Now<Key>, map: (TitleFavoriteGroupReading) -> Value
    ) -> Outcome<Value> {
        if let discard = gates(runKey: runKey, runEpoch: runEpoch, now: now) { return .discard(discard) }
        switch result {
        case .failure(let error): return .discard(error is CancellationError ? .cancelled : .baseFailed)
        case .success(let reading): return .adopt(map(reading))
        }
    }

    /// Die drei ersten Schritte, für Erfolg und Fehler dieselben. Ein Lauf, den eine neuere Kennung seines `restartingTask` überholt hat, gilt
    /// als abgebrochen, auch wenn SwiftUI ihm den Abbruch noch nicht zugestellt hat (B-985); außerhalb eines solchen Laufs zählt nur der Abbruch.
    private static func gates<Key: Equatable>(runKey: Key, runEpoch: ContentLockEpoch, now: Now<Key>) -> Discard? {
        if Task.isCancelled || !RestartingTaskRun.isCurrentRun { return .cancelled }
        if !now.lockEpoch().permitsData(builtFor: runEpoch) { return .lock }
        if now.key() != runKey { return .replaced }
        return nil
    }
}

extension TitleFavoriteSettle.Outcome: Equatable where Value: Equatable {}
extension TitleFavoriteSettle.Outcome: Sendable where Value: Sendable {}
