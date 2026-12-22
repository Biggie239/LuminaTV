import Foundation
import IPTVModels

/// **Das Ticket einer Stern-Geste** (B-908 P5b-2a, Plan §29.17.3 A5 und §29.21.6): Was beim synchronen Tipp auf dem
/// Hauptakteur galt und bis in den exklusiven Abschnitt des Repositories mitreist. Jede Identität wird dort **gegen
/// den Stand von jetzt** geprüft; weicht eine ab, schreibt der Tipp nichts und setzt keinen Zustand.
///
/// | Am Tipp festgehalten | Prüfung im Repository |
/// |---|---|
/// | Ursprung (Stream oder Verzeichniszeile), Kennung, Generationsmarker des Decks | frisches Deck in der Klammer: gleiche Kennung, gleicher Marker, Ursprung freies Mitglied |
/// | Absicht (`on`/`off`) | Mengenoperation, nie Umschalten: eine erfüllte Absicht ändert nichts |
/// | Sperrzähler der Kiste | Zähler gleich, danach Anmeldung mit demselben Zähler |
/// | Gate-Generation des Schreib-Öffners | offen und gleich; erneut unmittelbar vor dem Trichter |
/// | Reset-Epoche | gleich; danach Anmeldung bei `ActivityQuiesce` |
/// | Runde der Geste | jüngste (früh) und `accept` im Abschnitt (verbindlich) |
///
/// **Drei Ankerformen** (B-908 P5b-3a): Der Ursprung (`origin`) legt Art und Ankerform fest — Film (`.film`, Art `.vod`),
/// Xtream-Serie (`.series`, Art `.series`, Stream-Anker) und M3U-Serie (`.directory`, Verzeichnis-Anker). Ein Ursprung
/// ist nie eine Folge. Öffentlich seit P5b-2b (Aufrufer: der Titel-Stern).
public struct TitleFavoriteTicket: Sendable {
    public enum Intent: Sendable, Equatable {
        case on
        case off
    }

    /// Der Ursprung: die geöffnete Fassung der Seite (Film-Stream, Xtream-Serie oder Verzeichniszeile der M3U-Serie).
    let origin: TitleEntryRef
    /// Die Titel-Kennung des gezeigten Decks.
    let titleKey: String
    /// Der Generationsmarker der Klammer, aus der das gezeigte Deck stammt.
    let deckGeneration: UUID?
    let intent: Intent
    /// Die Sperrkiste und ihr Zähler zum Zeitpunkt des Tipps.
    let lockBox: ContentLockSnapshotBox
    let lockRevision: UInt64
    /// Die Generation des Schreib-Öffners (`TitleGroupingReleaseGate.snapshot.generation`) zum Zeitpunkt des Tipps.
    let gateGeneration: Int
    /// Die Reset-Epoche (`ActivityQuiesce.epoch`) zum Zeitpunkt des Tipps.
    let resetEpoch: UInt64
    let rounds: TitleFavoriteRounds
    let round: TitleFavoriteRounds.Round
    /// Die Wechsel-Epoche des Nutzerschalters (`TitleGroupingUserSetting.generation`), unter der die Aktion aufgebaut wurde (P7-4).
    let userGeneration: UInt64

    /// Die Quelle des Ursprungs (berechnet, nie eine zweite Eingabe).
    var sourceID: UUID { origin.sourceID }

    public init(
        origin: TitleEntryRef, titleKey: String, deckGeneration: UUID?, intent: Intent,
        lockBox: ContentLockSnapshotBox, lockRevision: UInt64, gateGeneration: Int, resetEpoch: UInt64,
        rounds: TitleFavoriteRounds, round: TitleFavoriteRounds.Round,
        userGeneration: UInt64
    ) {
        self.origin = origin
        self.titleKey = titleKey
        self.deckGeneration = deckGeneration
        self.intent = intent
        self.lockBox = lockBox
        self.lockRevision = lockRevision
        self.gateGeneration = gateGeneration
        self.resetEpoch = resetEpoch
        self.rounds = rounds
        self.round = round
        self.userGeneration = userGeneration
    }

    /// Der Film-Initialisierer (Signatur unverändert seit P5b-2a): Ursprung ist der Film-Stream.
    public init(
        sourceID: UUID, streamID: String, titleKey: String, deckGeneration: UUID?, intent: Intent,
        lockBox: ContentLockSnapshotBox, lockRevision: UInt64, gateGeneration: Int, resetEpoch: UInt64,
        rounds: TitleFavoriteRounds, round: TitleFavoriteRounds.Round, userGeneration: UInt64
    ) {
        self.init(
            origin: .film(sourceID: sourceID, streamID: streamID), titleKey: titleKey, deckGeneration: deckGeneration,
            intent: intent, lockBox: lockBox, lockRevision: lockRevision, gateGeneration: gateGeneration,
            resetEpoch: resetEpoch, rounds: rounds, round: round, userGeneration: userGeneration
        )
    }
}

/// Was ein Tipp bewirkt hat. Jede Ablehnung schreibt nichts und setzt keinen Zustand; die Anzeige folgt allein `@Query`.
public enum TitleFavoriteOutcome: Sendable, Equatable {
    /// Geschrieben: `on` hat eine neue Zeile angelegt, `off` alle Mitgliedszeilen gelöscht.
    case applied
    /// Die Absicht war schon erfüllt (`on` mit Mitglied, `off` ohne): nichts geändert, auch kein Nachstempeln.
    case unchanged
    case rejected(Rejection)

    public enum Rejection: Sendable, Equatable {
        /// Build-Gate oder Nutzerschalter zu, oder die Generation des Schreib-Öffners wich ab.
        case gate
        /// Ein Reset begann (Epoche ungleich) oder läuft (Sperre gesetzt).
        case reset
        /// Eine neuere Runde oder ein Fassungswechsel hat diese Geste entwertet.
        case round
        /// Der Sperrzähler wich ab oder ein Sperrwechsel steht an.
        case lockChanged
        /// „Alles gesperrt“: nichts ist frei.
        case lockEverything
        /// Kein Deck, anderer Marker, andere Kennung oder der Ursprung ist kein freies Mitglied mehr.
        case deck
    }
}
