import Foundation
import SwiftUI
import IPTVModels
import IPTVSync

// B-908 P4e-2 (Plan §28.3, §28.4 S-E1/S-A, §28.17 A5 bis A7): „Andere Fassung wählen“ aus der Fehleransicht des Players.
// Alles Rechnerische steht hier ohne Oberfläche; die drei Detailseiten halten nur den Zustand und rufen es synchron.

/// **Das Ticket des Drucks** (S-E1): Es entsteht synchron beim Druck, **bevor** der Player schließt, und wird in
/// `onDismiss` genau einmal verbraucht. Es hält die Darstellung von jetzt (Besuch, Deck-Lauf, Stempel), die Freigabe
/// (Zustand des Jugendschutz-Tors) und — für Serien — die gescheiterte Folge (A6).
struct OtherVersionTicket: Equatable {
    /// Kennung der Player-Präsentation, aus der gedrückt wurde (`memoID` des Starts).
    let presentation: UUID
    let token: DetailVersionToken
    let gate: ParentalContentGate
    let failed: EpisodeNumbering?
    /// Woher das Ziel der gescheiterten Folge stammt (B-908 P5d-3b, F3/N2): beim angenommenen Start festgehalten.
    let failedOrigin: SeriesVersionCarry.Origin
    /// Die ursprüngliche Erfassung dieses Ziels, wenn es aus einem Titelstand stammt.
    let failedCapture: PinCapture?

    /// Das Ticket entsteht **aus den gebundenen Werten** des Angebots, nie aus dem Stand beim Druck.
    init(_ bound: OtherVersionBinding, failed: EpisodeNumbering?) {
        presentation = bound.presentation
        token = bound.token
        gate = bound.gate
        self.failed = failed
        failedOrigin = bound.failedOrigin
        failedCapture = bound.failedCapture
    }
}

/// **Die Identität, die ein Angebot beim Erzeugen bindet**: Präsentation, Darstellung (Besuch, Deck-Lauf,
/// Stempel) und Zustand des Jugendschutz-Tors. Eine Aktion, die unter einer anderen Identität entstand, wirkt nicht.
struct OtherVersionBinding: Equatable {
    let presentation: UUID
    let token: DetailVersionToken
    let gate: ParentalContentGate
    /// Die Herkunft des Ziels des angenommenen Starts (Vorgabe: eigen; nur die Serienseiten setzen sie).
    var failedOrigin: SeriesVersionCarry.Origin = .own
    var failedCapture: PinCapture?
}

/// Ein offener Dialog mit mehreren weiteren Fassungen: Er trägt das Ticket seiner Entstehung. Jeder Knopf löst über
/// dessen Token auf (S2), ein veralteter Dialog scheitert dort.
struct OtherVersionDialog: Equatable, Identifiable {
    /// Eigene Identität: Wahl, Abbruch und Entwertung wirken nur auf genau diesen Dialog.
    let id = UUID()
    let ticket: OtherVersionTicket
}

/// Der gezeigte Dialog als **ein Wert**: seine Identität und seine Einträge von jetzt (A5) gehören zusammen und werden
/// gemeinsam an Knöpfe und Schließen gebunden.
struct OtherVersionShown: Equatable {
    let dialog: OtherVersionDialog
    let entries: [OtherVersionEntry]
}

/// **Der Zustand der Seite** zu dieser Funktion. `carryTarget` gilt nur während des synchronen Wechsels (Serien).
struct OtherVersionState: Equatable {
    var ticket: OtherVersionTicket?
    var dialog: OtherVersionDialog?
    var carryTarget: EpisodeNumbering?
    /// Die Herkunft des gescheiterten Ziels (F3, N2); gilt wie `carryTarget` nur während des synchronen Wechsels.
    var carryOrigin: SeriesVersionCarry.Origin = .own
    var carryCapture: PinCapture?

    /// **Der Schließrücklauf (W3):** Nur das Verschwinden (`onDisappear`) **mit der eingefangenen Kennung
    /// der eigenen Präsentation** löst auf — nie ein ungebundenes `onDismiss`. Gibt das Ticket genau dann heraus, wenn es dieser
    /// Kennung gehört **und** keine Präsentation offen ist. Gehört es ihr, ist es danach verbraucht (auch bei offener
    /// Ersatzpräsentation); gehört es einer anderen, bleibt es stehen. Ein Schließzustand bleibt nie zurück.
    mutating func takeTicket(closedBy presentation: UUID, openPresentation: UUID?) -> OtherVersionTicket? {
        guard let held = ticket, OtherVersionRouting.consumes(held, closed: presentation) else { return nil }
        ticket = nil
        return openPresentation == nil ? held : nil
    }
}

/// Ein Eintrag des Dialogs: genau der Text, den der Knopf zeigt und VoiceOver liest.
struct OtherVersionEntry: Equatable, Identifiable {
    let id: String
    let label: String
}

enum OtherVersionRouting {
    enum Outcome: Equatable {
        case none
        /// Genau eine weitere Fassung: Wechsel ohne Dialog.
        case direct(String)
        case dialog
    }

    /// Die Fassungen außer der gezeigten, in der Reihenfolge der Darstellung.
    static func others(_ presentation: DetailVersionPresentation?) -> [DetailVersionPresentation.Option] {
        presentation?.options.filter { !$0.isSelected } ?? []
    }

    /// Ob das Ticket noch zu dem passt, was die Seite jetzt zeigt: gleiche Darstellung (Besuch, Lauf, Stempel), gleiche
    /// Freigabe, Lese-Tor offen.
    static func holds(_ ticket: OtherVersionTicket, presentation: DetailVersionPresentation?, gate: ParentalContentGate, gateOpen: Bool) -> Bool {
        gateOpen && presentation?.token == ticket.token && ticket.gate == gate
    }

    /// **Am Druck (W1):** Die Präsentation ist noch offen, Darstellung und Tor-Zustand sind die gebundenen, das Lese-Tor ist offen.
    static func mayPress(
        _ bound: OtherVersionBinding, openPresentation: UUID?, presentation: DetailVersionPresentation?,
        gate: ParentalContentGate, gateOpen: Bool
    ) -> Bool {
        gateOpen && openPresentation == bound.presentation && presentation?.token == bound.token && bound.gate == gate
    }

    /// **Schließrücklauf (W3):** Das Ticket wird nur durch den Abschluss genau der Präsentation verbraucht, die es reserviert hat.
    static func consumes(_ ticket: OtherVersionTicket?, closed: UUID?) -> Bool {
        guard let ticket, let closed else { return false }
        return ticket.presentation == closed
    }

    /// **S-E1:** die Entscheidung in `onDismiss`, ohne `await`.
    static func decide(
        ticket: OtherVersionTicket?, presentation: DetailVersionPresentation?, gate: ParentalContentGate, gateOpen: Bool,
        visitIsCurrent: Bool
    ) -> Outcome {
        guard let ticket, visitIsCurrent, holds(ticket, presentation: presentation, gate: gate, gateOpen: gateOpen)
        else { return .none }
        let rest = others(presentation)
        switch rest.count {
        case 0: return .none
        case 1: return .direct(rest[0].id)
        default: return .dialog
        }
    }

    /// **A5:** Der Inhalt des Dialogs bei **jeder** Darstellung, gegen Ticket und Darstellung von jetzt. `nil` heißt:
    /// geschlossen — nie alte Namen, Kategorien, Anzahl oder VoiceOver-Texte.
    static func shown(
        _ dialog: OtherVersionDialog?, presentation: DetailVersionPresentation?, gate: ParentalContentGate, gateOpen: Bool
    ) -> OtherVersionShown? {
        guard let dialog, let list = entries(dialog, presentation: presentation, gate: gate, gateOpen: gateOpen) else { return nil }
        return OtherVersionShown(dialog: dialog, entries: list)
    }

    static func entries(
        _ dialog: OtherVersionDialog?, presentation: DetailVersionPresentation?, gate: ParentalContentGate, gateOpen: Bool
    ) -> [OtherVersionEntry]? {
        guard let dialog, holds(dialog.ticket, presentation: presentation, gate: gate, gateOpen: gateOpen) else { return nil }
        let rest = others(presentation)
        guard rest.count > 1 else { return nil }
        return rest.map { option in
            OtherVersionEntry(id: option.id, label: option.subtitle.map { "\(option.title) · \($0)" } ?? option.title)
        }
    }
}

/// Der Dialog als Modifier: Er zeichnet nur, was `shown` von jetzt liefert, und trägt dessen Identität fest in jedem Knopf
/// und im Schließen (W4); ein später feuernder Rückruf eines früheren Dialogs trifft den jetzigen nie.
struct OtherVersionDialogModifier: ViewModifier {
    let shown: OtherVersionShown?
    let close: (UUID, OtherVersionCloseVia) -> Void
    let onChoose: (String, OtherVersionDialog) -> Void

    func body(content: Content) -> some View {
        let current = shown
        return content
            .confirmationDialog(
                Text("Andere Fassung wählen"),
                isPresented: Binding(get: { current != nil }, set: { if !$0, let current { close(current.dialog.id, .binding) } }),
                titleVisibility: .visible
            ) {
                if let current {
                    ForEach(current.entries) { entry in
                        Button { onChoose(entry.id, current.dialog) } label: { Text(verbatim: entry.label) }
                    }
                }
            }
            .onChange(of: current?.dialog.id) { old, new in
                if new == nil, let old { close(old, .change) }
            }
    }
}

/// Der Weg, auf dem ein Dialog geschlossen wird (B-951): der Setter von `isPresented`, der Wechsel der Identität oder die Prüfnaht.
enum OtherVersionCloseVia: String {
    case binding, change, probe
}

/// **Der Autostart-Auftrag des Films** (E3/E9, A7, S-A): einmalig, gebunden an Besitzer und Besuch (in
/// `DetailVersionVisit.Switched`), die Zähler der Erfassung und den festen Standlauf der neuen Seite.
struct DetailAutostart: Equatable {
    let revision: Int
    let catalogEpoch: Int
    let gateGeneration: Int
    let gate: ParentalContentGate
    /// Der erste Standlauf der neuen Seite, gesetzt von ihr selbst (`pin`); ein anderer Lauf entwertet den Auftrag.
    var standRun: Int?

    init(stamp: TitleDeckStamp, gate: ParentalContentGate) {
        revision = stamp.revision
        catalogEpoch = stamp.catalogEpoch
        gateGeneration = stamp.gateGeneration
        self.gate = gate
    }

    /// Gilt der Auftrag unter dem Stempel und Zustand von jetzt (Zähler gleich, derselbe Standlauf)?
    func holds(stamp: TitleDeckStamp, gate currentGate: ParentalContentGate, standRun currentRun: Int) -> Bool {
        stamp.revision == revision && stamp.catalogEpoch == catalogEpoch && stamp.gateGeneration == gateGeneration
            && gate == currentGate && standRun == currentRun
    }
}

/// Reicht den Auftrag **synchron** von der alten Seite an die Hülle: Die Seite setzt ihn unmittelbar vor `chooseVersion`
/// (S2 bleibt unverändert), der Rückruf `switchTo` der Hülle liest und leert ihn im selben Zug.
final class DetailAutostartHandoff {
    var next: DetailAutostart?
}

/// Prüfnaht der Fehleransicht-Wahl (nur Tests; in der App leer): die jüngste offene Präsentation, das Angebot **von
/// jetzt** und die Dialoge samt ihren Wegen (auch alte).
@MainActor
final class OtherVersionProbe {
    /// Die Kennung des Starts, den die Seite angenommen hat (nur mit `recordsOnly`; dort öffnet sie keinen Player).
    var recordedPresentation: UUID?
    /// Die Herkunft des Ziels des angenommenen Starts (nur mit `recordsOnly`, B-908 P5d-3b).
    var recordedOrigin: SeriesVersionCarry.Origin?
    var recordedCapture: PinCapture?
    /// Die Präsentation, die der Druck zuletzt geschlossen hat (nur Tests: Sie ruft den Abschluss dieser Präsentation).
    var closedByPress: UUID?
    /// Das Angebot, das die Seite jetzt dem Player gäbe (`nil`: kein Knopf).
    private(set) var offer: (() -> PlayerVersionOffer?)?

    struct DialogFrame {
        let id: UUID?
        let entries: [OtherVersionEntry]?
        let choose: (String) -> Void
        /// Das Schließen dieses Dialogs (wie der Setter von `isPresented`).
        let cancel: () -> Void
    }

    private(set) var dialogs: [DialogFrame] = []

    /// Die echten Rückrufe der Seite, **einzeln** zustellbar: das Verschwinden eines Covers mit seiner Kennung (löst S-E1 auf)
    /// und das ungebundene `onDismiss` (nur die bisherigen Aufgaben, löst nichts auf).
    private(set) var disappeared: ((UUID) -> Void)?
    private(set) var dismissed: (() -> Void)?

    /// Reihenfolge der Rückrufe des Covers (nur Prüfstand und Tests): `disappear` und `dismiss`.
    private(set) var callbackOrder: [String] = []
    func noteCallback(_ name: String) { callbackOrder.append(name) }

    /// Ein Schließen eines Dialogs (B-951): volle Kennung, Weg und ob es den jetzigen Dialog traf.
    struct CloseEntry: Equatable {
        let id: UUID
        let via: OtherVersionCloseVia
        let hit: Bool
    }

    private(set) var closeLog: [CloseEntry] = []
    func noteClose(_ id: UUID, via: OtherVersionCloseVia, hit: Bool) {
        closeLog.append(CloseEntry(id: id, via: via, hit: hit))
    }

    func observe(
        offer: @escaping () -> PlayerVersionOffer?, disappeared: @escaping (UUID) -> Void, dismissed: @escaping () -> Void
    ) {
        self.offer = offer
        self.disappeared = disappeared
        self.dismissed = dismissed
    }

    func observe(shown: OtherVersionShown?, choose: @escaping (String) -> Void, cancel: @escaping () -> Void) {
        if let last = dialogs.last, last.id == shown?.dialog.id, last.entries == shown?.entries { return }
        dialogs.append(DialogFrame(id: shown?.dialog.id, entries: shown?.entries, choose: choose, cancel: cancel))
    }
}
