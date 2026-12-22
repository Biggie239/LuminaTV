import Foundation
import OSLog
import IPTVModels

/// Ladezustand der Kategorien-**Mehrfachauswahl** (B-786 Teil 1).
///
/// Eigener Typ statt einer Erweiterung von `DiscoverGroupSelectionLoadState`: Die Start-Bühne
/// bleibt ausdrücklich eine Einzelwahl, und ein gemeinsamer Typ hätte an jeder Bühnen-Stelle einen
/// Fall erzwungen, den es dort nicht gibt.
public enum DiscoverGroupSelectionListLoadState: Sendable, Equatable {
    case idle
    case loading
    /// **Nur die Gruppen** — bewusst ohne die Auswahl.
    ///
    /// Das ist die Lehre aus vier Anläufen an PR #484: Die Auswahl ist gar kein asynchroner
    /// Wert. Sie wird beim Zeichnen aus dem Speicher abgeleitet; asynchron ist allein das
    /// Gruppenverzeichnis. Trug dieser Zustand die Auswahl mit, bekam sie das Alter des
    /// Verzeichnis-Abrufs — und jeder der vier Anläufe war eine Variante von „die mitgeschleppte
    /// Kopie ist älter als der Speicher".
    ///
    /// Die Auswahl wird deshalb beim Zeichnen aus dem Speicher abgeleitet
    /// (`DiscoverGroupSelectionPresentation.selected(groups:stored:)`). Dieser Lader holt nur das
    /// Gruppenverzeichnis und schreibt niemals eine Cloud-Auswahl — auch nicht den Katalog-Fallback.
    case content(groups: [ChannelGroupSummary])
    /// Die Quelle hat für diese Art überhaupt keine sichtbaren Kategorien.
    case empty
    case failed
}

/// Ladepfad der Kategorien-Mehrfachauswahl — dasselbe Muster wie
/// `DiscoverGroupSelectionLoader`, nur über Listen.
///
/// Ein fehlgeschlagener Fetch endet wie dort **vor** dem Lesen oder Reparieren der gespeicherten
/// Auswahl: Netzwerk- und Cache-Fehler dürfen niemals wie eine leere Quelle wirken oder einen
/// gültigen lokalen Wert ersetzen.
public struct DiscoverGroupSelectionListLoader: Sendable {
    public typealias FetchGroups = @Sendable (UUID, ChannelKind) async throws -> [ChannelGroupSummary]

    private static let logger = Log.discoverGroupSelection

    private let fetchGroups: FetchGroups

    public init(fetchGroups: @escaping FetchGroups) {
        self.fetchGroups = fetchGroups
    }

    public func load(
        sourceID: UUID,
        kind: ChannelKind
    ) async -> DiscoverGroupSelectionListLoadState {
        do {
            let groups = try await fetchGroups(sourceID, kind)
            guard !groups.isEmpty else { return .empty }
            return .content(groups: groups)
        } catch {
            let errorType = String(reflecting: type(of: error))
            Self.logger.error("Gruppen konnten nicht geladen werden: \(errorType, privacy: .public)")
            return .failed
        }
    }
}

/// Was ein Tippen auf eine Kategorie aus der bisherigen Auswahl macht (B-786).
///
/// Reine Funktion über Werten, damit die Regel einmal existiert statt zweimal — iOS und tvOS
/// haben getrennte Oberflächen, aber dasselbe Verhalten, und ein Auseinanderdriften wäre hier
/// besonders leicht zu übersehen.
public enum DiscoverGroupSelectionToggle {
    /// - Returns: Die neue Auswahl, oder `nil`, wenn das Tippen folgenlos bleiben muss.
    ///
    /// **Abwählen geht immer**, auch wenn die Höchstzahl erreicht ist — sonst wäre eine volle
    /// Auswahl eine Sackgasse. **Hinzufügen** nur unterhalb der Höchstzahl; darüber liefert die
    /// Funktion `nil`, und die Oberfläche blendet die betreffenden Zeilen ohnehin schon ab
    /// (Nutzerentscheid 2026-09-05: abblenden statt automatisch die älteste ersetzen — nichts
    /// soll unbeabsichtigt verschwinden).
    ///
    /// Das Ergebnis darf **leer** sein: „keine Kategorie" ist eine Entscheidung, kein Fehler.
    public static func toggled(
        _ groupTitle: String?,
        in selection: [String?],
        limit: Int = DiscoverRailLimit.perKind
    ) -> [String?]? {
        if let index = selection.firstIndex(where: { $0 == groupTitle }) {
            var neu = selection
            neu.remove(at: index)
            return neu
        }
        guard selection.count < limit else { return nil }
        return selection + [groupTitle]
    }

    /// Ob eine noch nicht gewählte Kategorie derzeit hinzugefügt werden kann.
    /// Bereits gewählte bleiben immer bedienbar — zum Abwählen.
    public static func canToggle(
        _ groupTitle: String?,
        in selection: [String?],
        limit: Int = DiscoverRailLimit.perKind
    ) -> Bool {
        selection.contains(where: { $0 == groupTitle }) || selection.count < limit
    }
}

/// **Der Auffrisch-Vertrag der Kategorien-Mehrfachauswahl** (B-786 PR 3).
///
/// Jedes Speichern erhöht die Revision und startet damit einen neuen Ladelauf. Setzte der Lauf
/// den Zustand bedingungslos auf `.loading`, wäre die gerade getroffene Auswahl sofort wieder
/// weg: Häkchen verschwinden, alle Zeilen sind bis zum Abschluss gesperrt — und genau das
/// Versprechen „sofort sichtbar" wäre gebrochen.
///
/// Erstes Laden und Abgleich sind deshalb **verschiedene** Zustände. Die Regel liegt hier statt
/// in den Views, weil iOS und tvOS sie beide brauchen und sie sich sonst prüfen ließe.
public enum DiscoverGroupSelectionListRefresh {
    /// Der Zustand beim **Start** eines Ladelaufs.
    ///
    /// Nur ohne bereits sichtbaren Inhalt wird auf `.loading` geschaltet. Liegt Inhalt vor, bleibt
    /// er stehen — er ist die Wahrheit der Oberfläche, bis der Abgleich etwas Besseres liefert.
    public static func stateWhenStarting(
        from current: DiscoverGroupSelectionListLoadState
    ) -> DiscoverGroupSelectionListLoadState {
        if case .content = current { return current }
        return .loading
    }

    /// Der Zustand nach **Abschluss** eines Ladelaufs.
    ///
    /// `.content` und `.empty` werden übernommen — sie sind ein Ergebnis. Ein `.failed` während
    /// eines Abgleichs wird dagegen **verworfen**, solange gültiger Inhalt sichtbar ist: Die
    /// Daten stammen aus dem lokalen Bestand, ein einzelner Fehlschlag macht das bereits Gezeigte
    /// nicht falsch, und die Auswahl mitten im Tippen gegen eine Fehlermeldung zu tauschen wäre
    /// die schlechtere Antwort. Ohne Inhalt wird der Fehler sehr wohl gezeigt.
    public static func stateWhenFinishing(
        loaded: DiscoverGroupSelectionListLoadState,
        current: DiscoverGroupSelectionListLoadState
    ) -> DiscoverGroupSelectionListLoadState {
        if case .failed = loaded, case .content = current { return current }
        return loaded
    }
}

/// **Frischeprüfung des Bühnen-Zusammenzugs** (B-786).
///
/// Der Umbau hat die Entdecken-Auswahl zu einer Projektion gemacht: Sie wird beim Zeichnen aus dem
/// Speicher abgeleitet und kann deshalb nicht veralten. **Für die Start-Bühne gilt das nicht** —
/// ihr Anzeigewert entsteht weiterhin in einem asynchronen Ladelauf und wird über eine Suspension
/// getragen.
///
/// Daraus folgt die Regel, die diesen Typ rechtfertigt — und die beim Umbau zu breit gefasst war:
///
/// > Was sich synchron aus seinem Speicher ableiten lässt, wird beim Zeichnen abgeleitet.
/// > Was ein asynchroner Schnappschuss bleibt, braucht einen Prüfwert an seiner Schreibstelle.
///
/// Ohne ihn käme diese Folge durch: Ein nicht abbrechbarer `ModelSaveTicks`-Lauf liest die alte
/// Bühnen-Wahl, der Nutzer wählt eine neue, der revisionsgebundene Task wird abgebrochen und neu
/// gestartet — der Tick-Lauf aber nicht, und er schreibt die alte Wahl in die Übersicht.
public enum HeroSummaryFreshness {
    /// Ob ein abgeschlossener Ladelauf seinen Bühnenwert noch veröffentlichen darf.
    ///
    /// - Parameters:
    ///   - capturedRevision: die Bühnen-Revision beim **Start** des Laufs.
    ///   - currentRevision: die Bühnen-Revision jetzt, unmittelbar vor dem Schreiben.
    public static func mayPublish(capturedRevision: Int, currentRevision: Int) -> Bool {
        capturedRevision == currentRevision
    }
}
