import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
import SwiftUI

// Hinweis, Staffelchips und Folgenliste der tvOS-Serien-Detailseite — ausgelagert aus
// `TVSeriesDetailLayout.swift` (B-589, Dateilängen-Gate). `extension` statt `private extension`, weil `body` im
// Hauptteil `episodeSection` aufruft (SE-0169 gilt nur dateiweit).
extension TVSeriesDetailLayout {
    /// Hinweis „Folgenliste vom …“ (A3), Staffelchips und Folgenliste in einem Abschnitt.
    var episodeSection: some View {
        VStack(alignment: .leading, spacing: TVDetailStageMetrics.seasonChipGap) {
            storedListNotice
            seasonChipRow
            episodeList
        }
    }

    /// B-823: Hinweis über der Folgenliste, wenn sie ohne Verbindung aus dem lokalen Speicher kommt. Eine
    /// Zeile mit Symbol, für VoiceOver erreichbar (ein Hinweis, kein Schmuck); der Zustand steht im Text.
    @ViewBuilder
    private var storedListNotice: some View {
        if let contextTitle, !contextTitle.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s12) {
                Image(systemName: "wifi.slash")
                    .accessibilityHidden(true)
                Text(verbatim: contextTitle)
            }
            .font(TextRole.description.font)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isStaticText)
        }
    }

    /// Eine einzelne effektive Staffel wird nicht als Chip-Reihe gezeigt (Muster `SeriesSeasonSegmentRow`). Die
    /// Auswahl ist **Füllung plus Ansage**, nie nur Farbe und kein Amber (`leinwandChip`, Plan 4.3).
    @ViewBuilder
    private var seasonChipRow: some View {
        if seasonLabels.count > 1 {
            ScrollView(.horizontal) {
                HStack(spacing: TVDetailStageMetrics.seasonChipGap) {
                    ForEach(seasonLabels, id: \.self) { label in
                        seasonChip(label)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .focusSection()
        }
    }

    private func seasonChip(_ label: String) -> some View {
        let isActive = label == selectedSeasonLabel
        return Button {
            selectedSeasonLabel = label
        } label: {
            HStack(spacing: Spacing.s8) {
                Text(label)
                // Die Folgenzahl steht im aktiven Chip, in dessen Schriftfarbe.
                if isActive {
                    Text("\(episodeCount(for: label).formatted())")
                }
            }
        }
        .buttonStyle(.leinwandChip(isSelected: isActive))
        .accessibilityLabel(Text(seasonChipAccessibilityLabel(label, isActive: isActive)))
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private func seasonChipAccessibilityLabel(_ label: String, isActive: Bool) -> String {
        guard isActive else { return label }
        return String(localized: "\(String(label)), \(String(CountedText.episodes(episodeCount(for: label)))), ausgewählt")
    }

    private func episodeCount(for label: String) -> Int {
        presentations.filter { $0.episode.seasonLabel == label }.count
    }

    @ViewBuilder
    private var episodeList: some View {
        if visiblePresentations.isEmpty {
            ContentUnavailableView {
                Label("Keine Episoden", systemImage: "list.bullet")
            } description: {
                Text("Für diese Staffel wurden keine Episoden gefunden.")
            } actions: {
                // B-608: Rückweg aus dem Leerzustand — damit hier unter keinen Umständen eine Fokus-Sackgasse entsteht.
                // Nur bei MEHR als einer Staffel: Liefert der Anbieter gar keine Episoden, ist
                // `seasonLabels` leer — der Knopf hätte nichts bewirkt. Dieser Zweig ist zugleich der einzige, in dem
                // überhaupt nach Staffel gefiltert wird (siehe `visiblePresentations`).
                if let firstSeason = seasonLabels.first, seasonLabels.count > 1 {
                    Button("Erste Staffel zeigen") { selectedSeasonLabel = firstSeason }
                        .buttonStyle(.leinwandSecondary(controls: .tv))
                }
            }
        } else {
            // B-589: BEWUSST `VStack` statt `LazyVStack` (Produktentscheid des Users). Seit die Bühne den ganzen
            // Bildschirm füllt, liegt keine Folgenzeile mehr im sichtbaren Bereich; eine lazy Liste hätte unterhalb
            // der Bühne KEIN Fokusziel (Fehlerklasse B-569/B-578: tvOS-Ziel ohne Fokusanker), bei einstaffligen
            // Serien wäre die Liste gar nicht erreichbar. Der Preis ist bekannt: Alle Zeilen der GEZEIGTEN Staffel
            // entstehen sofort — gemessen wird er in der Fokusfahrt (Plan 6).
            let artworkSize = TVDetailStageMetrics.episodeArtworkSize
            VStack(alignment: .leading, spacing: TVDetailStageMetrics.episodeRowSpacing) {
                ForEach(visiblePresentations) { presentation in
                    TVSeriesEpisodeRow(
                        presentation: presentation,
                        requiresStartChoice: requiresStartChoice(presentation.episode.streamID),
                        artworkSize: artworkSize,
                        onPlay: { resumePolicy in onPlayEpisode(presentation.id, resumePolicy) },
                        onImageUnavailable: onImageUnavailable,
                        // Nur die bevorzugte Zeile des Weiterschauen-Einstiegs ist an die Seite gebunden.
                        preferredFocus: presentation.id == entry.focusedEpisodeID ? $focusedControl : nil,
                        startChoice: startChoice(presentation.id)
                    )
                    .id(presentation.id)
                }
            }
            .focusSection()
        }
    }
}
