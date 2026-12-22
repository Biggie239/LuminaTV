import Foundation

/// Draht-Nachrichten der Kopplung (B-520). Nur `encoded()/decoded(from:)` — die Zerlegung des
/// TCP-Byte-Stroms in Nachrichten ist NICHT Aufgabe dieses Typs (W1): `PairingChannel.send/receive`
/// arbeiten bereits auf ganzen Nachrichten, das Byte-Framing passiert ausschließlich innerhalb von
/// `NetworkPairingTransport` über `LengthPrefixFraming`.
public enum PairingMessage: Sendable, Equatable {
    /// TV → iPhone: welche `sourceID`s ihr fehlen. `sessionID` läuft mit (O1) — das iPhone prüft sie
    /// gegen die aus dem gescannten QR (`PairingSessionError.sessionMismatch`). Threat-Model-Notiz
    /// (Klartext, bewusst) siehe `PairingProtocol.swift`.
    case need(sourceIDs: [UUID], sessionID: UUID)
    /// iPhone → TV: kryptografisch authentifizierter Beleg, dass der Sender den QR gescannt hat
    /// (**Sicherheits-Audit** — vorher `case ack(sessionID: UUID)`, ein reines Echo der im
    /// Klartext übertragenen `.need`-`sessionID`, s. `PairingProtocol`). `senderPublicKey`/`tag`
    /// stammen aus `PairingCrypto.authenticateControl(kind: .ack, ...)`: ein frisches ephemeres
    /// X25519-Schlüsselpaar plus ein HMAC über Version+Sitzungs-ID+Kind, abgeleitet aus
    /// ECDH(senderPriv, receiverPub) — `receiverPub` steckt AUSSCHLIESSLICH im QR
    /// (`QRHandshakeInfo.receiverPublicKey`) und geht nie über den Draht. Ein Gerät ohne QR-Scan kann
    /// den HKDF-Schlüssel nicht bilden und damit keinen gültigen Tag berechnen (s.
    /// `PairingCrypto.authenticateControl`/`verifyControl`).
    ///
    /// Schließt zwei DoS-Lücken der vorherigen Klartext-`.ack`: (1) **Teardown** — ein Fremdgerät im
    /// selben LAN konnte die im Klartext übertragene `.need`-`sessionID` echoen, den Phase-1-Check
    /// bestehen und anschließend mit `.declined` die Sitzung beenden, BEVOR das echte iPhone
    /// antwortet (Teardown-DoS + irreführende „Am iPhone abgebrochen"-Meldung). (2) **Slot-Belegung**
    /// — dasselbe Echo plus anschließendes Schweigen belegte einen Verhandlungs-Slot bis zum
    /// `perConnectionTimeout`. Beides erforderte nur Lesen von `.need`, nie den QR selbst — jetzt
    /// scheitert ein gefälschtes `.ack` bereits an `PairingCrypto.verifyControl` (Phase 1), die
    /// Verbindung wird wie Müll übersprungen, die echte Sitzung läuft ungestört weiter (s.
    /// `ReceiverCoordinator.negotiate`). Erst NACH einem gültigen `.ack` wartet die TV ohne kurzes
    /// Zeitlimit (nur noch bis zur Gesamt-Deadline) auf `.sealed`/`.declined` — davor hätte jemand,
    /// der länger als `perConnectionTimeout` zum Lesen/Tippen braucht, die Kopplung nie schaffen
    /// können.
    ///
    /// **Restrisiko (bewusst nicht gelöst, User-Scope Basis OHNE Per-Connection-Nonce):** ein AKTIVER
    /// On-Path-Angreifer, der ein echtes `.ack` mitschneidet und exakt wiedereinspielt (Replay), bevor
    /// das echte iPhone selbst antwortet, würde ebenfalls Phase 1 bestehen — dieses deutlich engere
    /// Restrisiko (aktives Mitsniffen im selben LAN-Segment nötig, kein bloßes Lauschen auf `.need`)
    /// bliebe nur mit einem zusätzlichen Per-Connection-Nonce im Tag-Kontext schließbar (bewusste
    /// Kann-Härtung, nicht Teil dieses Fixes).
    case ack(senderPublicKey: Data, tag: Data)
    /// iPhone → TV: die versiegelte `PairingPayload`.
    case sealed(senderPublicKey: Data, sessionID: UUID, ciphertext: Data)
    /// iPhone → TV: Nutzer hat die Übertragung am iPhone abgelehnt (W5) — beendet die Sitzung
    /// sauber statt sie bis zum Timeout offen zu lassen. Trägt seit dem W2-Fix die `sessionID` mit
    /// (wie `.need`/`.sealed`) — die Kopplung läuft VOR der Verschlüsselung unauthentifiziert;
    /// ohne diese Prüfung könnte JEDES Gerät im selben LAN mit einem `.declined` für eine fremde
    /// `sessionID` eine laufende Kopplungs-Sitzung beenden, die es selbst nie gestartet hat.
    case declined(sessionID: UUID)
    /// TV → iPhone (B-525 Task 6, additiv zu B-520/v1): fordert einen DRAFT für eine der
    /// genannten `PairingDraftKind`s an — NICHT eine bestehende `sourceID` wie `.need`, Drafts
    /// übertragen einen NEUEN Inhalt, keine Zuordnung zu Bestehendem. `kinds` ist eine MENGE, weil
    /// die Typ-Wahl-Karte „Vom iPhone übertragen" (3a) noch nicht weiß, ob das iPhone M3U oder
    /// Xtream sendet — der kind-gebundene Karten-Weg (3b/4b) und der TMDB-Weg (5e) fordern dagegen
    /// je eine einzelne, feste Kind (Singleton-Menge) an. Läuft AUSSCHLIESSLICH über v2-Sitzungen
    /// (`QRHandshakeInfo.version == PairingProtocol.draftVersion`); v1-Sitzungen kennen dieses Case
    /// nie, `.need` bleibt für sie der einzige erste Nachrichtentyp — rein additiv, `.need` selbst
    /// bleibt unverändert.
    case needDraft(kinds: Set<PairingDraftKind>, sessionID: UUID)

    private enum CodingKeys: String, CodingKey {
        case tag, sourceIDs, sessionID, senderPublicKey, ciphertext
        /// Eigener Schlüssel für den HMAC-Tag von `.ack` — bewusst NICHT `tag` (das ist
        /// bereits der Enum-Case-Diskriminator, s. `Tag` unten).
        case authTag
        /// B-525 Task 6 (additiv): Nutzlast von `.needDraft`.
        case kinds
    }
    private enum Tag: String, Codable { case need, ack, sealed, declined, needDraft }
}

extension PairingMessage: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Tag.self, forKey: .tag) {
        case .need:
            self = .need(
                sourceIDs: try container.decode([UUID].self, forKey: .sourceIDs),
                sessionID: try container.decode(UUID.self, forKey: .sessionID)
            )
        case .ack:
            self = .ack(
                senderPublicKey: try container.decode(Data.self, forKey: .senderPublicKey),
                tag: try container.decode(Data.self, forKey: .authTag)
            )
        case .sealed:
            self = .sealed(
                senderPublicKey: try container.decode(Data.self, forKey: .senderPublicKey),
                sessionID: try container.decode(UUID.self, forKey: .sessionID),
                ciphertext: try container.decode(Data.self, forKey: .ciphertext)
            )
        case .declined:
            self = .declined(sessionID: try container.decode(UUID.self, forKey: .sessionID))
        case .needDraft:
            self = .needDraft(
                kinds: try container.decode(Set<PairingDraftKind>.self, forKey: .kinds),
                sessionID: try container.decode(UUID.self, forKey: .sessionID)
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .need(let sourceIDs, let sessionID):
            try container.encode(Tag.need, forKey: .tag)
            try container.encode(sourceIDs, forKey: .sourceIDs)
            try container.encode(sessionID, forKey: .sessionID)
        case .ack(let senderPublicKey, let tag):
            try container.encode(Tag.ack, forKey: .tag)
            try container.encode(senderPublicKey, forKey: .senderPublicKey)
            try container.encode(tag, forKey: .authTag)
        case .sealed(let senderPublicKey, let sessionID, let ciphertext):
            try container.encode(Tag.sealed, forKey: .tag)
            try container.encode(senderPublicKey, forKey: .senderPublicKey)
            try container.encode(sessionID, forKey: .sessionID)
            try container.encode(ciphertext, forKey: .ciphertext)
        case .declined(let sessionID):
            try container.encode(Tag.declined, forKey: .tag)
            try container.encode(sessionID, forKey: .sessionID)
        case .needDraft(let kinds, let sessionID):
            try container.encode(Tag.needDraft, forKey: .tag)
            try container.encode(kinds, forKey: .kinds)
            try container.encode(sessionID, forKey: .sessionID)
        }
    }

    public func encoded() throws -> Data { try JSONEncoder().encode(self) }
    public static func decoded(from data: Data) throws -> PairingMessage {
        try JSONDecoder().decode(PairingMessage.self, from: data)
    }
}
