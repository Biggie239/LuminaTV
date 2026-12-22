import Foundation

/// B-533 ② (Task 5, Spec 8d): HD-Namens-Heuristik für den Filter-Chip der LiveTV-Senderliste.
/// Es gibt kein Metadaten-Feld für die Auflösung (weder M3U noch Xtream liefern eine — Design-
/// Entscheid „HD-Filter ist eine Namens-Heuristik", `2026-07-18-b533-2-kategorien-grids-spec.md`):
/// diese reine Funktion erkennt HD/FHD/UHD/4K stattdessen im Sendernamen. Eigenes, schmales
/// Vokabular statt eines simplen `String.contains` — ein Teilstring-Treffer inmitten eines anderen
/// Worts ("HDE TV", "Kahd", "4Kids") ist KEIN Qualitäts-Tag (Muster `CategoryLanguageTagger`:
/// dieselbe Wortgrenzen-Falle wie bei Sprachcodes, hier fürs Bild-Format-Vokabular).
///
/// Wortgrenzen kommen aus einer Trenner-Zerlegung (Leerraum sowie die üblichen Anbieter-
/// Begrenzer `| - ( ) [ ] : +`) statt eines reinen Leerraum-Splits — Anbieter schreiben die Marke
/// gelegentlich ohne Leerzeichen an den Sendernamen angehängt ("Pro7-HD", "Sky(UHD)") ODER hängen
/// ein trailing „+" an ("RTL HD+", "ProSieben HD+", "Sky UHD+") — `+` zählt
/// hier NICHT als Teil der Marke, sondern schneidet sie als eigenes (leeres) Folge-Token ab, sodass
/// "HD+" exakt auf das Token "HD" reduziert wird. Vergleich groß-/kleinschreibungs-unabhängig
/// (`uppercased()`), da Anbieter-Playlists uneinheitlich sind.
public enum ChannelQualityBadge {
    /// Bekannte Bild-Qualitäts-Tags (bereits normalisiert, GROSSBUCHSTABEN).
    private static let qualityTokens: Set<String> = ["HD", "FHD", "UHD", "4K"]

    /// Trenner, an denen ein Sendername in Tokens zerlegt wird (Muster
    /// `CategoryLanguageTagger.strippingBoundSeparators`, hier direkt als Zerlege-Menge statt
    /// Rand-Strip, da hier keine Positions-Evidenz gebraucht wird — jedes exakte Token zählt).
    /// `+` gehört dazu (trailing „HD+"/„UHD+"-Schreibweisen) —
    /// kein neuer Fehlalarm dadurch: ein isoliertes "C" (aus "C+"/Canal+) ist selbst kein Eintrag
    /// in `qualityTokens`.
    private static let separators = CharacterSet(charactersIn: "|-():,[]+")
        .union(.whitespacesAndNewlines)

    public static func isHD(name: String) -> Bool {
        name
            .components(separatedBy: separators)
            .contains { qualityTokens.contains($0.uppercased()) }
    }
}
