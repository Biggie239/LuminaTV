import Foundation
import Synchronization

/// Was eine Wirkung des Abschnittsdienstes verlangt (B-907 PR 5b).
public enum EpisodeSegmentNeed: Sendable {
    /// Bindung, Ausgabe, Lesen aus dem Speicher: verlangt nur eine **bestätigte** Quelle.
    case local
    /// Transportstart und Speichern einer frischen Antwort: verlangt zusätzlich online und Vordergrund.
    case network
}

/// Die Fenstersperre, wie der Dienst sie sieht. Ein Protokoll nur, damit Tests einfache Flag-Konformer einsetzen
/// können; die App nutzt ausschließlich `EpisodeSegmentClearance`.
protocol EpisodeSegmentClearing: Sendable {
    /// **Nur eine Abkürzung** (Vorprüfung): Sie darf eine Wirkung ablehnen, nie zulassen. Zugelassen wird allein
    /// in `perform`.
    func isOpen(_ need: EpisodeSegmentNeed, sourceID: UUID) -> Bool

    /// Führt `body` aus, **solange** das Fenster für `need` und `sourceID` offen ist, und hält dabei die Sperre:
    /// Jeder Schließer kehrt erst zurück, wenn `body` fertig ist. `false`: Das Fenster war zu, `body` lief nicht.
    @discardableResult
    func perform(_ need: EpisodeSegmentNeed, sourceID: UUID, _ body: () -> Void) -> Bool
}

/// **Das eine Freigabefenster** des Abschnittsdienstes (B-907 PR 5b): Eine Freigabe
/// zum Senden oder Speichern gilt nur, solange ihre Voraussetzung **bestätigt aktuell** ist — Vordergrund und
/// online, die Quelle bestätigt vorhanden, der Schalter an. Netz, Phase und Quellenliste liegen deshalb in
/// **einem** Objekt unter **einer** Sperre (Muster `EpisodeSegmentPermitSource`).
///
/// **Die Zusage:** Jeder Schließer (`enterBackground`, `noteOnline(false)`, `publishSources` ohne die Quelle,
/// `publishSources(nil)`, `closeSource`, `writeSwitch`) kehrt erst zurück, wenn kein Wirkungsabschnitt mehr läuft;
/// danach beginnt keiner mehr, für den die Voraussetzung nicht gilt. Der Dienst prüft deshalb **nicht** vorab und
/// wirkt später, sondern wirkt **in** `perform` (`EpisodeSegmentService.perform`).
///
/// **Fail closed:** Ein neues Fenster ist zu — Netz unbekannt, Hintergrund, Quellenliste unbestätigt. Öffnen kann
/// nur eine erfolgreiche Lesung der Quellen (`enterForeground(confirmedSources:)`, `publishSources`); ein
/// Netzwechsel auf „online“ öffnet nie die Quellen.
///
/// **Sperrreihenfolge:** Widerruf der Freigabe → dieses Fenster → Commit. Der Aufrufer vom Hauptakteur hält nie
/// zwei Sperren; es gibt keinen Zyklus.
///
/// **Rückrufbedingung:** Die Sperre ist **nicht rekursiv**. Aus einem Wirkungsabschnitt
/// (`body` von `perform`, Commit des Dienstes, Haken von Tests) darf nie `perform`, `writeSwitch` oder ein
/// Schließer gerufen werden — das wäre eine Selbstverklemmung. `body` ist kurz, synchron und ohne `await`.
///
/// Kein Logger, keine Adresse, keine Nummer: nur Wahrheitswerte und Kennungen im Arbeitsspeicher.
public final class EpisodeSegmentClearance: Sendable, EpisodeSegmentClearing {
    private struct State {
        /// `nil`: noch kein Netzstand gemeldet (gilt als offline).
        var isOnline: Bool?
        /// Ein neues Fenster ist zu: bis zur ersten Phase im Vordergrund gilt „Hintergrund“.
        var isInBackground = true
        /// Die zuletzt **bestätigt gelesenen** Quellen; `nil` = unbestätigt, keine Quelle ist offen.
        var confirmed: Set<UUID>?
        /// Quellen, die gerade gelöscht werden (lokaler Löschweg): bleiben zu, bis das Löschen endet.
        var closing: Set<UUID> = []
        /// Fortlaufender Stand des lokalen Löschwegs: Steigt bei jedem Beginn und Ende
        /// einer Löschung, damit ein vorher gelesener Quellenstand eine inzwischen gelöschte Quelle nie wieder
        /// freigibt.
        var deletionVersion: UInt64 = 0

        func isOpen(_ need: EpisodeSegmentNeed, sourceID: UUID) -> Bool {
            guard confirmed?.contains(sourceID) == true else { return false }
            switch need {
            case .local: return true
            case .network: return isOnline == true && !isInBackground
            }
        }
    }

    /// Marke eines Quellen-Lesestands. Vor dem Datenbanklesen über `beginSourceRead()`
    /// geholt und beim Veröffentlichen übergeben: Ändert sich dazwischen der lokale Löschstand, lehnt das Fenster
    /// den veralteten Stand ab.
    public struct SourceReadToken: Equatable, Sendable {
        fileprivate let value: UInt64
    }

    private let state = Mutex(State())

    /// Alles zu: Netz unbekannt, Hintergrund, Liste unbestätigt.
    public init() {}

    // MARK: - Pegel schreiben (Hauptakteur)

    /// Der Netzstand aus dem Pfad-Monitor (`true` = erreichbar). Öffnet nur das Netz, nie die Quellen.
    public func noteOnline(_ isOnline: Bool) {
        state.withLock { $0.isOnline = isOnline }
    }

    /// `scenePhase == .background`. `.inactive` zählt nicht (Kontrollzentrum, Systemdialog, Anruf-Banner).
    public func enterBackground() {
        state.withLock { $0.isInBackground = true }
    }

    /// Erfasst die aktuelle Lösch-Version vor einem Datenbanklesen. Beim anschließenden Veröffentlichen prüft das
    /// Fenster unter derselben Sperre, ob inzwischen eine lokale Löschung begonnen oder geendet hat.
    public func beginSourceRead() -> SourceReadToken {
        state.withLock { SourceReadToken(value: $0.deletionVersion) }
    }

    /// Verlässt den Hintergrund — und setzt **in demselben Schritt** die frisch gelesene Quellenliste. So öffnet
    /// das Fenster nie mit einer älteren Liste. `nil` oder ein überholter Lesestand (`token`): alle Quellen bleiben
    /// zu (`false`), damit der Aufrufer die Quellen-Naht neu anstößt.
    @discardableResult
    public func enterForeground(confirmedSources: Set<UUID>?, ifVersion token: SourceReadToken? = nil) -> Bool {
        state.withLock { current in
            current.isInBackground = false
            guard let confirmed = confirmedSources,
                  token == nil || current.deletionVersion == token?.value
            else {
                current.confirmed = nil
                return false
            }
            current.confirmed = confirmed.subtracting(current.closing)
            return true
        }
    }

    /// Setzt die bestätigte Quellenliste (Lesen und Veröffentlichen sind ein synchroner Schritt des Aufrufers).
    /// `nil`: unbestätigt, keine Quelle offen (`false`). Mit `token`: Hat sich der lokale Löschstand seit
    /// `beginSourceRead()` verändert, wird der alte Stand verworfen — der bisherige Zustand bleibt unberührt, eine
    /// gelöschte Quelle öffnet nicht wieder (`false`). Quellen, die gerade gelöscht werden, bleiben zu.
    @discardableResult
    public func publishSources(_ confirmed: Set<UUID>?, ifVersion token: SourceReadToken? = nil) -> Bool {
        state.withLock { current in
            guard let confirmed else {
                current.confirmed = nil
                return false
            }
            if let token, current.deletionVersion != token.value { return false }
            current.confirmed = confirmed.subtracting(current.closing)
            return true
        }
    }

    /// Schließt vorab alle Quellen, die **nicht** in `visible` stehen: Verschwindet eine
    /// Quelle aus der Oberfläche, ist sie zu, **bevor** die Datenbank gelesen wird. Lebende Quellen bleiben offen
    /// (kein Schließen bei der Rückkehr aus Bild-in-Bild). Öffnet nie etwas.
    public func restrictSources(to visible: Set<UUID>) {
        state.withLock { $0.confirmed = $0.confirmed?.intersection(visible) }
    }

    /// Der lokale Löschweg schließt die Quelle **vor** dem Lösch-Commit. Sie bleibt zu, auch gegen eine
    /// gleichzeitige Veröffentlichung, bis `releaseSource` meldet, dass das Löschen endete; die Lösch-Version steigt,
    /// damit auch ein vorher gelesener Stand sie nach `.didEnd` nicht wieder öffnet.
    public func closeSource(_ id: UUID) {
        state.withLock {
            $0.deletionVersion &+= 1
            $0.closing.insert(id)
            $0.confirmed?.remove(id)
        }
    }

    /// Das Löschen der Quelle ist beendet (gelungen oder gescheitert). Öffnet nichts und erhöht die Lösch-Version:
    /// Ein während des Löschens gelesener Altstand wird danach abgelehnt. Eine gescheiterte Löschung bestätigt der
    /// Aufrufer neu aus dem tatsächlichen Bestand (`publishSources`).
    public func releaseSource(_ id: UUID) {
        state.withLock {
            $0.deletionVersion &+= 1
            _ = $0.closing.remove(id)
        }
    }

    /// **Nur für den Schalter-Schreibweg:** Der Schalter wird im Wirkungsabschnitt gelesen; sein Schreiber nimmt
    /// deshalb dieselbe Sperre und wartet auf einen laufenden Abschnitt. `body` ist kurz und synchron.
    public func writeSwitch(_ body: () -> Void) {
        state.withLock { _ in body() }
    }

    /// `true`, solange die App im Hintergrund liegt (oder noch nie im Vordergrund war). Der Phasenwechsel liest
    /// damit, ob er die Quellen neu bestätigen muss (nur beim Verlassen des Hintergrunds).
    public var isInBackground: Bool {
        state.withLock { $0.isInBackground }
    }

    // MARK: - Lesen und Wirken

    func isOpen(_ need: EpisodeSegmentNeed, sourceID: UUID) -> Bool {
        state.withLock { $0.isOpen(need, sourceID: sourceID) }
    }

    @discardableResult
    func perform(_ need: EpisodeSegmentNeed, sourceID: UUID, _ body: () -> Void) -> Bool {
        state.withLock { current in
            guard current.isOpen(need, sourceID: sourceID) else { return false }
            body()
            return true
        }
    }
}
