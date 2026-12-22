import Observation
import SwiftData
import SwiftUI
import IPTVModels
import IPTVSync

/// **Die Marke der ausgeblendeten Serien-Gruppen einer Quelle, live gehalten** (B-908 P5d-3b, Plan §29.30 N3/N4): Die Hülle
/// der M3U-Serienseite besitzt genau eine Zelle; ein Task oder eine festgehaltene Antwort liest sie über die Closure
/// `hiddenGroupsNow` **live**, nie aus einem Wert der Seitenstruktur. Die Menge nutzt dieselbe Schlüsselart wie der
/// Deck-Leser (`HiddenGroupKey`), damit auch „Ohne Gruppe“ (`groupTitle == nil`) als eigener Eintrag zählt.
///
/// `@Observable`: Ändert die Beobachtung die Menge, zeichnet sich die Seite, die sie beim Bilden ihres Stempels liest, von
/// selbst neu — ohne künstliches Neuzeichnen.
@MainActor
@Observable
final class M3UHiddenGroupsCell {
    private(set) var keys: Set<HiddenGroupKey> = []
    /// **Die Revision der Menge**: steigt bei **jeder** beobachteten Änderung, auch beim Zurück zur früheren Menge. Eine
    /// Erfassung, die eine Revision hält, überlebt Aus- und Wiedereinblenden nie. Sie gilt je Hülle; die Zelle bleibt über Fassungswechsel
    /// derselben Hülle bestehen, Ticket und Übergabe reisen nur innerhalb ihrer Hülle.
    private(set) var revision = 0
    /// Wie oft ein Besitzer der Abfrage entstand und verschwand (nur Prüfnaht: Besitzer nur bei offenem Tor, N4).
    private(set) var owners = 0

    func publish(_ keys: Set<HiddenGroupKey>) {
        if self.keys != keys {
            self.keys = keys
            revision += 1
        }
    }

    /// Nur Tests: Hält die Veröffentlichung **des Besitzers** an (das Fenster zwischen Speichern und `@Query`-Rückruf).
    /// Die synchrone Auffrischung an den Wirkstellen (`publish`) bleibt davon unberührt.
    var holdsOwnerPublish = false

    /// Die Veröffentlichung des Besitzers der Abfrage (nach dem Rückruf der Ansicht).
    func publishFromOwner(_ keys: Set<HiddenGroupKey>) {
        guard !holdsOwnerPublish else { return }
        publish(keys)
    }

    /// Nur Tests: Erzwingt einen Fehler der synchronen Auffrischung (in der App `false`).
    var forcedRefreshFailure = false

    /// Nur Tests: Wie oft die synchrone Auffrischung abgefragt wurde (nicht bei geschlossenem Tor, nicht für ersetzte Wege).
    private(set) var refreshes = 0

    /// **Die synchrone Auffrischung**: liest die Ausblendungen der Quelle (Art Serie) über den Kontext und veröffentlicht
    /// sie — unmittelbar vor einem Vergleich an einer Wirkstelle, nie beim Zeichnen. Liefert `false`, wenn der Abruf scheiterte:
    /// Die Wirkstelle lässt dann nur den eigenen Stand gelten.
    func refresh(sourceID: UUID, in context: ModelContext) -> Bool {
        refreshes += 1
        guard !forcedRefreshFailure else { return false }
        let kindRaw = ChannelKind.series.rawValue
        let descriptor = FetchDescriptor<HiddenGroup>(predicate: #Predicate { $0.sourceID == sourceID && $0.kindRawValue == kindRaw })
        let rows: [HiddenGroup]
        do {
            rows = try context.fetch(descriptor)
        } catch {
            return false
        }
        publish(Set(rows.map { HiddenGroupKey(sourceID: sourceID, kind: .series, groupTitle: $0.groupTitle) }))
        return true
    }

    func ownerAppeared() { owners += 1 }
    func ownerDisappeared() { owners -= 1 }
}

/// **Der Besitzer der Abfrage auf `HiddenGroup`** — nur bei offenem Lese-Tor und nur als kleine Unteransicht im Hintergrund der
/// Seite, damit ein Schließen des Tors bei offener Seite die Abfrage entfernt, ohne die Seite neu aufzubauen (N4). Er
/// veröffentlicht die Schlüsselmenge in die Zelle der Hülle, sobald sich die Zeilen ändern.
struct M3UHiddenGroupsOwner: View {
    let sourceID: UUID
    let cell: M3UHiddenGroupsCell
    @Query private var rows: [HiddenGroup]

    init(sourceID: UUID, cell: M3UHiddenGroupsCell) {
        self.sourceID = sourceID
        self.cell = cell
        let kindRaw = ChannelKind.series.rawValue
        _rows = Query(filter: #Predicate<HiddenGroup> { $0.sourceID == sourceID && $0.kindRawValue == kindRaw })
    }

    private var keys: Set<HiddenGroupKey> {
        Set(rows.map { HiddenGroupKey(sourceID: sourceID, kind: .series, groupTitle: $0.groupTitle) })
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: keys, initial: true) { _, new in cell.publishFromOwner(new) }
            .onAppear { cell.ownerAppeared() }
            .onDisappear { cell.ownerDisappeared() }
    }
}
