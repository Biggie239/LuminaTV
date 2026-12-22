import Foundation

/// **Der Serienkontext der Detailseite für den Player** (B-907 PR 5b, R2): die IMDb-Nummer der **Serie**, wenn die
/// Seite sie verbindlich kennt, sonst `nil`. Die Seite schreibt sie an genau einer Stelle
/// (`.onChange(of: SeriesSegmentContextRule.imdbID(…), initial: true)`); der Player liest sie synchron, wenn eine
/// Folge startet (`EpisodeSegmentsAccess.seriesIMDbID`). Wer „Abspielen“ tippt, bevor das verbindliche
/// TMDB-Ergebnis da ist, bekommt den Knopf also erst ab der nächsten Folge — und nie eine vorläufige Zuordnung.
///
/// Die Seiten bekommen den **Dienst nie**; sie schreiben nur diese Nummer. `nil` heißt „Start ohne Kontext“:
/// Der Dienst liest dann nur den Speicher und geht nie ins Netz.
@MainActor
final class SeriesSegmentContext {
    var imdbID: String?
}

/// Wann eine Detailseite eine IMDb-Nummer an den Player weitergibt (Grenzliste Zeile 15). Nur ein **verbindliches**
/// Ergebnis (`isBinding`, nicht die vorläufige lokale Lesung) mit **vertrauenswürdiger** Zuordnung zählt; ein
/// schwacher Treffer, ein vorläufiger Treffer und ein Treffer ohne IMDb-Nummer liefern `nil`.
enum SeriesSegmentContextRule {
    static func imdbID(for state: SeriesTMDBState?, isBinding: Bool) -> String? {
        guard isBinding, let state, state.match.quality == .trusted else { return nil }
        return state.match.details.imdbID
    }

    /// Welchen Kontext ein Player übernimmt (Grenzliste Zeile 3): bei der **Rückkehr aus Bild-in-Bild** keinen.
    /// Dort hat der Start seine Netzberechtigung schon verbraucht; der Player liest nur den Speicher.
    @MainActor
    static func carried(_ context: SeriesSegmentContext?, isRestoringFromPiP: Bool) -> SeriesSegmentContext? {
        isRestoringFromPiP ? nil : context
    }
}
