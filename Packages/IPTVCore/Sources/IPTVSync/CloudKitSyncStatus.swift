import CloudKit
import CoreData
import Foundation
import Observation
import os
import IPTVModels

private let cloudKitSyncLogger = Log.cloudKit

/// Was sich am iCloud-Konto ehrlich ablesen lässt — ohne Zeitstempel und ohne Vermutung.
public enum CloudKitAccountAvailability: Sendable, Equatable {
    case available
    case noAccount
    case restricted
    case temporarilyUnavailable
    case unknown

    public init(_ status: CKAccountStatus) {
        switch status {
        case .available: self = .available
        case .noAccount: self = .noAccount
        case .restricted: self = .restricted
        case .temporarilyUnavailable: self = .temporarilyUnavailable
        case .couldNotDetermine: self = .unknown
        @unknown default: self = .unknown
        }
    }

    /// Ob dieser Stand einen iCloud-Abgleich erlaubt. Die EINE Entscheidung, aus der
    /// Fußzeile, Uhrzeit und später der Schalter folgen — die Ursache wird nicht erraten.
    ///
    /// Die Fußzeilen-Sätze selbst stehen bewusst NICHT hier, sondern nur in
    /// `CloudKitAccountStatusText` (App-Ziel). Sie standen eine Zeit lang an beiden Stellen,
    /// zusammengehalten von einem Kommentar; ein Anzeigetext gehört nicht ins Sync-Modul,
    /// und zwei Kopien laufen bei der ersten Textänderung auseinander.
    public var allowsICloudSync: Bool {
        self == .available
    }
}

/// Die drei Ereignisarten, die `NSPersistentCloudKitContainer` öffentlich nennt.
public enum CloudKitSyncEventKind: Sendable, Equatable {
    case setup
    case `import`
    case export
}

/// Entkleidetes Ereignis, damit die Aufnahme-Regel ohne Core-Data-Objekt testbar bleibt.
public struct CloudKitSyncEventSnapshot: Sendable, Equatable {
    public var kind: CloudKitSyncEventKind
    public var succeeded: Bool
    public var endDate: Date?
    public var failure: CloudKitSyncFailureDetail?

    public init(
        kind: CloudKitSyncEventKind,
        succeeded: Bool,
        endDate: Date?,
        failure: CloudKitSyncFailureDetail? = nil
    ) {
        self.kind = kind
        self.succeeded = succeeded
        self.endDate = endDate
        self.failure = failure
    }

    /// Liest die öffentliche Core-Data-Meldung. Fehlt das Event-Objekt, ist das kein Abgleich.
    public init?(notification: Notification) {
        guard let event = notification.userInfo?[
            NSPersistentCloudKitContainer.eventNotificationUserInfoKey
        ] as? NSPersistentCloudKitContainer.Event else {
            return nil
        }
        switch event.type {
        case .setup: kind = .setup
        case .import: kind = .import
        case .export: kind = .export
        @unknown default: return nil
        }
        succeeded = event.succeeded
        endDate = event.endDate
        if let error = event.error {
            failure = CloudKitSyncFailureDetail(error: error)
        } else {
            failure = nil
        }
    }

    /// Nur ein beendeter, erfolgreicher Import oder Export zählt. Setup, Fehlschläge
    /// und fehlende Endzeit bleiben `nil` — es wird keine Uhrzeit erfunden.
    public var recordedSyncDate: Date? {
        guard succeeded, let endDate else { return nil }
        switch kind {
        case .import, .export: return endDate
        case .setup: return nil
        }
    }
}

/// Gerätelokale Ablage des letzten beobachteten Erfolgs — **immer als Paar aus Zeit und
/// Eigentümer**. Es gibt keinen Weg, eine Zeit ohne Konto abzulegen, und `stored` gibt eine
/// halbe Ablage nicht heraus.
///
/// Diese Kopplung ist die ganze Zusage: Ohne sie überlebte eine Zeit den Kontowechsel —
/// abmelden, anderes iCloud-Konto anmelden, und unter „Angemeldet" stünde die Zeit des
/// Vorgängers. Eine frühere Fassung führte beide Werte getrennt und musste deshalb raten, wem
/// eine Zeit ohne Kennung gehört; die Antwort „die kann nur aus diesem Lauf stammen" war
/// falsch, weil das Aufzeichnen die Kennung gar nicht mitschrieb.
public enum CloudKitLastSyncPersistence: Sendable {
    public static let lastSuccessfulSyncKey = "icloud.lastSuccessfulSyncAt"
    public static let lastSyncAccountKey = "icloud.lastSuccessfulSyncAccount"

    /// Zeit UND Eigentümer, oder nichts. Fehlt eines von beidem, gibt es keinen Zeitstempel.
    public static func stored(defaults: UserDefaults) -> (date: Date, accountID: String)? {
        guard let date = defaults.object(forKey: lastSuccessfulSyncKey) as? Date,
              let accountID = defaults.object(forKey: lastSyncAccountKey) as? String
        else { return nil }
        return (date, accountID)
    }

    public static func set(_ date: Date, accountID: String, defaults: UserDefaults) {
        ResetGate.writeUnlessResetting(date, forKey: lastSuccessfulSyncKey, defaults: defaults)
        ResetGate.writeUnlessResetting(accountID, forKey: lastSyncAccountKey, defaults: defaults)
    }

    public static func clear(defaults: UserDefaults) {
        defaults.removeObject(forKey: lastSuccessfulSyncKey)
        defaults.removeObject(forKey: lastSyncAccountKey)
    }
}

/// Beobachtet Kontostatus und — falls SwiftData die Meldung wirklich sendet — den
/// letzten erfolgreichen Import/Export (B-729).
///
/// **Eine einzige Regel trägt die Anzeige:** Eine Zeit wird gezeigt, wenn ihr Eigentümer das
/// gerade angemeldete Konto ist. Nichts wird weggeworfen, nichts wird geraten — eine Zeit, die
/// einem anderen Konto gehört, ist schlicht nicht sichtbar. Daraus folgen alle Fälle von
/// allein: Kontowechsel, unbekanntes Konto, erster Start, kein Netz.
///
/// Die Zeitangabe erscheint nur nach einem tatsächlich empfangenen Erfolg. Bleibt die Meldung
/// aus, bleibt `lastSuccessfulSyncAt` leer.
///
/// **Nicht abgedeckt und bewusst so:** Dass die `NotificationCenter`-Schleife in `start()` am
/// richtigen Namen hängt, prüft kein Test — `NSPersistentCloudKitContainer.Event` lässt sich
/// nicht bauen, ein Test käme also nie über „die Schleife läuft" hinaus. Geprüft sind die
/// Auswertung (`CloudKitSyncEventSnapshot`) und die Aufnahme (`recordIfSuccessful`) einzeln.
/// Ein falscher Name bliebe still: Die App zeigte dann dauerhaft nie eine Zeit.
@MainActor
@Observable
public final class CloudKitSyncStatusStore {
    public private(set) var accountStatus: CloudKitAccountAvailability = .unknown
    public private(set) var lastSuccessfulSyncAt: Date?
    /// Letzter beobachteter Fehlschlag — **Import wie Export** (B-752). `nil`, solange keiner
    /// eingetroffen ist oder ein späterer Erfolg ihn geräumt hat.
    ///
    /// Bewusst nur im Speicher: Der Befund ist Diagnose für den laufenden Prozess. Legte man
    /// ihn gerätelokal ab, bräuchte er dieselbe Kontobindung wie `lastSuccessfulSyncAt` —
    /// sonst erbte ein neu angemeldetes Konto den Fehlschlag des vorherigen.
    public private(set) var lastSyncFailure: CloudKitSyncFailureDetail?
    /// Zählt erfolgreiche **Importe** hoch (B-743).
    ///
    /// **Ein schmaler Durchreichepunkt, keine zweite Beobachtung.** Dieser Speicher hört die
    /// CloudKit-Ereignisse ohnehin schon ab; wer wissen will, ob gerade etwas angekommen ist,
    /// beobachtet diese Zahl, statt einen zweiten Beobachter neben den ersten zu setzen.
    ///
    /// **Nur Importe, nicht Exporte**: Ein Export ist das, was DIESES
    /// Gerät gesendet hat — er bringt keine fremde Zeile mit. Ihn mitzuzählen löste nach jedem
    /// eigenen Schreibvorgang eine Prüfung aus, die nichts finden kann, und der Name des Feldes
    /// behauptete etwas anderes als sein Inhalt.
    ///
    /// Bewusst ein Zähler und kein Datum: Zwei Importe in derselben Sekunde sind zwei Ereignisse,
    /// und ein Datum, das sich nicht ändert, löste keine Prüfung aus.
    public private(set) var importGeneration = 0

    private let defaults: UserDefaults
    private let accountStatusProvider: @Sendable () async -> CloudKitAccountAvailability
    private let accountIdentityProvider: @Sendable () async -> String?
    /// Eigentümer der beobachteten Zeit. `nil` heißt „noch niemandem zugeordnet" — das kann
    /// nur für eine Zeit AUS DIESEM LAUF gelten, weil abgelegt nur Paare werden.
    private var observedAccountID: String?
    /// Das gerade angemeldete Konto, soweit bekannt. `nil` heißt unbekannt, nicht „keins".
    public private(set) var currentAccountID: String?
    /// Zählt die Abgleichsläufe. Ein Lauf schreibt nur, wenn seit seinem Beginn kein jüngerer
    /// gestartet ist — sonst überholte ein langsamer alter Lauf einen schnellen neuen.
    private var accountEpoch = 0
    private var isStarted = false
    private var eventTask: Task<Void, Never>?
    private var accountTask: Task<Void, Never>?

    public init(
        defaults: UserDefaults = .standard,
        accountStatusProvider: @escaping @Sendable () async -> CloudKitAccountAvailability
            = CloudKitAccountStatusLoader.loadLive,
        accountIdentityProvider: @escaping @Sendable () async -> String?
            = CloudKitAccountStatusLoader.loadLiveAccountIdentity
    ) {
        self.defaults = defaults
        self.accountStatusProvider = accountStatusProvider
        self.accountIdentityProvider = accountIdentityProvider
        let abgelegt = CloudKitLastSyncPersistence.stored(defaults: defaults)
        lastSuccessfulSyncAt = abgelegt?.date
        observedAccountID = abgelegt?.accountID
    }

    /// Startet Beobachtung und Kontostatus. Idempotent — ein zweiter Aufruf ändert nichts.
    public func start() {
        guard !isStarted else { return }
        isStarted = true

        eventTask = Task { [weak self] in
            for await notification in NotificationCenter.default.notifications(
                named: NSPersistentCloudKitContainer.eventChangedNotification
            ) {
                self?.recordIfSuccessful(CloudKitSyncEventSnapshot(notification: notification))
            }
        }

        accountTask = Task { [weak self] in
            await self?.refreshAccountStatus()
            for await _ in NotificationCenter.default.notifications(named: .CKAccountChanged) {
                await self?.refreshAccountStatus()
            }
        }
    }

    /// Bricht die Beobachtung ab. Für den App-Lebenszyklus unnötig; Tests müssen die
    /// NotificationCenter-Schleifen sonst bis zum Prozessende mitnehmen.
    public func stop() {
        eventTask?.cancel()
        accountTask?.cancel()
        eventTask = nil
        accountTask = nil
        isStarted = false
    }

    /// Holt Kontostatus und — wenn abgleichfähig — die Kennung des angemeldeten Kontos.
    ///
    /// Nachbedingung: Entweder spiegeln `accountStatus` und `currentAccountID` das Ergebnis
    /// DIESES Laufs, oder ein jüngerer Lauf hat übernommen und dieser hier hat nichts
    /// geschrieben. Ohne die Epoche gewänne der zuletzt zurückkehrende Lauf, nicht der
    /// jüngste: Ein hängender Abruf könnte einen frisch beobachteten Kontowechsel wieder
    /// überschreiben. Die Sperre sitzt an der Zuweisung, nicht am Auslöser.
    public func refreshAccountStatus() async {
        accountEpoch += 1
        let epoche = accountEpoch

        let status = await accountStatusProvider()
        guard epoche == accountEpoch else { return }
        accountStatus = status

        guard status.allowsICloudSync else { return }
        let kennung = await accountIdentityProvider()
        guard epoche == accountEpoch else { return }
        adoptAccount(kennung)
    }

    /// Merkt sich das angemeldete Konto und reicht einer Zeit ohne Eigentümer ihren nach.
    ///
    /// Diese Funktion LÖSCHT NICHTS. Eine Zeit, die einem anderen Konto gehört, wird durch
    /// `visibleLastSuccessfulSyncAt` unsichtbar — dafür braucht es keinen Eingriff in die
    /// Ablage, und ein falsch erkannter Wechsel kann nichts kaputt machen.
    ///
    /// Der Nachtrag ist der einzige Fall, in dem ein Eigentümer zugewiesen wird, ohne dass
    /// das Ereignis selbst ihn kannte. Er ist zulässig, weil eine Zeit ohne Eigentümer nur aus
    /// diesem Lauf stammen kann: Abgelegt wird ausschließlich das Paar. Ohne den Nachtrag
    /// verschwände der erste beobachtete Abgleich einer Neuinstallation — er trifft ein,
    /// während die Kennung noch geladen wird.
    private func adoptAccount(_ accountID: String?) {
        guard let accountID else { return }
        currentAccountID = accountID
        guard observedAccountID == nil, let date = lastSuccessfulSyncAt else { return }
        observedAccountID = accountID
        CloudKitLastSyncPersistence.set(date, accountID: accountID, defaults: defaults)
    }

    /// Uhrzeit nur, wenn der Stand abgleichen darf UND die Zeit dem angemeldeten Konto gehört.
    ///
    /// Beide Bedingungen sind nötig: Eine historische Zeit neben „kein Abgleich" läse sich als
    /// laufender Sync, und die Zeit eines anderen Kontos wäre schlicht falsch.
    public var visibleLastSuccessfulSyncAt: Date? {
        guard accountStatus.allowsICloudSync else { return nil }
        guard let observedAccountID, observedAccountID == currentAccountID else { return nil }
        return lastSuccessfulSyncAt
    }

    /// Nimmt nur einen jüngeren, echten Erfolg. Ältere oder leere Ereignisse bleiben folgenlos.
    ///
    /// Abgelegt wird nur mit Eigentümer. Ist das Konto noch unbekannt, bleibt die Zeit für
    /// diesen Lauf im Speicher und bekommt ihren Eigentümer in `adoptAccount` nachgereicht —
    /// eine Zeit ohne Eigentümer überlebt so niemals einen Neustart.
    ///
    /// Fehlgeschlagene Importe und Exporte (B-752) werden **vor** diesem Erfolgspfad
    /// festgehalten: Sonst verschwindet genau der Fall, der den Ausgangskorb blockiert.
    ///
    /// Fehlschlag heißt **beendet und nicht erfolgreich** (B-861). Core Data meldet jedes
    /// Ereignis auch beim Start — ohne `endDate` und mit `succeeded == false`. Diese
    /// Startmeldung ist kein Ergebnis; zählte sie mit, stünde jeder laufende Export als
    /// Fehlschlag ohne Fehlerobjekt im Protokoll.
    public func recordIfSuccessful(_ event: CloudKitSyncEventSnapshot?) {
        guard let event else { return }
        if !event.succeeded, event.endDate != nil, event.kind != .setup {
            recordFailure(event.failure ?? .unspecified)
        }
        guard let date = event.recordedSyncDate else { return }
        // B-743: VOR dem Datumsvergleich hochzählen. Ein zweiter erfolgreicher Import mit
        // derselben oder älterer Zeit ist trotzdem ein Ereignis — und genau der Fall, in dem
        // eine nachgelieferte Zeile ankommen kann.
        if event.kind == .import {
            importGeneration &+= 1
        }
        if let existing = lastSuccessfulSyncAt, date <= existing { return }
        lastSuccessfulSyncAt = date
        observedAccountID = currentAccountID
        clearFailure()
        guard let currentAccountID else { return }
        CloudKitLastSyncPersistence.set(date, accountID: currentAccountID, defaults: defaults)
    }

    /// `privacy: .public` ist hier zulässig, weil `summary` ausschließlich Fehlerdomänen und
    /// Fehlernummern enthält — siehe `CloudKitSyncFailureDetail`.
    private func recordFailure(_ failure: CloudKitSyncFailureDetail) {
        lastSyncFailure = failure
        cloudKitSyncLogger.error("CloudKit \(failure.summary, privacy: .public)")
    }

    private func clearFailure() {
        lastSyncFailure = nil
    }
}

public enum CloudKitAccountStatusLoader {
    public static func loadLive() async -> CloudKitAccountAvailability {
        await load(containerID: ModelContainerFactory.cloudKitContainerID)
    }

    public static func load(containerID: String) async -> CloudKitAccountAvailability {
        do {
            let status = try await CKContainer(identifier: containerID).accountStatus()
            return CloudKitAccountAvailability(status)
        } catch {
            return .unknown
        }
    }

    /// Opake Kennung des angemeldeten Kontos IN DIESEM Container — kein Name, keine Adresse,
    /// über Apps hinweg nicht verknüpfbar. CloudKit hält sie nach dem ersten Abruf vor, der
    /// Aufruf ist also nicht bei jedem Start eine Netzrunde. `nil` heißt „unbekannt".
    public static func loadLiveAccountIdentity() async -> String? {
        await loadAccountIdentity(containerID: ModelContainerFactory.cloudKitContainerID)
    }

    public static func loadAccountIdentity(containerID: String) async -> String? {
        do {
            return try await CKContainer(identifier: containerID).userRecordID().recordName
        } catch {
            return nil
        }
    }
}
