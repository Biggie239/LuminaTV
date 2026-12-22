import SwiftUI
import IPTVModels
import IPTVSync

/// **Kontextmenü-Einträge „Kategorie sperren/entsperren"** (B-876 PR 8, Plan Abschnitt 5; seit B-906
/// PR C dieselbe Bedeutung wie das Schloss der Übersicht „Inhalt", Plan 4.4/E5). Stehen im
/// Kontextmenü neben „Kategorie ausblenden" und erscheinen **nur in einer offenen Sitzung**
/// (`ParentalControlModel.canOfferLocking`): ohne PIN, bei gesperrter Sitzung, bei unlesbarer Liste
/// und ohne Jugendschutz im Build bleibt das Menü unverändert.
///
/// Die Einträge gelten für Kategorien **aller Arten**. Geschrieben wird über `closeLock`/`openLock`
/// des Modells (eine Listenänderung, `canOfferLocking` erneut am Schreiben); scheitert es, meldet das
/// Modell es (`lockWriteFailure`) und `parentalLockFailureAlert` zeigt es als Text. Eine **erkannte**
/// Kategorie zeigt „entsperren", solange sie nicht freigegeben ist; das Entsperren gibt sie dann in
/// einem Schritt frei.
struct ParentalGroupLockMenuItem: View {
    let subject: GroupLockSubject
    @Environment(ParentalControlModel.self) private var model: ParentalControlModel?

    init(subject: GroupLockSubject) {
        self.subject = subject
    }

    var body: some View {
        if let model, let entry = model.groupLockEntry(subject) {
            switch entry {
            case .open:
                Button("Kategorie entsperren", systemImage: "lock.open") {
                    Task { await model.performGroupLock(entry, subject) }
                }
            case .close:
                Button("Kategorie sperren", systemImage: "lock") {
                    Task { await model.performGroupLock(entry, subject) }
                }
            }
        }
    }
}

/// Worüber ein Kategorie-Kontextmenü entscheidet: der Schlüssel und die **Erkennung aus der
/// Gruppenabfrage** (`ChannelGroupSummary.isRecognized`, dieselbe Schlüsselmenge wie Lesefilter und
/// Übersicht). Die Zeilen und Karten der Tabs reichen das Merkmal durch, nie die rohe Anbieterzahl.
struct GroupLockSubject: Hashable {
    let key: HiddenGroupKey
    let isRecognized: Bool
}

/// Welcher Eintrag das Kategorie-Kontextmenü zeigt.
enum GroupLockMenuEntry: Equatable {
    case open
    case close
}

extension ParentalControlModel {
    /// `nil`, wenn das Menü nichts anbietet (Sitzung nicht offen usw.); sonst „entsperren", wenn das
    /// Schloss zu ist (ausdrücklich gesperrt oder erkannt und nicht freigegeben), sonst „sperren".
    func groupLockEntry(_ subject: GroupLockSubject) -> GroupLockMenuEntry? {
        guard canOfferLocking else { return nil }
        return isLockClosed(group: subject.key, isRecognized: subject.isRecognized) ? .open : .close
    }

    /// Führt den gezeigten Eintrag aus. Die Prüfung der offenen Sitzung liegt in `openLock`/`closeLock`
    /// selbst, also an der Schreibstelle — ein inzwischen gesperrtes Menü ändert nichts.
    @discardableResult
    func performGroupLock(_ entry: GroupLockMenuEntry, _ subject: GroupLockSubject) async -> Bool {
        switch entry {
        case .open: await openLock(group: subject.key, isRecognized: subject.isRecognized)
        case .close: await closeLock(group: subject.key, isRecognized: subject.isRecognized)
        }
    }
}

/// **Kontextmenü-Einträge „Sender sperren/entsperren"** — nur für **Live-Sender** (Nutzerentscheid 2).
/// `key == nil` (Film, Serie, Sender ohne Quelle) lässt den Eintrag ganz weg.
struct ParentalChannelLockMenuItem: View {
    let key: LockedChannelKey?
    @Environment(ParentalControlModel.self) private var model: ParentalControlModel?

    init(channel: CachedChannelSnapshot) {
        key = LockedChannelKey(offering: channel)
    }

    var body: some View {
        if let model, model.canOfferLocking, let key {
            if model.isLocked(channel: key) {
                Button("Sender entsperren", systemImage: "lock.open") {
                    Task { await model.unlockReportingFailure(channel: key) }
                }
            } else {
                Button("Sender sperren", systemImage: "lock") {
                    Task { await model.lock(channel: key) }
                }
            }
        }
    }
}

extension ParentalControlModel {
    /// Ob ein Live-Sender in der offenen Sitzung mit Schloss markiert wird (nur dann gibt es ihn
    /// überhaupt zu sehen; in gesperrter Sitzung ist er verborgen).
    func marksLocked(_ channel: CachedChannelSnapshot) -> Bool {
        guard isSessionOpen, let key = LockedChannelKey(offering: channel) else { return false }
        return isLocked(channel: key)
    }
}

extension ParentalLockWriteFailure {
    var message: LocalizedStringKey {
        switch self {
        case .listFull:
            "Die Sperrliste ist voll. Gib zuerst unter „Jugendschutz“ einen Eintrag frei."
        case .notSaved:
            "Die Sperre konnte nicht gespeichert werden. Versuche es noch einmal."
        }
    }
}

private struct ParentalLockFailureAlert: ViewModifier {
    let model: ParentalControlModel

    func body(content: Content) -> some View {
        content.alert(
            "Sperre nicht gespeichert",
            isPresented: Binding(
                get: { model.lockWriteFailure != nil },
                set: { if !$0 { model.dismissLockWriteFailure() } }
            ),
            presenting: model.lockWriteFailure
        ) { _ in
            Button("OK", role: .cancel) {}
        } message: { failure in
            Text(failure.message)
        }
    }
}

extension View {
    /// Zeigt ein Scheitern des Sperrens aus einem Kontextmenü als Hinweis (am Wurzelbild der Szene).
    func parentalLockFailureAlert(_ model: ParentalControlModel) -> some View {
        modifier(ParentalLockFailureAlert(model: model))
    }
}
