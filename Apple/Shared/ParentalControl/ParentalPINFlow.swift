import SwiftUI
import IPTVSync

/// Wofür das PIN-Blatt geöffnet wird (B-876 PR 4). Reine Werte ohne Oberfläche, damit Schrittfolge
/// und Meldungen ohne Hosting getestet werden können.
enum ParentalPINMode: Equatable {
    /// PIN eingeben, um zu entsperren (Einstellungen-Tor, Jugendschutz-Seite).
    case unlock
    /// Erste PIN einrichten: zweimal eingeben.
    case setUp
    /// Alte PIN, dann neue PIN zweimal.
    case change
    /// Alte PIN genügt; die Sperrliste bleibt.
    case remove
    /// „PIN vergessen?": Gerätecode oder Face ID, dann sofort eine neue PIN zweimal.
    case forgot

    var steps: [ParentalPINStep] {
        switch self {
        case .unlock, .remove: [.current]
        case .setUp: [.new, .confirm]
        case .change: [.current, .new, .confirm]
        case .forgot: [.authenticate, .new, .confirm]
        }
    }
}

extension ParentalPINMode: Identifiable {
    var id: String {
        switch self {
        case .unlock: "unlock"
        case .setUp: "setUp"
        case .change: "change"
        case .remove: "remove"
        case .forgot: "forgot"
        }
    }
}

enum ParentalPINStep: Equatable {
    /// Geräteprüfung (nur „PIN vergessen?").
    case authenticate
    /// Die bestehende PIN.
    case current
    case new
    case confirm
}

extension ParentalPINMode {
    /// Wofür der Modus eine neue PIN festlegt; `nil`, wo keine festgelegt wird.
    var newPINPurpose: ParentalNewPINPurpose? {
        switch self {
        case .setUp: .setUp
        case .change: .change
        case .forgot: .replace
        case .unlock, .remove: nil
        }
    }

    /// Bietet der Schritt Face ID bzw. Touch ID an? Nur beim Entsperren (Nachtrag 2026-11-18) — Ändern,
    /// Entfernen und Festlegen bleiben reine PIN-Wege.
    func offersBiometricUnlock(at step: ParentalPINStep) -> Bool {
        self == .unlock && step == .current
    }

    /// Zeigt der Schritt „PIN vergessen?" an? Nur dort, wo eine bestehende PIN verlangt wird.
    func offersForgottenPIN(at step: ParentalPINStep) -> Bool {
        step == .current && self != .forgot
    }
}

/// Eingabe des PIN-Felds. Das Systemfeld (`SecureField`, Ziffernblock) liefert beliebigen Text —
/// auch eine Hardware-Tastatur oder Einfügen —, also wird er auf bis zu vier ASCII-Ziffern gekürzt.
enum ParentalPINEntry {
    static func sanitized(_ raw: String) -> String {
        String(raw.unicodeScalars.filter { $0.value >= 0x30 && $0.value <= 0x39 }.prefix(ParentalPIN.length)
            .map(Character.init))
    }
}

/// Fehlertexte des PIN-Blatts. Jede Meldung ist **Text** und wird zusätzlich angesagt — nie nur Farbe.
enum ParentalPINMessage: Equatable {
    case wrongPIN(remainingFreeAttempts: Int)
    /// Falsch, und es beginnt eine Wartezeit (der Zähler steht darunter).
    case wrongPINWait
    case mismatch
    case noPIN
    case storeUnreadable
    case storeFailure
    /// Einrichten abgebrochen, weil die Sperrliste unlesbar ist oder von einer neueren Version stammt (B-922).
    case lockListUnavailable
    case passcodeRequired
    case deviceOwnerFailed
    case deviceOwnerUnavailable
    case notAuthorized
    /// Die Freigabe der alten PIN ist erloschen (Hintergrund, Abbruch).
    case authorizationLapsed
    /// Face ID bzw. Touch ID hat nicht erkannt; die PIN bleibt der Weg.
    case biometricsFailed(DeviceBiometryKind)

    /// `nil`, wenn nichts zu melden ist (`.verified`) oder die Wartezeit selbst es zeigt.
    init?(_ outcome: ParentalVerifyOutcome) {
        switch outcome {
        case .verified, .waiting, .notAvailable: return nil
        case .wrong(let free, let wait): self = wait == nil ? .wrongPIN(remainingFreeAttempts: free) : .wrongPINWait
        case .noPIN: self = .noPIN
        case .storeUnreadable: self = .storeUnreadable
        }
    }

    var text: String {
        switch self {
        case .wrongPIN(let free):
            CountedText.pinAttemptsLeft(free)
        case .wrongPINWait:
            String(localized: "Falsche PIN.")
        case .mismatch:
            String(localized: "Die beiden PINs stimmen nicht überein. Bitte beginne noch einmal.")
        case .noPIN:
            String(localized: "Es ist keine PIN eingerichtet.")
        case .storeUnreadable:
            String(localized: "Der Schlüsselbund antwortet gerade nicht. Versuche es später erneut.")
        case .storeFailure:
            String(localized: "Die PIN konnte nicht gespeichert werden. Versuche es noch einmal.")
        case .lockListUnavailable:
            String(localized: """
                Die PIN wurde nicht eingerichtet: Die Sperrliste ist unlesbar oder stammt von einer neueren \
                App-Version. Aktualisiere die App oder versuche es später erneut.
                """)
        case .passcodeRequired:
            String(localized: "Dieses Gerät hat keinen Gerätecode. Lege zuerst einen in den iOS-Einstellungen fest.")
        case .deviceOwnerFailed:
            String(localized: "Gerätecode oder Face ID wurden nicht bestätigt.")
        case .deviceOwnerUnavailable:
            String(localized: "Dieses Gerät hat keinen Gerätecode. Ohne ihn lässt sich die PIN hier nicht zurücksetzen.")
        case .notAuthorized:
            String(localized: "Die Bestätigung ist abgelaufen. Bitte bestätige noch einmal mit Gerätecode oder Face ID.")
        case .authorizationLapsed:
            String(localized: "Die Freigabe ist abgelaufen. Bitte gib deine aktuelle PIN noch einmal ein.")
        case .biometricsFailed(.touchID):
            String(localized: "Touch ID hat dich nicht erkannt. Gib deine PIN ein.")
        case .biometricsFailed:
            String(localized: "Face ID hat dich nicht erkannt. Gib deine PIN ein.")
        }
    }
}

/// Überschrift und Hilfetext je Schritt.
enum ParentalPINCopy {
    static func title(mode: ParentalPINMode, step: ParentalPINStep) -> LocalizedStringResource {
        switch (mode, step) {
        case (.remove, _): "PIN entfernen"
        case (.unlock, _): "PIN eingeben"
        case (.setUp, .new): "PIN festlegen"
        case (.setUp, _): "PIN bestätigen"
        case (.change, .current): "Aktuelle PIN"
        case (.change, .new): "Neue PIN"
        case (.change, _): "Neue PIN bestätigen"
        case (.forgot, .authenticate): "PIN vergessen?"
        case (.forgot, .new): "Neue PIN festlegen"
        case (.forgot, _): "Neue PIN bestätigen"
        }
    }

    static func hint(mode: ParentalPINMode, step: ParentalPINStep) -> LocalizedStringResource {
        switch (mode, step) {
        case (.remove, _): "Gib zur Bestätigung deine aktuelle PIN ein. Deine Sperrliste bleibt erhalten."
        case (.unlock, _): "Gib deine vierstellige Jugendschutz-PIN ein."
        case (.setUp, .new): "Wähle eine vierstellige PIN."
        case (.setUp, _): "Gib die PIN zur Kontrolle noch einmal ein."
        case (.change, .current): "Gib zuerst deine aktuelle PIN ein."
        case (.change, .new): "Wähle eine neue vierstellige PIN."
        case (.change, _): "Gib die neue PIN zur Kontrolle noch einmal ein."
        case (.forgot, .authenticate): "Bestätige mit Face ID oder deinem Gerätecode, um eine neue PIN festzulegen."
        case (.forgot, .new): "Deine alte PIN gilt, bis die neue gespeichert ist. Deine Sperrliste bleibt erhalten."
        case (.forgot, _): "Gib die neue PIN zur Kontrolle noch einmal ein."
        }
    }
}

/// Was das Blatt mit einer Feldänderung tut. Reine Entscheidung, damit der Arbeits-Pfad ohne Hosting
/// prüfbar ist: Während das Modell arbeitet, wird **jede** Eingabe sofort verworfen — sie bleibt
/// weder im Zustand liegen noch wartet sie auf später.
enum ParentalPINEntryDecision {
    /// Feldinhalt ersetzen (gekürzt oder geleert).
    case replace(String)
    /// Vier gültige Ziffern: Feld leeren und an das Modell reichen.
    case submit(ParentalPIN)
    /// Noch nicht vollständig; nichts zu tun.
    case keep

    init(raw: String, isWorking: Bool) {
        if isWorking {
            self = raw.isEmpty ? .keep : .replace("")
            return
        }
        let clean = ParentalPINEntry.sanitized(raw)
        if clean != raw {
            self = .replace(clean)
        } else if clean.count == ParentalPIN.length, let pin = ParentalPIN(clean) {
            self = .submit(pin)
        } else {
            self = .keep
        }
    }
}

/// Nächster Schritt des Blatts nach einer Modellantwort. Bildet den Modellvertrag ab: Nach der
/// Bestätigung ist der Kandidat **immer** verbraucht, also beginnt jede Wiederholung wieder bei der
/// ersten neuen Eingabe; eine erloschene Freigabe führt zurück zum passenden Nachweis.
enum ParentalPINTransition: Equatable {
    case finish
    case step(ParentalPINStep, message: ParentalPINMessage?)

    static func afterConfirm(_ outcome: ParentalSetupOutcome, mode: ParentalPINMode) -> Self {
        switch outcome {
        case .saved: .finish
        case .mismatch: .step(.new, message: .mismatch)
        case .passcodeRequired: .step(.new, message: .passcodeRequired)
        case .storeFailure: .step(.new, message: .storeFailure)
        case .lockListUnavailable: .step(.new, message: .lockListUnavailable)
        case .notAllowed: afterLapse(mode: mode)
        }
    }

    /// Freigabe oder Kandidat sind erloschen (Hintergrund, Abbruch).
    static func afterLapse(mode: ParentalPINMode) -> Self {
        switch mode {
        case .forgot: .step(.authenticate, message: .notAuthorized)
        case .change: .step(.current, message: .authorizationLapsed)
        // Die Ersteinrichtung braucht keinen Nachweis: Sie beginnt wieder mit der ersten Eingabe.
        case .setUp: .step(.new, message: .storeFailure)
        case .unlock, .remove: .step(mode.steps[0], message: .storeFailure)
        }
    }
}

/// Stand der Biometrie im PIN-Blatt (Nachtrag 2026-11-18). Solange er nicht `settled` ist, bekommt das
/// PIN-Feld keinen Fokus — sonst spränge die Tastatur hinter dem Face-ID-Dialog auf.
enum ParentalBiometricPhase: Equatable {
    /// Es wird noch abgefragt, ob Biometrie eingerichtet ist.
    case pending
    /// Der Systemdialog läuft.
    case prompting
    /// Nichts (mehr) offen: PIN-Feld ist dran.
    case settled
}

extension DeviceBiometryKind {
    /// Knopf „Mit Face ID entsperren" bzw. „Mit Touch ID entsperren"; `nil` ohne Biometrie.
    var unlockButtonTitle: LocalizedStringKey? {
        switch self {
        case .faceID: "Mit Face ID entsperren"
        case .touchID: "Mit Touch ID entsperren"
        case .none: nil
        }
    }

    var systemImage: String {
        self == .touchID ? "touchid" : "faceid"
    }
}
