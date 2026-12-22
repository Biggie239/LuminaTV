import Foundation

/// Gemeinsame Konstanten der lokalen QR-Kopplung (B-520). Version wandert als Associated Data in die
/// AEAD-Versiegelung, damit ältere/fremde Protokolle nicht still entschlüsseln.
///
/// **Threat-Model-Notiz (O1):** Die `.need`-Nachricht (siehe `PairingMessage.swift`, späterer Task)
/// läuft bewusst im KLARTEXT — sie verrät nur, welche `sourceID`s der Apple TV lokal fehlen, keine
/// Secrets. Akzeptierte Design-Entscheidung; die einzige AEAD-verschlüsselte Nachricht ist `.sealed`.
public enum PairingProtocol {
    public static let version: UInt8 = 1
    /// B-525 Task 6 (additiv): Version für Draft-Sitzungen (neue Quelle/TMDB-Key statt Secret zu
    /// einer BESTEHENDEN `sourceID`). Eigenständiger Wert statt einer Erhöhung von `version` —
    /// klassische Sitzungen bleiben dadurch für immer `1`, ein alter Client (der nur `version`
    /// kennt) lehnt einen `draftVersion`-QR automatisch als `.unsupportedVersion` ab (s.
    /// `QRHandshakeInfo.decoded(from:acceptedVersions:)`), ohne dass dafür je etwas an `version`
    /// selbst geändert werden musste.
    public static let draftVersion: UInt8 = 2
    /// B-909 PR 4 (additiv): Version der **Schlüssel-Sitzung** (MDBList-Schlüssel vom iPhone auf den
    /// Apple TV). Eigener Wert statt `draftVersion`, weil ein iPhone mit der Vorgängerfassung die
    /// unbekannte Art `.mdblistKey` schon beim Dekodieren der `.needDraft`-Nachricht nicht lesen kann und
    /// „Übertragung fehlgeschlagen. Bitte erneut versuchen." zeigte — Wiederholen hülfe nie. Ein QR dieser
    /// Fassung wird dagegen von der Vorgängerfassung als `.unsupportedVersion(3)` erkannt und führt zum
    /// vorhandenen Hinweis „LuminaTV auf beiden Geräten aktualisieren“. Quellen-Sitzungen bleiben bei
    /// `draftVersion`. Die Fassung fließt wie bei den anderen in Schlüsselableitung, AEAD-Zusatzdaten und
    /// Kontroll-Tag ein (`PairingCrypto`): Eine Nutzlast der Schlüssel-Sitzung lässt sich nie als Quellen-
    /// Sitzung öffnen und umgekehrt.
    public static let keyVersion: UInt8 = 3
    /// Die QR-Fassungen, die das iPhone beim Scannen annimmt (klassisch, Quelle, Schlüssel).
    public static let scannableVersions: Set<UInt8> = [version, draftVersion, keyVersion]
    /// Bonjour-Diensttyp; muss in beide Info.plists unter `NSBonjourServices`.
    public static let bonjourServiceType = "_luminatvpair._tcp"
    /// W3: Lebensdauer EINER Kopplungssitzung am Apple TV — die Gesamt-Deadline, die beide
    /// Empfänger-Einstiege (`CredentialPairingReceiveView`, `TVPairingEntryCard`) an
    /// `ReceiverCoordinator.run`/`runDraft` übergeben.
    ///
    /// **B-691 — warum der Wert hier steht und nicht an den Aufrufstellen:** Er stand zuvor als
    /// nackte `60` an beiden Aufrufstellen, und fünf erklärende Textstellen wiederholten ihn in
    /// Worten. Als die Frist am 2026-07-18 von 120 s auf 60 s gedrosselt wurde, zogen die beiden
    /// Zahlen mit, die fünf Texte nicht — die Doku behauptete danach über einen Monat lang die
    /// doppelte Zeit. Ein Wert, der an sieben Stellen wiederholt wird, driftet zwangsläufig
    /// auseinander; deshalb liegt er jetzt einmal hier, und die Erklärungen nennen den Namen statt
    /// einer Zahl.
    ///
    /// Der Wert ist bewusst Produktpolitik und KEIN Vorgabewert von `ReceiverCoordinator`: Der
    /// Koordinator bekommt seine Deadline weiterhin als Parameter, damit Tests kurze Fristen setzen
    /// können, ohne diese Konstante anzufassen.
    public static let sessionDuration: TimeInterval = 60
}
