import Foundation

/// Welches Bild eine Downloads-Zeile zeigt (B-677).
///
/// **Warum das eine eigene, reine Funktion ist und nicht drei `??` in einer View:** Die Reihenfolge
/// ist keine Geschmacksfrage, sondern eine bereits teuer bezahlte Entscheidung. Sie stammt aus dem
/// Weiterschauen-Pfad (`HomeScreen+ContinueWatching.swift`), wo sie über B-584 und B-544 in ihre
/// heutige Form gekommen ist. Hier wiederholt sie sich für eine zweite Liste — und eine Regel, die
/// an zwei Orten gelten soll, gehört an einen Ort, an dem man sie prüfen kann.
///
/// **Der Schnappschuss eines Downloads trägt selbst kein Bild** (`DownloadSnapshot`): Er kennt
/// Kennung, Quelle, Art und Titel. Die Kandidaten unten muss der Aufrufer deshalb erst beschaffen —
/// aus dem Katalog-Zwischenspeicher und aus dem Artwork-Cache. Diese Funktion entscheidet nur,
/// welcher gewinnt.
public enum DownloadArtworkPlan {
    /// Die Adresse des anzuzeigenden Bildes, oder `nil` für die Platzhalter-Fläche.
    ///
    /// - Parameters:
    ///   - hasSeriesTitle: Ob die Zeile eine **Serienfolge** ist, also ein Serientitel vorliegt.
    ///     Das ist die Weiche, nicht der Titel selbst.
    ///   - seriesPosterURL: TMDB-Treffer, nachgeschlagen über den **Serientitel**. Nur bei einer
    ///     Folge gefüllt — das Bild einer Folge hängt an der Serie, nicht an der Folge.
    ///   - channelPosterURL: TMDB-Treffer, nachgeschlagen über den **Katalog-Eintrag**. Gilt nur
    ///     für Filme; bei einer Folge wird er bewusst nicht befragt. **Er ist leer, sobald der
    ///     Katalog-Eintrag ein eigenes Anbieterbild hat** — siehe unten.
    ///   - channelLogoURL: Anbieterbild aus dem Katalog-Eintrag.
    ///
    /// **Die Weiche ist der Kern (B-584-Lehre):** Bei einer Folge darf ausschließlich der
    /// Serien-Nachschlag zählen. Fragte man stattdessen den Katalog-Eintrag der Folge, käme bei
    /// M3U-Sammlungen häufig ein Standbild aus genau dieser Folge zurück — und ein Standbild
    /// verdrängte dann das richtige Serien-Cover. Genau dieser Fehler ist im Weiterschauen-Pfad
    /// schon einmal auf dem Gerät aufgeschlagen.
    ///
    /// **Zum Anbieterbild, und hier stand vorher eine zu große Zusage**. Formuliert
    /// war „der Rückfall, nie der Sieger" — als wäre ein angereichertes Plakat immer die erste
    /// Wahl. Das stimmt nur für **Folgen**. Bei **Filmen** fragt die App TMDB von vornherein gar
    /// nicht erst, wenn der Katalog-Eintrag ein eigenes Bild mitbringt; `channelPosterURL` ist
    /// dann konstruktiv leer, und das Anbieterbild gewinnt — nicht durch diese Reihenfolge,
    /// sondern weil es keinen Gegenkandidaten gibt.
    ///
    /// Das ist **app-weit so entschieden** und keine Eigenheit der Downloads-Liste: „TMDB bleibt
    /// Master-Opt-in und ergänzt provider-first ausschließlich fehlende Werte" (`Design.md`).
    /// Start-Reihen, Raster, Suche und Favoriten verhalten sich identisch — eine Downloads-Liste,
    /// die hier ausschert, wäre eine Produktentscheidung, keine Fehlerkorrektur.
    ///
    /// Die Ordnung unten bleibt trotzdem richtig und wird bewusst geprüft: Sie ist die Regel für
    /// den Fall, dass beide Kandidaten je gleichzeitig vorliegen.
    public static func posterURL(
        hasSeriesTitle: Bool,
        seriesPosterURL: String?,
        channelPosterURL: String?,
        channelLogoURL: String?
    ) -> String? {
        let enrichedPosterURL = hasSeriesTitle ? seriesPosterURL : channelPosterURL
        return nonEmpty(enrichedPosterURL) ?? nonEmpty(channelLogoURL)
    }

    /// **Das Bild, das die Zeile zeigt:** die lokale Datei vor der Netzadresse (B-677 Teil B). Eine Adresse, die gerade
    /// nichts liefert, zählt auf **beiden** Wegen nicht (B-753); eine defekte Datei gibt den Platz an das Netzbild ab.
    public static func firstUsable(local: String?, remote: String?, isUnavailable: (String) -> Bool) -> String? {
        [local, remote].lazy.compactMap(nonEmpty).first { !isUnavailable($0) }
    }

    /// **Welches Anbieterbild eine Zeile bekommt, wenn sie selbst keines festgehalten hat** (B-696).
    ///
    /// Der Nachtrag auf der Serienseite rekonstruierte die Entscheidung des Anlege-Moments bisher
    /// allein aus dem Schnappschuss der Zeile. Zeilen aus der Zeit vor B-695 haben dort aber gar
    /// kein Anbieterbild — und für eine Xtream-Folge ist die Serienseite der einzige Ort im
    /// System, der es kennt: Die Downloads-Liste darf den Katalog für Folgen bewusst nicht
    /// befragen, weil die Folgennummern aus einem fremden Nummernraum stammen. Ohne diesen
    /// Rückfall bliebe eine solche Zeile ohne TMDB-Treffer dauerhaft beim Platzhalter.
    ///
    /// **Der Wert der Zeile gewinnt**, denn er ist die Wahl ihres eigenen Anlege-Moments und bei
    /// M3U folgengenau. Der Wert der Seite füllt nur die Lücke. Beide sind Anbieterbilder — eine
    /// TMDB-Adresse kommt hier nie an; die läuft weiterhin ausschließlich über `seriesPosterURL`
    /// und bleibt damit an das Opt-in gebunden (B-695).
    public static func providerArtworkCandidate(rowValue: String?, pageValue: String?) -> String? {
        nonEmpty(rowValue) ?? nonEmpty(pageValue)
    }

    /// Eine leere Zeichenkette ist keine Adresse. Sie kommt aus Anbieterdaten häufiger vor als
    /// `nil` und würde als „Bild vorhanden" durchgehen — die Zeile zeigte dann eine leere Fläche
    /// statt des Platzhalters.
    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return value
    }
}
