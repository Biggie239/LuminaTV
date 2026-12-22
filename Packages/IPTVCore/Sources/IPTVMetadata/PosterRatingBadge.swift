import Foundation
import IPTVModels

/// B-783 — die Entscheidung, ob eine gespeicherte Wertung als Abzeichen auf einer Kachel taugt.
///
/// **Warum das eine eigene, geprüfte Regel ist und kein `if` in der Ansicht:** Die
/// Produktentscheidung zu diesem Abzeichen lautet ausdrücklich „nur bei einer echten Wertung des
/// Anbieters, sonst gar nicht". Im Konkurrenz-Screenshot, der den Punkt ausgelöst hat, trugen
/// neun von neun Kacheln „10.0" — ein Rückfallwert, der als Urteil auftrat. Genau diesen Fehler
/// kann man nur an einer Stelle verhindern, an der er auch prüfbar ist.
///
/// **Quelle seit B-822 PR 5a-2:** die Anbieter-Wertung der Katalogzeile
/// (`CachedChannel.providerRating`), nicht mehr TMDB. Der Alphabet-Entscheid (E10) steht in
/// `ProviderRating`: größer 0 bis 10, Komma gilt als Punkt, auf eine Nachkommastelle gerundet.
///
/// **Der Fall, um den es praktisch geht, ist die Null.** Anbieter senden `0` für jeden Titel, den
/// noch niemand bewertet hat — kein Sonderfall, sondern der Normalfall bei Nischentiteln. Aus der
/// Null würde ein sauber aussehendes „0.0", das nichts über den Film aussagt. Wo sie steht,
/// fehlt die Wertung.
public enum PosterRatingBadge {
    /// Der anzuzeigende Text — `nil` heißt **kein Abzeichen**, nicht „Abzeichen ohne Inhalt".
    ///
    /// Abgelehnt wird: kein Wert, leerer Wert, Text, null oder darunter (auch nach Rundung) und
    /// über 10. Ein gültiger Wert erscheint immer mit einer Nachkommastelle, mehr werden
    /// kaufmännisch gerundet (`"8"` wird `"8.0"`, `"7,5"` wird `"7.5"`, `"7.335"` wird `"7.3"`).
    public static func text(for rating: String?) -> String? {
        ProviderRating.normalized(rating)
    }
}
