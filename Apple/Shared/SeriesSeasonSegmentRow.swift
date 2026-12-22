import SwiftUI
import IPTVDesignSystem

enum SeriesSeasonDownloadAction {
    case start
    case stop
    case remove
}

struct SeriesSeasonDownloadTarget {
    let seed: DownloadRequestSeed
    let downloadID: UUID?
    let existingAllowsCellular: Bool
}

/// Horizontale Staffelwahl (B-898 R5c): Chips der Leinwand-Sprache (`leinwandChip(isSelected:)`, 32 hoch,
/// Trefferfläche 44) mit dem Staffel-Download-Menü am Ende. Eine einzelne effektive Option wird nicht gezeigt.
///
/// Die Auswahl ist Füllung plus Ansage („ausgewählt“), nie nur Farbe und kein Amber (Plan 3).
/// Nur iPhone und iPad: Der Apple TV hat eigene Chips (`TVSeriesDetailLayout+Episodes`).
struct SeriesSeasonSegmentRow: View {
    let labels: [String]
    @Binding var selection: String?
    var downloadMenu: DownloadMenuModel?
    /// Seitenrand der umgebenden Spalte. Die Leiste läuft über diesen Rand hinaus bis zum
    /// Bildschirmrand; der erste Eintrag beginnt über `contentMargins` auf dem Raster.
    var bleedInset: CGFloat = 0

    @Environment(\.colorScheme) private var colorScheme

    private var chip: GridMetrics.Chip { GridMetrics(windowWidth: 0, isTV: false).chip }

    var body: some View {
        if labels.count > 1 || downloadMenu != nil {
            ScrollView(.horizontal) {
                HStack(spacing: chip.gap) {
                    if labels.count > 1 {
                        ForEach(Array(labels.enumerated()), id: \.element) { index, label in
                            Button {
                                selection = label
                            } label: {
                                Text(label)
                            }
                            .buttonStyle(.leinwandChip(isSelected: selection == label))
                            .accessibilityAddTraits(selection == label ? .isSelected : [])
                            .designMeasured("season.chip.\(index)")
                        }
                    }
                    if let downloadMenu {
                        if labels.count > 1 {
                            Divider().frame(height: chip.height)
                        }
                        seasonDownloadMenu(downloadMenu)
                            .designMeasured("season.menu")
                    }
                }
            }
            .scrollIndicators(.hidden)
            .contentMargins(.horizontal, bleedInset, for: .scrollContent)
            // Die Marke steht vor dem Negativrand: Danach wäre es der schmalere Rahmen des Randes.
            .designMeasured("season.row")
            .padding(.horizontal, -bleedInset)
            // iPad-Befund 2026-11-06 (B-875): Ein Finger trifft am Rand von „Staffel laden" auch die
            // Trefferfläche der ersten Folge darunter — und die gewann, weil die Folgenliste im
            // Stapel später kommt und damit vorn liegt. Vorn liegt jetzt die Leiste: Wer sie
            // berührt, bekommt sie, statt ungewollt die Wiedergabe zu starten.
            .zIndex(1)
        }
    }

    private func seasonDownloadMenu(_ model: DownloadMenuModel) -> some View {
        Menu {
            if model.canStart {
                Button("Restliche Folgen herunterladen", systemImage: "arrow.down.circle") {
                    model.action(.start)
                }
            }
            if model.canStop {
                Button("Staffel-Downloads stoppen", systemImage: "stop.circle") {
                    model.action(.stop)
                }
            }
            if model.canRemove {
                Button("Staffel entfernen", systemImage: "trash", role: .destructive) {
                    model.action(.remove)
                }
            }
        } label: {
            Label {
                Text(model.title)
            } icon: {
                HStack(spacing: Spacing.s4) {
                    if model.isBusy {
                        if model.systemImage == "exclamationmark.triangle" {
                            Image(systemName: model.systemImage)
                        }
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: model.systemImage)
                    }
                }
            }
            .font(TextRole.meta.font.weight(.semibold))
            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            .padding(.horizontal, chip.inset)
            .frame(minHeight: chip.height)
            .background(DesignTokens.chipFill(for: colorScheme), in: Capsule())
            // Unsichtbarer Trefferrand (iPad-Befund 2026-11-06, B-875): Ein Tipp knapp unter der
            // Kapsel landete in der Lücke zur ersten Folge, deren Zeile ihn dort schon annimmt.
            // Er ist derselbe wie an den Chips (Trefferfläche 44).
            .padding(.vertical, ChipButtonStyle.verticalHitPadding(chipHeight: chip.height))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.isBusy || (!model.canStart && !model.canStop && !model.canRemove))
        .accessibilityLabel(model.accessibilityLabel)
    }
}

extension SeriesSeasonSegmentRow {
    /// Seitenrand der Detailspalte für `bleedInset` — der Rasterrand des Fensters
    /// (`DetailStageMetrics.contentLeading`, B-898 R5a).
    static func bleedInset(margin: CGFloat) -> CGFloat {
        margin
    }

    struct DownloadMenuModel {
        let title: String
        let accessibilityLabel: String
        let systemImage: String
        let isBusy: Bool
        let canStart: Bool
        let canStop: Bool
        let canRemove: Bool
        let action: (SeriesSeasonDownloadAction) -> Void
    }
}
