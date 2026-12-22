import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
import SwiftUI
import IPTVDownloads

/// Eine Zeile der Downloads-Liste (B-624, PR 5).
///
/// **Ein VoiceOver-Element je Zeile.** Titel, Zustand, Grund und Fortschritt gehören zusammen;
/// einzeln vorgelesen zerfiele die Zeile in Bruchstücke, aus denen niemand den Zustand
/// zusammensetzt. Die Aktionen bleiben als eigene Elemente erreichbar.
///
/// **Zustand nie nur über Farbe:** Jede Zeile trägt Symbol *und* Text; die Farbe ist Zugabe.
///
/// **B-677: Die Zeile hat ein Plakat bekommen — und bleibt trotzdem eine `List`-Zeile.** Der
/// Kartenlook entsteht über die Zeilenfläche (`leinwandListRowBackground` am Aufrufer), nicht über
/// einen eigenen Scroll-Aufbau. Das ist keine Bequemlichkeit: `swipeActions` gibt es ausschließlich
/// in einer `List`, und mit ihnen die automatisch abgeleiteten VoiceOver-Aktionen. Ein
/// „echtes" Kartenraster hätte Entfernen, Abbrechen und Wiederholen mitgenommen.
struct DownloadsRowView: View {
    let snapshot: DownloadSnapshot
    let networkClass: DownloadNetworkClass?
    /// Adresse des Plakats, bereits entschieden (`DownloadArtworkPlan`) — `nil` heißt Platzhalter.
    /// Die Zeile schlägt bewusst nichts selbst nach: Katalog-Zugriffe je Zeilenaufbau wären genau
    /// das, was die Projektregel für große Kataloge verbietet.
    let posterURL: String?
    /// Das Plakat hat nichts geliefert (B-753).
    var onPosterUnavailable: (String, PosterFailureKind) -> Void = { _, _ in }
    /// B-860: Name des anderen Geräts, das den Zugang dieser Zeile gerade belegt — zur Laufzeit
    /// vom Koordinator gemeldet, nie gespeichert. `nil`, wenn keins.
    var blockingDevice: String?
    /// B-919: In offener Jugendschutz-Sitzung trägt eine gesperrte Zeile ein Schloss (wie die Kategorien).
    var isLocked = false
    let action: (DownloadAction) -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme

    /// Hochkant wie überall im CINÉ-Layout — alle vorhandenen Bildquellen liefern Hochformat.
    /// B-898 R10a-5 (Annahme A5): benannte Ausnahme, 2:3 und folgt der Zeilenhöhe.
    private static let artworkSize = CGSize(width: 56, height: 84) // raster-ausnahme: Plakat 2:3, folgt der Zeilenhöhe (Plan A5)

    var body: some View {
        HStack(alignment: .top, spacing: Spacing.s12) {
            // Bei sehr großen Schriftgraden weicht das Bild vollständig: An Titel, Zustand,
            // Fehlgrund und Fortschrittsbalken hängt die Bedienbarkeit, am Plakat nicht.
            if !dynamicTypeSize.isAccessibilitySize {
                artwork
            }
            VStack(alignment: .leading, spacing: Spacing.s4) {
                titleView
                    .font(.body)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .lineLimit(2)
                // B-677: Symbol und Zustandstext stehen jetzt nebeneinander statt in einer eigenen
                // Spalte ganz links. Drei Spalten — Plakat, Symbol, Text — ließen auf dem iPhone
                // kaum Platz für den Text; die Zusage „Zustand nie nur über Farbe" hält
                // unverändert, weil Symbol UND Text weiterhin gemeinsam da sind.
                // B-898 R10a-5 (N3/N3b): in der Liste neutral über Symbol und Text; nur beim Fehler
                // trägt das Symbol Statusrot. `rowState.tint` bleibt dem Download-Knopf der Detailseiten.
                Label {
                    Text(rowState.title)
                        .foregroundStyle(DownloadsRowStatusStyle.textColor(for: colorScheme))
                } icon: {
                    Image(systemName: rowState.systemImage)
                        .foregroundStyle(
                            DownloadsRowStatusStyle.symbolColor(for: snapshot.status, scheme: colorScheme)
                        )
                }
                .font(.subheadline)
                if let detail {
                    Text(detail)
                        .font(.footnote)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                }
                if let fraction {
                    ProgressView(value: fraction)
                        .progressViewStyle(.linear)
                        .accessibilityHidden(true)
                } else if isActive {
                    // Ohne bekannte Gesamtgröße wird nichts behauptet — ein unbestimmter Balken
                    // ist ehrlicher als eine geratene Prozentzahl.
                    ProgressView()
                        .progressViewStyle(.linear)
                        .accessibilityHidden(true)
                }
                if canRetry {
                    retryButton
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, Spacing.s4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(spokenLabel))
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { action(.remove) } label: {
                Label("Entfernen", systemImage: "trash")
            }
            if isActive {
                Button { action(.cancel) } label: {
                    Label("Abbrechen", systemImage: "stop.circle")
                }
            } else if canRetry {
                Button { action(.retry) } label: {
                    retryLabel
                }
            }
        }
    }

    /// **Der sichtbare Weg zurück** (B-721). Eine Zeile, die stehen geblieben ist, kommt ohne
    /// Zutun nicht weiter — `interrupted` ist nicht startbar, und die Auswahl übergeht sie. Bis
    /// hierher war „Erneut versuchen" ausschließlich hinter einer Wischgeste erreichbar, also für
    /// niemanden sichtbar, der sie nicht kennt.
    ///
    /// **Die Bedingung ist `canRetry`, nicht „ist unterbrochen".** Das ist dieselbe Regel, die die
    /// Wischaktion schon benutzt — der Knopf macht sie nur sichtbar, statt eine zweite, eigene
    /// Regel für einen einzelnen Zustand danebenzustellen. Gescheiterte und abgebrochene Zeilen
    /// bekommen ihn deshalb ebenfalls; auch dort war die Wiederholung bisher unsichtbar.
    ///
    /// `.borderless`, weil ein Standardknopf in einer `List`-Zeile die ganze Zeile auslösen würde.
    /// Die Wischaktion bleibt zusätzlich bestehen: Sie trägt auf demselben Weg auch „Entfernen".
    private var retryButton: some View {
        Button { action(.retry) } label: {
            retryLabel
                .font(.subheadline.weight(.medium))
        }
        .buttonStyle(.borderless)
        .padding(.top, Spacing.s4)
    }

    /// Eine zurückgestellte Zeile wird fortgesetzt, nicht wiederholt (B-859) — dieselbe Absicht,
    /// aber der Text sagt, was sie tut.
    @ViewBuilder
    private var retryLabel: some View {
        if snapshot.status == .suspended {
            Label("Jetzt fortsetzen", systemImage: "play.circle")
        } else {
            Label("Erneut versuchen", systemImage: "arrow.clockwise")
        }
    }

    /// Das Plakat, sonst die Platzhalter-Fläche. **Rein dekorativ:** Die Zeile ist ein einziges
    /// VoiceOver-Element, und was es sagt, steht im gesprochenen Etikett — ein zusätzlich
    /// vorgelesenes Bild wäre nur Lärm davor.
    @ViewBuilder
    private var artwork: some View {
        Group {
            if let posterURL, let url = URL(string: posterURL) {
                CachedPosterImage(
                    url: url, targetSize: Self.artworkSize, onUnavailable: { onPosterUnavailable(posterURL, $0) }
                ) { image in
                    image
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: Self.artworkSize.width, height: Self.artworkSize.height)
                } placeholder: {
                    placeholderArtwork
                }
                // Muster von `AsyncImage`/`ContentPosterCard`: Ohne frische Identität zeigte eine
                // wiederverwendete Zeile kurz das Plakat des vorherigen Titels.
                .id(url)
            } else {
                placeholderArtwork
            }
        }
        .frame(width: Self.artworkSize.width, height: Self.artworkSize.height)
        .clipShape(RoundedRectangle(cornerRadius: Radius.current.medium, style: .continuous))
        .accessibilityHidden(true)
    }

    /// Ruhige Fläche 2 statt Verlauf (Plan 4.1): Ein Platzhalter ohne Plakat soll in der Liste nicht
    /// bunter wirken als die Plakate daneben.
    private var placeholderArtwork: some View {
        Rectangle().fill(DesignTokens.surface2(for: colorScheme))
    }

    private var rowState: DownloadStatusPresentation.RowState {
        DownloadStatusPresentation.rowState(
            status: snapshot.status,
            allowsCellular: snapshot.allowsCellular,
            cellularStalled: snapshot.cellularStalled,
            networkClass: networkClass,
            // Dieselbe Zahl, die auch der Balken zeigt (B-678/B-719) — eine zweite Ableitung
            // derselben Regel liefe früher oder später auseinander.
            byteCount: displayedByteCount,
            suspensionReason: snapshot.suspensionReason,
            persistedByteCount: snapshot.byteCount,
            blockingDevice: blockingDevice
        )
    }

    private var isActive: Bool {
        switch snapshot.status {
        case .queued, .preparing, .downloading, .finishing, .preempting, .cancelling, .removing:
            return true
        case .completed, .failed, .cancelled, .interrupted, .suspended:
            return false
        }
    }

    private var canRetry: Bool {
        DownloadPrimaryActionPlan.action(
            status: snapshot.status, failureReason: snapshot.failureReason,
            suspensionReason: snapshot.suspensionReason
        ) == .retry
    }

    /// **Die angezeigte Byte-Zahl** — live, solange der Download läuft, sonst aus der Datenbank
    /// (B-678). Die Regel selbst liegt im Paket, damit sie hier und am Download-Knopf dieselbe ist.
    @Environment(\.downloadLiveProgress) private var liveProgress

    private var displayedByteCount: Int64 {
        DownloadProgressDisplay.bytes(
            live: liveProgress,
            currentAttemptID: snapshot.currentAttemptID,
            persisted: snapshot.byteCount
        )
    }

    /// Bei einem Fehler zählt der Grund, sonst der Fortschritt — beides gleichzeitig wäre Lärm.
    private var detail: String? {
        switch snapshot.status {
        case .failed, .interrupted:
            return DownloadStatusPresentation.failureText(snapshot.failureReason).spokenSubtitle
        default:
            return DownloadStatusPresentation.progressText(
                byteCount: displayedByteCount, expectedByteCount: snapshot.expectedByteCount
            )
        }
    }

    private var fraction: Double? {
        guard isActive else { return nil }
        return DownloadStatusPresentation.progressFraction(
            byteCount: displayedByteCount, expectedByteCount: snapshot.expectedByteCount
        )
    }

    /// Titel, bei offener Sitzung und gesperrter Zeile mit Schloss — nie nur über Farbe.
    @ViewBuilder
    private var titleView: some View {
        if isLocked {
            Label {
                Text(displayedTitle)
            } icon: {
                Image(systemName: "lock.fill").foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
        } else {
            Text(displayedTitle)
        }
    }

    private var spokenLabel: String {
        [displayedTitle, isLocked ? String(localized: "gesperrt") : nil, rowState.spokenTitle, detail]
            .compactMap { $0 }
            .joined(separator: ", ")
    }

    /// B-716: Derselbe kurze Titel wie im Raster — Downloads dürfen die Anbieter-Schreibweise
    /// nicht länger zeigen als Karten und Detailseiten.
    private var displayedTitle: String {
        // Folgen: nur der Serienname wird gekürzt, sonst fiele der Folgenteil weg.
        EpisodeDisplayTitle.downloadRowTitle(
            storedDisplayTitle: snapshot.displayTitle, seriesTitle: snapshot.episodeSeriesTitle
        )
    }
}

/// B-898 R10a-5 (N3, N3b): Farben des Zeilenzustands in der Downloads-Liste.
///
/// Neutral über Symbol und Text, kein Grün und kein Orange. Nur ein gescheiterter Download trägt sein
/// Symbol in Statusrot; der Text bleibt neutral (Statusrot dunkel ist auf Flächen nur für Symbole freigegeben).
/// Der Download-Knopf der Detailseiten liest weiter `DownloadStatusPresentation.RowState.tint` und bleibt unverändert.
enum DownloadsRowStatusStyle {
    static func symbolColor(for status: DownloadStatus, scheme: ColorScheme) -> Color {
        status == .failed ? DesignTokens.statusRed(for: scheme) : DesignTokens.secondaryText(for: scheme)
    }

    static func textColor(for scheme: ColorScheme) -> Color {
        DesignTokens.secondaryText(for: scheme)
    }
}
