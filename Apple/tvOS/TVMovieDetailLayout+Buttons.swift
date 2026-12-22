import IPTVDesignSystem
import IPTVModels
import IPTVSync
import SwiftUI

// Knopfreihe der tvOS-Film-Detailseite — aus `TVMovieDetailLayout.swift` ausgelagert (B-583, Datei-
// längen-Gate). Film: Abspielen/Fortsetzen · Neu starten (nur mit Fortsetzungspunkt) · Details · Favorit · Fassung (nur mit Darstellung).
// Alle Knöpfe in den Stilen der Leinwand-Sprache (Plan R6 4.2): Primärknopf flaches Amber, Sekundärknöpfe
// auf Fläche, Fokusring statt Vergrößern. Kein `.disabled`, kein `ViewThatFits`, kein `if` um einen Knopf
// außer dem fachlichen „Neu starten“ und „Fassung“ (Stelle im Plan: die Knopfidentität bleibt, solange der Knopf steht).
extension TVMovieDetailLayout {
    var buttonRow: some View {
        HStack(spacing: GridMetrics(windowWidth: 0, isTV: true).buttonGap) {
            primaryButton
            if requiresStartChoice {
                restartButton
            }
            Button(action: onDetails) {
                Label("Details", systemImage: "info.circle")
            }
            .buttonStyle(.leinwandSecondary(controls: .tv))
            .accessibilityLabel(Text("Details, \(String(title))"))
            .accessibilityHint(Text("Öffnet Details"))
            // Merken: dieselbe `DetailFavoriteToggle`-Mechanik wie die iOS-Toolbar (B-458), als
            // Symbol-Kapsel im Sekundärstil.
            if let titleFavorite {
                TitleFavoriteSlot(titleFavorite)
            } else {
                DetailFavoriteToggle(
                    channelStreamID: favoriteStreamID,
                    sourceID: favoriteSourceID,
                    kind: favoriteKind,
                    style: .tvRoundButton
                )
            }
            // Fassungswahl (B-908 P4d-2): nur mit Darstellung (fachliches `if`) und ganz rechts (B-972): Der Knopf kommt erst mit
            // den gelesenen Fassungen und verschiebt so keinen anderen.
            if let version {
                TVVersionButton(version: version, onSelect: onSelectVersion)
                    .focused($focusedControl, equals: .version)
            }
        }
    }

    var primaryButton: some View {
        Button(action: onPrimaryTap) {
            Label {
                primaryLabelText
            } icon: {
                Image(systemName: "play.fill")
            }
        }
        // Der ganze CTA bleibt auch während des Fortschritts-Lookups fokussierbar; solange der Fortschritt
        // offen ist, ist nur die Füllung gedimmt (der Fokusring bleibt voll sichtbar).
        .buttonStyle(.leinwandPrimary(controls: .tv, dimsFill: !isStartReady))
        // Prüfkennung der Bereitschaft (tvOS-UI-Tests lesen sie; ein Hinweis ist für sie nicht lesbar).
        .accessibilityIdentifier(isStartReady ? "tv-primary-ready" : "tv-primary-dimmed")
        .focused($focusedControl, equals: .primary)
        .accessibilityLabel(primaryAccessibilityLabel)
        .accessibilityHint(
            isStartReady
                ? Text("Startet die Wiedergabe")
                : Text("Wiedergabe wird vorbereitet")
        )
    }

    var restartButton: some View {
        Button(action: onRestart) {
            Label("Neu starten", systemImage: "arrow.counterclockwise")
        }
        .buttonStyle(.leinwandSecondary(controls: .tv))
        // Wie der Hauptknopf: gedimmt statt `.disabled`, solange der Start nicht bereit ist.
        .opacity(isStartReady ? 1 : 0.5)
        .accessibilityIdentifier(isStartReady ? "tv-restart-ready" : "tv-restart-dimmed")
        .accessibilityLabel(Text("Neu starten, \(String(title))"))
    }

    var primaryLabelText: Text {
        guard requiresStartChoice else { return Text("Abspielen") }
        if let remainingMinutes {
            return Text("Fortsetzen · \(remainingMinutes.formatted()) Min übrig")
        }
        return Text("Fortsetzen")
    }

    var primaryAccessibilityLabel: Text {
        requiresStartChoice
            ? Text("Fortsetzen, \(String(title))")
            : Text("Abspielen, \(String(title))")
    }

    var remainingMinutes: Int? {
        guard let resumeSnapshot, resumeSnapshot.durationSeconds > 0 else { return nil }
        let remaining = max(resumeSnapshot.durationSeconds - resumeSnapshot.positionSeconds, 0)
        let minutes = Int((remaining / 60).rounded())
        return minutes > 0 ? minutes : nil
    }
}
