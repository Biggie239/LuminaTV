import IPTVDesignSystem
import SwiftUI

// Knopfreihe der tvOS-Serien-Detailseite — ausgelagert aus `TVSeriesDetailLayout.swift` (Dateilängen-Gate, Muster
// `TVMovieDetailLayout+Buttons`). Serie: „Weiter: S01 E03“ bzw. „Von vorn beginnen“ (entfällt ohne Folgen) ·
// Details · Favorit (entfällt bei M3U ohne Quelle) · Fassung (nur mit Darstellung). Alle Knöpfe in den Stilen der Leinwand-Sprache (Plan R6 4.2):
// Hauptknopf flaches Amber, Sekundärknöpfe auf Fläche, Fokusring statt Vergrößern. Kein `.disabled`, kein
// `ViewThatFits`, kein `if` um „Details“; die Knöpfe stehen nur, wo es fachlich keine Folge oder Quelle gibt.
extension TVSeriesDetailLayout {
    var buttonRow: some View {
        HStack(spacing: GridMetrics(windowWidth: 0, isTV: true).buttonGap) {
            if let callToActionLabel {
                primaryButton(label: callToActionLabel)
            }
            detailsButton
            if let favoriteIdentity {
                if let titleFavorite {
                    TitleFavoriteSlot(titleFavorite)
                } else {
                    favoriteButton(for: favoriteIdentity)
                }
            }
            // Fassungswahl (B-908 P4d-2): nur mit Darstellung (fachliches `if`) und ganz rechts (B-972): Der Knopf kommt erst mit
            // den gelesenen Fassungen und verschiebt so keinen anderen.
            if let version {
                TVVersionButton(version: version, onSelect: onSelectVersion)
                    .focused($focusedControl, equals: .version)
            }
        }
    }

    /// IMMER sichtbar (anders als der Hauptknopf) — das Info-Blatt zeigt auch ohne Fortschritt sinnvolle Angaben.
    var detailsButton: some View {
        Button(action: onDetails) {
            Label("Details", systemImage: "info.circle")
        }
        .buttonStyle(.leinwandSecondary(controls: .tv))
        .focused($focusedControl, equals: .details)
        .accessibilityLabel(Text("Details, \(String(title))"))
        .accessibilityHint(Text("Öffnet Details"))
    }

    /// Beide Fälle rendern denselben Symbol-Kapsel-Slot (`.tvRoundButton`) — nur die zugrunde liegende
    /// Query-Identität wechselt (s. `FavoriteIdentity`-Typ-Doku).
    @ViewBuilder
    func favoriteButton(for identity: FavoriteIdentity) -> some View {
        switch identity {
        case .channel(let streamID, let sourceID, let kind):
            DetailFavoriteToggle(channelStreamID: streamID, sourceID: sourceID, kind: kind, style: .tvRoundButton)
        case .series(let sourceID, let groupTitle, let seriesKey):
            SeriesDetailFavoriteToggle(sourceID: sourceID, groupTitle: groupTitle, seriesKey: seriesKey, style: .tvRoundButton)
        }
    }

    func primaryButton(label: String) -> some View {
        Button(action: onPlayCallToAction) {
            Label {
                Text(label)
            } icon: {
                Image(systemName: "play.fill")
            }
        }
        // Der ganze Hauptknopf bleibt fokussierbar (nie `.disabled`).
        .buttonStyle(.leinwandPrimary(controls: .tv))
        .focused($focusedControl, equals: .primary)
        .accessibilityLabel(Text("\(String(label)), \(String(title))"))
        .accessibilityHint(Text("Startet die Wiedergabe"))
    }
}
