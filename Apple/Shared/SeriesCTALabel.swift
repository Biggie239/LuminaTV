import Foundation
import IPTVSync

// B-586: Beschriftung des primären Abspiel-Knopfes der beiden Serien-Detailseiten. WELCHE
// Bausteine sie trägt, entscheidet `SeriesCTALabelPlan` im Paket (getestet); hier steht nur die
// Übersetzung und der ausführliche VoiceOver-Satz.
//
// Eigene Datei, weil `SeriesDetailScreen+Layout.swift` sonst die Dateilängen-Grenze reißt.

/// Übersetzung der reinen Label-Form — geteilt von Xtream- und M3U-Serienseite.
enum SeriesCTALabelText {
    /// **Korrektur zur ersten Fassung dieses Kommentars:** Dort stand, die Film-Detailseite nutze
    /// diese Schlüssel bereits. Das stimmte nicht — „Fortsetzen · %@ Min übrig" lag zwar in beiden
    /// Tabellen, wurde aber von KEINER Stelle im Code verwendet (verwaist aus einer früheren
    /// Lokalisierungsrunde). Der Gerätetest hat das aufgedeckt: Filme zeigten nur „Fortsetzen".
    /// Seither speist sich auch `MovieDetailScreen.movieCallToActionLabel` aus dieser Quelle,
    /// womit die Aussage jetzt zutrifft — und beide Detailseiten formulieren gleich.
    static func text(for form: SeriesCTALabelPlan.Form) -> String {
        switch form {
        case .resume(let minutes):
            guard let minutes else { return String(localized: "Fortsetzen") }
            return String(localized: "Fortsetzen · \(minutes.formatted()) Min übrig")
        case .play:
            return String(localized: "Abspielen")
        case .restart:
            return String(localized: "Von vorn beginnen")
        }
    }
}

extension SeriesDetailScreen {
    /// Voller Satz für VoiceOver — MIT Folge und Restzeit, unabhängig von der Schriftgröße.
    var callToActionAccessibilityLabel: String? {
        guard let cta = progressResult.cta else { return nil }
        let spoken = SeriesCTALabelText.text(
            for: SeriesCTALabelPlan.verbose(action: cta.action, remainingSeconds: cta.remainingSeconds)
        )
        let prefix = episodePrefix(cta.episode)
        return prefix.isEmpty ? spoken : "\(prefix), \(spoken)"
    }
}

extension M3USeriesDetailScreen {
    /// Voller Satz für VoiceOver — MIT Folge und Restzeit.
    var callToActionAccessibilityLabel: String? {
        guard let cta = progressResult.cta else { return nil }
        let spoken = SeriesCTALabelText.text(
            for: SeriesCTALabelPlan.verbose(action: cta.action, remainingSeconds: cta.remainingSeconds)
        )
        let prefix = episodePrefix(cta.episode)
        return prefix.isEmpty ? spoken : "\(prefix), \(spoken)"
    }
}

extension MovieDetailScreen {
    /// B-586: Beschriftung des Abspiel-Knopfes. Zeigt seit dem Gerätetest auch die Restzeit —
    /// vorher stand hier nur „Fortsetzen", während die Serienseite sie nennt; beide Detailseiten
    /// sagen jetzt dasselbe. Welche Bausteine sie trägt, entscheidet `SeriesCTALabelPlan` (im
    /// Paket, getestet), die Übersetzung liefert `SeriesCTALabelText` — dieselbe Quelle wie bei
    /// den Serien, damit die Formulierungen nicht auseinanderlaufen.
    var movieCallToActionLabel: String {
        SeriesCTALabelText.text(for: SeriesCTALabelPlan.visible(
            action: requiresStartChoice ? .resume : .play,
            remainingSeconds: remainingSeconds,
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
        ))
    }

    /// Restsekunden aus dem Fortsetz-Punkt — `nil`, solange keiner vorliegt oder die Dauer
    /// unbekannt ist (VLC kennt sie nicht immer).
    var remainingSeconds: Double? {
        guard let shownResume, shownResume.durationSeconds > 0 else { return nil }
        return max(shownResume.durationSeconds - shownResume.positionSeconds, 0)
    }
}

extension MovieDetailScreen {
    /// Voller Satz für VoiceOver: Die sichtbare Beschriftung lässt bei den
    /// größten Schriftgrößen die Restzeit weg — der gesprochene Text darf das NICHT. Die
    /// Serienseite hatte diesen Weg von Anfang an; beim Mithärten der Filmseite hatte ich ihn
    /// vergessen, wodurch VoiceOver dort genau die Information verloren hätte, die diese Änderung
    /// gerade hinzufügt.
    var movieCallToActionAccessibilityLabel: String {
        SeriesCTALabelText.text(for: SeriesCTALabelPlan.verbose(
            action: requiresStartChoice ? .resume : .play,
            remainingSeconds: remainingSeconds
        ))
    }
}
