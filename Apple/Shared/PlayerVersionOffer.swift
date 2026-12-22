import Foundation
import IPTVModels

/// **Das Angebot „Andere Fassung wählen“, das eine Detailseite dem Player mitgibt** (B-908 P4e-2, Plan §28.3).
///
/// Es gehört der Seite, nicht dem Player-Inhalt: Die Seite baut es bei jeder Darstellung neu und nur, solange ihre
/// Fassungsdarstellung von jetzt besteht (mindestens eine weitere freie Fassung). Verliert sie die Alternative bei
/// offener Fehleransicht (Sperre, Katalogwechsel, Debug-Tor), liefert sie `nil`, und der Knopf verschwindet (A5).
/// Ohne Wert (`nil`, Vorgabe aller anderen Aufrufer) ist der Player wörtlich der bisherige.
struct PlayerVersionOffer {
    /// Was der Player beim Druck festhält, **bevor** die Seite ihn schließt (A6): die Nummern der Folge, deren Wiedergabe
    /// scheiterte. Beim Autoplay ist das die Folge, die gerade läuft, nicht die gestartete. `nil` bei Filmen und
    /// Folgen ohne beide Nummern.
    struct Failed: Equatable, Sendable {
        let episode: EpisodeNumbering?
    }

    /// Der Druck (synchron): Die Seite reserviert ihr Ticket und schließt den Player.
    let choose: (Failed) -> Void
}
