import Foundation
import SwiftData
import IPTVMetadata
import IPTVModels
import IPTVSync

// B-908 P6-2 (Plan §30.b A, Grundsatz 3, 6 und 7): die Erfassung der Titel-Listen. Eine Fläche, die über ein `await`
// hinweg einen fremden Wert wirken lässt (Treffer der Suche), hält zwei Dinge fest: den **Auslöser** für den
// Aufgabenschlüssel und die **Erfassung** für die Wirkstelle. Die Wirkstelle liest die Erfassung synchron frisch und
// vergleicht — nie aus einem Stand vor dem Warten.

/// **Der Auslöser einer bündelnden Fläche** (O10): Betriebsart samt Tor-Generation, Sperrzähler, Katalogzähler und
/// Katalog-Generation. Steht im Aufgabenschlüssel; ein anderer Wert startet den Lauf neu.
///
/// **Auslöser = Erfassung.** Jede Größe, deren Änderung einen Lauf an der Wirkstelle verwirft (`TitleListCapture`), muss
/// auch einen neuen Lauf auslösen; sonst bleibt der verworfene Lauf ohne Nachfolger (Ladekreis, ungebündelte Übersicht,
/// alte Treffer). Deshalb stehen hier **dieselben** Bestandteile wie in der Erfassung; ein neuer Bestandteil der
/// Erfassung gehört zugleich hierher (Test `theTriggerCarriesEveryComponentOfTheCapture`).
///
/// **`nil` ohne Betriebsart.** Tor zu oder Schalter aus heißt „der heutige Weg“: Der Schlüssel ändert sich dann bei
/// keinem Katalogwechsel, und es entsteht kein zusätzlicher Lauf. Der Katalogzähler ohne Sperrbedingung ist nötig, weil
/// die Lese-Epoche ohne greifende Sperre einen Katalogwechsel nicht erkennt (Plan F-32).
struct TitleListTrigger: Equatable {
    let mode: TitleListMode
    /// `ParentalControlModel.revision` (beobachtbar): steigt bei jeder Änderung von Sitzung und Liste, auch bei einem
    /// falschen PIN-Versuch. Die Erfassung vergleicht ihn; ein verworfener Lauf braucht deshalb einen Nachfolger.
    let lockRevision: Int
    /// `ParentalControlModel.catalogEpoch` (beobachtbar): jeder Katalog-Commit, auch ohne Sperre.
    let catalogEpoch: Int
    /// `DetailCatalogGeneration` der Quelle. Wird zusammen mit dem Katalogzähler erhöht (`noteCatalogStageCommitted`);
    /// sie ist nicht beobachtbar und wird deshalb nur zusammen mit `catalogEpoch` gelesen.
    let catalogGeneration: Int
    /// `TitleKeyRehealStand` der Quelle (beobachtbar) — **nur für die Favoriten-Flächen** (`repair:`); alle anderen Leser bleiben bei 0.
    /// Der Abschluss der Titelkennungs-Reparatur weckt so nur Flächen, deren Anzeige er ändert (B-908).
    let healStand: Int

    init(mode: TitleListMode, lockRevision: Int, catalogEpoch: Int, catalogGeneration: Int, healStand: Int = 0) {
        self.mode = mode
        self.lockRevision = lockRevision
        self.catalogEpoch = catalogEpoch
        self.catalogGeneration = catalogGeneration
        self.healStand = healStand
    }

    /// `repair`: der Reparaturstand, den die Favoriten-Flächen in ihren Auslöser aufnehmen (`.shared`); `nil` für alle anderen Leser.
    @MainActor
    static func current(
        sourceID: UUID?, parentalControl: ParentalControlModel, mode: TitleListMode = .current,
        repair: TitleKeyRehealStand? = nil
    ) -> TitleListTrigger? {
        guard mode.isGrouping else { return nil }
        return TitleListTrigger(
            mode: mode, lockRevision: parentalControl.revision, catalogEpoch: parentalControl.catalogEpoch,
            catalogGeneration: sourceID.map { DetailCatalogGeneration.shared.current(for: $0) } ?? 0,
            healStand: repair?.stand(for: sourceID) ?? 0
        )
    }
}

/// **Die Erfassung einer Wirkstelle:** Betriebsart (samt Tor-Generation), Sperrzähler und Katalogzähler. Der Sperrzähler
/// (`revision`) steigt bei **jeder** Änderung von Sitzung und Liste und erkennt damit auch die Rückkehr A→B→A, die ein
/// Wertvergleich des Sperrstandes übersähe.
struct TitleListCapture: Equatable {
    let mode: TitleListMode
    let lockRevision: Int
    let catalogEpoch: Int
    let catalogGeneration: Int
    /// Wie im Auslöser: nur die Favoriten-Flächen tragen den Reparaturstand (`repair:`), sonst 0.
    let healStand: Int

    init(mode: TitleListMode, lockRevision: Int, catalogEpoch: Int, catalogGeneration: Int, healStand: Int = 0) {
        self.mode = mode
        self.lockRevision = lockRevision
        self.catalogEpoch = catalogEpoch
        self.catalogGeneration = catalogGeneration
        self.healStand = healStand
    }

    /// Die Erfassung von jetzt, **synchron** aus den Quellen der Zähler gelesen.
    @MainActor
    static func fresh(
        sourceID: UUID?, parentalControl: ParentalControlModel, mode: TitleListMode = .current,
        repair: TitleKeyRehealStand? = nil
    ) -> TitleListCapture {
        TitleListCapture(
            mode: mode, lockRevision: parentalControl.revision, catalogEpoch: parentalControl.catalogEpoch,
            catalogGeneration: sourceID.map { DetailCatalogGeneration.shared.current(for: $0) } ?? 0,
            healStand: repair?.stand(for: sourceID) ?? 0
        )
    }
}

extension TitleListHiddenMark {
    /// **Die Ausblendungsmarke von jetzt**, aus dem gespeicherten Stand des Hauptkontexts und **über denselben
    /// Schlüsselbauer** wie die Marke des Suchlaufs (`TitleListHiddenMark.read`). `nil` heißt Abruffehler und ist nie
    /// „leere Menge“: Eine leere Marke würde jeden Lauf bestätigen, dessen Marke zufällig leer ist.
    @MainActor
    static func fresh(
        sourceID: UUID, in context: ModelContext,
        read: (ModelContext, Set<UUID>) throws -> Set<HiddenGroupKey> = { try TitleListHiddenMark.read(in: $0, sourceIDs: $1) }
    ) -> Set<HiddenGroupKey>? {
        try? read(context, [sourceID])
    }
}
