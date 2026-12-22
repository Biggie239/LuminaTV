import Foundation
import IPTVModels

/// Testbare UserDefaults-Persistenz der Entdecken-**Liste** (B-786 Teil 1).
///
/// **Warum ein zweiter Schlüssel statt einer Formatänderung am alten.** Der alte Einzelwert
/// (`discoverGroupSelection.<quelle>.<art>`) bleibt unangetastet liegen. Das kostet ein paar
/// Bytes und kauft dafür zwei Dinge: Ein App-Stand ohne Listen-Unterstützung findet seinen Wert
/// unverändert vor, und eine gelesene Alt-Wahl geht nie verloren, weil sie nie umgeschrieben
/// werden muss. Bewusst **kein** Aufräumen des Alt-Schlüssels „bei Gelegenheit" — das wäre eine
/// Löschung ohne Auftrag, und niemand vermisst den Platz.
///
/// **Die Revision bleibt geteilt.** Es gibt weiterhin nur `discoverGroupSelectionRevision`, also
/// bleibt die vorhandene `@AppStorage`-Reaktivität der Startseite und der Einstellungen ohne
/// Änderung wirksam. Ein eigener Zähler hätte nur bedeutet, dass jede Oberfläche künftig zwei
/// beobachten muss.
public enum DiscoverGroupSelectionListPersistence {
    /// Bewusst derselbe Zähler wie beim Einzelwert (Begründung oben).
    public static let revisionKey = DiscoverGroupSelectionPersistence.revisionKey

    /// Versionierte Speicherform. Die Version steht drin, damit ein fremdes Format erkennbar ist,
    /// statt sich als leere Liste zu tarnen.
    ///
    /// **Akzeptiert wird ausschließlich `currentVersion`** — jede andere Zahl gilt als nicht
    /// lesbar und fällt auf den Alt-Wert beziehungsweise `.unset` zurück. Ein `<=`-Vergleich wäre
    /// ein Versprechen, das dieser Typ nicht hält: Es gibt keinen
    /// Decoder für ältere Fassungen, also würde eine `version: 0` stillschweigend als heutiges
    /// Format gelesen. Kommt einmal wirklich ein Vorgängerformat dazu, verzweigt hier ein Decoder
    /// je Version — mit eigener Semantik und eigenen Tests, nicht über eine Ungleichung.
    private struct Envelope: Codable {
        static let currentVersion = 1
        let version: Int
        let entries: [String?]
    }

    /// Die wirksame gespeicherte Liste.
    ///
    /// **Read-through:** Fehlt der neue Schlüssel, wird der alte Einzelwert gelesen und als
    /// Einer-Liste geliefert. Damit sieht eine bestehende Wahl nach dem Update genau so aus wie
    /// vorher — es gibt keinen Migrationslauf, der schiefgehen oder ausbleiben könnte.
    public static func storedList(
        sourceID: UUID,
        kind: ChannelKind,
        defaults: UserDefaults = .standard
    ) -> DiscoverGroupSelectionListState {
        let key = DiscoverGroupSelectionListStorageKey(sourceID: sourceID, kind: kind).rawValue
        if let data = defaults.data(forKey: key),
            let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
            envelope.version == Envelope.currentVersion {
            return .selected(groupTitles: envelope.entries)
        }
        // Kein (lesbarer) neuer Stand — der alte Einzelwert gilt weiter.
        switch DiscoverGroupSelectionPersistence.stored(
            sourceID: sourceID, kind: kind, defaults: defaults
        ) {
        case .unset:
            return .unset
        case let .selected(groupTitle):
            return .selected(groupTitles: [groupTitle])
        }
    }

    /// Der erste Eintrag der wirksamen Liste, in der Einzelwert-Form.
    ///
    /// Das ist die Brücke für alles, was weiterhin genau eine Kategorie braucht — allen voran der
    /// Follow-Default der Start-Bühne („Wie die erste Filme-Reihe", Nutzerentscheid 2026-09-05).
    ///
    /// **Eine bewusst leere Liste ergibt `.unset`, nicht „nichts gewählt mit Sperre".** Sonst
    /// hinge die Bühne an einer Kategorie, die es nicht gibt; so fällt sie stattdessen auf die
    /// größte Gruppe zurück, ohne diesen Fallback festzuschreiben — genau die Regel, die
    /// `HeroGroupSelectionPersistence.shouldRepairStaleSelection` schützt.
    public static func firstSelection(
        sourceID: UUID,
        kind: ChannelKind,
        defaults: UserDefaults = .standard
    ) -> DiscoverGroupSelectionState {
        switch storedList(sourceID: sourceID, kind: kind, defaults: defaults) {
        case .unset:
            return .unset
        case let .selected(groupTitles):
            guard let first = groupTitles.first else { return .unset }
            return .selected(groupTitle: first)
        }
    }

    /// Schreibt die Liste. Gibt `true` zurück, wenn sich der gespeicherte Stand geändert hat.
    ///
    /// Die Eingabe wird kanonisiert, bevor irgendetwas geschrieben wird: Dubletten fallen weg
    /// (Reihenfolge bleibt beim ersten Vorkommen), dann greift der Deckel. Das passiert **hier**
    /// und nicht erst beim Lesen, damit ein von Hand oder aus einem alten Stand eingespielter
    /// Überhang nicht dauerhaft im Speicher sitzen bleibt.
    ///
    /// Eine leere Liste ist ein gültiger, ausdrücklich gespeicherter Wert — „ich will hier keine
    /// Reihe". Sie ist nicht dasselbe wie ein fehlender Schlüssel.
    @discardableResult
    public static func setList(
        groupTitles: [String?],
        sourceID: UUID,
        kind: ChannelKind,
        limit: Int = DiscoverRailLimit.perKind,
        defaults: UserDefaults = .standard
    ) -> Bool {
        let canonical = canonicalized(groupTitles, limit: limit)
        let updated = DiscoverGroupSelectionListState.selected(groupTitles: canonical)
        guard storedList(sourceID: sourceID, kind: kind, defaults: defaults) != updated,
            let data = try? JSONEncoder().encode(
                Envelope(version: Envelope.currentVersion, entries: canonical)
            )
        else {
            return false
        }

        let key = DiscoverGroupSelectionListStorageKey(sourceID: sourceID, kind: kind).rawValue
        guard ResetGate.refuse() == nil else { return false }
        defaults.set(data, forKey: key)
        defaults.set(defaults.integer(forKey: revisionKey) &+ 1, forKey: revisionKey)
        return true
    }

    /// Dubletten raus (erstes Vorkommen gewinnt), danach auf den Deckel kürzen.
    /// `nil` ist dabei ein regulärer Wert — der „Ohne Gruppe"-Bucket, nicht „kein Eintrag".
    public static func canonicalized(_ groupTitles: [String?], limit: Int) -> [String?] {
        var seen: Set<String?> = []
        var result: [String?] = []
        for groupTitle in groupTitles {
            guard result.count < limit else { break }
            guard seen.insert(groupTitle).inserted else { continue }
            result.append(groupTitle)
        }
        return result
    }
}
