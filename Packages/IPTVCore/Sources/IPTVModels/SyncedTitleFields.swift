import Foundation

/// **Der Build-Schalter der Funktion** (Plan 12, §21.2): seit der Freischaltung (P7-5b, nach G3a in Development) offen;
/// die Schreibwege des Trichters (`SyncedTitleFields`) und, über `isOpenWithoutDebug`, das Lese-Tor folgen ihm. Das
/// Nachstempeln alter Zeilen hat ein eigenes Tor (`TitleStampingReleaseGate`, seit P7-6 offen).
/// Verschoben aus `IPTVSync`, damit der Trichter (`SyncedTitleFields`) ihn als erste Zeile fragen kann.
///
/// Die Einstellung des Nutzers (P7) ist ein eigener, zweiter Schalter.
///
/// Rangfolge: `testOverride` ?? Debug-Schreib-Öffner ?? `buildIsOpen`. Das Debug-Glied gibt es nur in Debug-Builds
/// mit nachgewiesener CloudKit-Umgebung Development (P5c, `TitleGroupingReleaseGate+Debug.swift`); im Release-Build
/// ist es nicht übersetzt. Der Lese-Öffner (`TitleGroupingReadGate`) öffnet das Schreiben nie (K9), und der Schreib-Öffner öffnet das Lesen nicht (E2).
public enum TitleGroupingReleaseGate {
    /// Der Build-Wert. Seit P7-5b `true`. **Rückweg:** kleiner PR auf `false` samt umgestelltem Wächter-Test und neu ausgeliefertem Build (Abfolge in der Rollout-Liste) blendet die Funktion wieder aus; bereits
    /// geschriebene Kennungen bleiben in iCloud (Stempel sind nicht rückholbar). Wächter-Test: `TitleGroupingWriteGateTests`
    /// (`dasBuildGateIstOffen`) und die Rollout-Liste zu B-908.
    public static let buildIsOpen = true

    /// Testnaht (Muster `ActivityQuiesce.current`): Nur Tests binden sie mit
    /// `TitleGroupingReleaseGate.$testOverride.withValue(true) { … }`. Produktionscode setzt sie nie
    /// (Quelltext-Test `TitleGroupingWriteGateTests`).
    @TaskLocal public static var testOverride: Bool?

    /// Das Tor und seine **Generation aus einer Lesung** (P5c): Ein Auftrag hält die Generation seiner
    /// Entstehung fest und lässt sie an der Schreibstelle gegen die von jetzt prüfen. Im Release-Build konstant 0.
    public struct Snapshot: Sendable, Equatable {
        public let isOpen: Bool
        public let generation: Int
    }

    public static var snapshot: Snapshot {
        if let testOverride { return Snapshot(isOpen: testOverride, generation: debugGeneration) }
        #if DEBUG
        let debug = debugWriteSnapshot
        return Snapshot(isOpen: debug.value ?? buildIsOpen, generation: debug.generation)
        #else
        return Snapshot(isOpen: buildIsOpen, generation: 0)
        #endif
    }

    public static var isOpen: Bool { snapshot.isOpen }

    /// Zählt jede Änderung des Debug-Schreib-Öffners; im Release-Build konstant 0.
    public static var generation: Int { debugGeneration }

    /// Das Tor **ohne** den Debug-Öffner (`testOverride ?? buildIsOpen`): der Boden des Lese-Tors, das den
    /// Schreib-Öffner nicht liest (Nutzerentscheid E2).
    public static var isOpenWithoutDebug: Bool { testOverride ?? buildIsOpen }

    private static var debugGeneration: Int {
        #if DEBUG
        debugWriteGeneration
        #else
        0
        #endif
    }
}

/// **Der einzige Schreiber der fünf titelbezogenen Sync-Felder** (B-908 P3, Plan §21.2, K1):
/// `WatchProgress.titleKey/seasonNumber/episodeNumber/parentSeriesStreamID` und
/// `FavoriteChannel.titleKey`.
///
/// Drei Lagen halten das Versprechen „kein Sync-Feld ohne offenes Tor“ (bis P7-5b war das Build-Tor zu, seither entscheidet es der Build-Wert):
/// 1. **Typ:** Die Setter der Felder sind `internal(set)`; außerhalb von `IPTVModels` gibt es keinen
///    Schreibzugriff und die Initialisierer tragen keine Titel-Parameter.
/// 2. **Gate:** Jede Funktion fragt als **erste Zeile** `TitleGroupingReleaseGate`.
/// 3. **Füllt nur Leeres (K1):** Ein gesetzter Wert bleibt unverändert; leere Eingaben schreiben nichts.
///
/// In P3 hat der Trichter keinen Produktionsaufrufer.
public enum SyncedTitleFields {
    /// Füllt die leeren Titel-Felder eines Fortschritts. Rückgabe: ob sich etwas geändert hat.
    @discardableResult
    public static func fill(
        _ row: WatchProgress, titleKey: String? = nil, seasonNumber: Int? = nil,
        episodeNumber: Int? = nil, parentSeriesStreamID: String? = nil
    ) -> Bool {
        guard TitleGroupingReleaseGate.isOpen else { return false }
        var changed = false
        if isEmpty(row.titleKey), let titleKey, !titleKey.isEmpty {
            row.titleKey = titleKey
            changed = true
        }
        if row.seasonNumber == nil, let seasonNumber {
            row.seasonNumber = seasonNumber
            changed = true
        }
        if row.episodeNumber == nil, let episodeNumber {
            row.episodeNumber = episodeNumber
            changed = true
        }
        if isEmpty(row.parentSeriesStreamID), let parentSeriesStreamID, !parentSeriesStreamID.isEmpty {
            row.parentSeriesStreamID = parentSeriesStreamID
            changed = true
        }
        return changed
    }

    /// Füllt die leere Kennung eines Favoriten. Rückgabe: ob sich etwas geändert hat.
    @discardableResult
    public static func fill(_ row: FavoriteChannel, titleKey: String?) -> Bool {
        guard TitleGroupingReleaseGate.isOpen else { return false }
        guard isEmpty(row.titleKey), let titleKey, !titleKey.isEmpty else { return false }
        row.titleKey = titleKey
        return true
    }

    private static func isEmpty(_ value: String?) -> Bool { value?.isEmpty ?? true }
}
