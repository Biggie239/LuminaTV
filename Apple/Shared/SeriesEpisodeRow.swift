import SwiftUI
import IPTVDesignSystem
import IPTVModels
import IPTVSync
import IPTVDownloads

/// Gemeinsame Episodenzeile für Xtream und M3U (iPhone und iPad, B-898 R5c). Wiedergabe und Disclosure
/// sind getrennte Geschwister-Buttons, damit keine verschachtelten Trefferflächen entstehen.
///
/// Das Standbild (16:9, Radius mittel) hat das Maß `DetailStageMetrics.episodeArtworkSize`, das der Screen
/// **einmal je Fensterbreite** rechnet und hereinreicht — die Zeile rechnet nichts und liest keine
/// Größenklasse. Bei Bedienungshilfe-Schrift stapelt die Zeile (Bild über Text). Fortschritt ist flaches
/// Amber auf der Spur (`CardProgressBar`), „Gesehen" und „Zuletzt" stehen als Text. Nur iPhone und iPad:
/// Der Apple TV hat `TVSeriesEpisodeRow`.
struct SeriesEpisodeRow: View {
    let item: SeriesEpisodePresentation
    /// Standbildmaß aus `DetailStageMetrics.episodeArtworkSize` (einmal je Fensterbreite gerechnet).
    let artworkSize: CGSize
    let isExpanded: Bool
    let requiresStartChoice: Bool
    let onPlay: (PlaybackResumePolicy) -> Void
    let onToggleDescription: () -> Void
    /// Der Download-Knopf je Folge (Produktentscheidung B-624). Ohne Rückruf erscheint er nicht.
    var downloadSnapshot: DownloadSnapshot?
    var downloadNetworkClass: DownloadNetworkClass?
    var downloadAllowsNewAttempt = true
    var onDownloadAction: ((DownloadAction) -> Void)?
    /// Meldet eine nicht ladbare Bildadresse (B-753); die Seite wählt dann beim nächsten Aufbau den nächsten Kandidaten
    /// (B-902 PR 5b).
    var onImageUnavailable: ((String, PosterFailureKind) -> Void)?
    /// Die Bindung des Dialogs an die Seite (B-908 P5d-3a, F2): Der Dialog hält das Angebot dieser Folge beim Öffnen fest,
    /// schließt bei einem geänderten Angebot und antwortet nur, wenn das Festgehaltene dem Angebot von jetzt noch gleicht.
    /// Vorgabe `nil`: wörtlich der bisherige Weg.
    var startChoice: StartChoiceBinding?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isShowingStartChoice = false
    @State private var choiceGate = StartChoiceGate()
    @Environment(\.startChoiceProbe) private var choiceProbe

    var body: some View {
        // Kennung der Öffnung beim Aufbau der Antwortaktionen erfasst.
        let opening = choiceGate.active?.id
        // swiftlint:disable:next redundant_discardable_let
        let _ = reportToProbe(opening: opening)
        VStack(alignment: .leading, spacing: Spacing.s8) {
            HStack(alignment: .top, spacing: Spacing.s12) {
                Button(action: startPlayback) {
                    playLabel
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(accessibilityLabel))
                .accessibilityHint(Text("Spielt diese Folge ab"))
                .playbackStartConfirmation(
                    isPresented: presentation(opening: opening),
                    onContinue: { answer(.automatic, opening: opening) },
                    onRestart: { answer(.fromStart, opening: opening) }
                )
                if let onDownloadAction {
                    DownloadActionButton(
                        snapshot: downloadSnapshot,
                        networkClass: downloadNetworkClass,
                        allowsNewAttempt: downloadAllowsNewAttempt,
                        action: onDownloadAction
                    )
                    // **Keine eigene Ansage hier**: Der Knopf berechnet seinen
                    // gesprochenen Zustand selbst — Zustand, Grund und Fortschritt. Ein
                    // generisches „Download" darüber nähme VoiceOver genau die Auskunft, die es
                    // in der Nur-Symbol-Darstellung als Einziges hat.
                    .labelStyle(.iconOnly)
                }
            }

            plotBlock

            Divider()
                .overlay(DesignTokens.separator(for: colorScheme))
        }
        .padding(.vertical, Spacing.s12)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isExpanded)
        .onChange(of: startChoice?.now()) {
            // Die Entwertung gilt der Öffnung dieser Darstellung und liest das Angebot live.
            if choiceGate.invalidate(opening: opening, now: startChoice?.now()) { isShowingStartChoice = false }
        }
    }

    /// B-628: Die Beschreibung steht jetzt **direkt** unter dem Folgentitel, zwei Zeilen lang,
    /// mit „mehr" für den Rest — statt vollständig hinter einem kleinen Pfeil (Produktentscheid
    /// 2026-07-31).
    ///
    /// **Warum die Umstellung:** Bis B-628 hatten fast nur Xtream-Folgen einen Text, der Pfeil war
    /// also selten und sein Verstecken verschmerzbar. Seit auch M3U-Serien Beschreibungen von TMDB
    /// bekommen, trägt fast jede Folge einen — und ein Text, den man erst suchen muss, hilft beim
    /// Aussuchen nicht. Dasselbe Muster nutzt die Serienbeschreibung darüber („mehr"-Knopf).
    ///
    /// Der Knopf erscheint nur, wenn es wirklich mehr zu sehen gibt — bei einem Zweizeiler wäre
    /// er eine Einladung, die ins Leere führt. Die Messung und die Knopfregeln stehen seit B-898 R5b
    /// in `ExpandableText`, das auch die Beschreibung von Film und Serie nutzt.
    @ViewBuilder
    private var plotBlock: some View {
        if let plot = normalizedPlot {
            ExpandableText(
                text: plot,
                lineLimit: 2,
                isExpanded: isExpanded,
                font: TextRole.description.font,
                allowsCollapse: true,
                // Der Hinweis muss zum Zustand passen: Im aufgeklappten Zustand
                // „zeigt die Beschreibung" anzusagen, während der Knopf „weniger" heißt, wäre eine
                // Ansage gegen sich selbst.
                expandHint: "Zeigt die Kurzbeschreibung dieser Folge",
                collapseHint: "Blendet die Kurzbeschreibung wieder aus",
                onToggle: onToggleDescription
            )
        }
    }

    /// Antwort des Dialogs. Mit Bindung gilt nur das beim Öffnen Festgehaltene, und nur solange es dem Angebot dieser
    /// Folge von jetzt gleicht; ohne Bindung wörtlich `onPlay`.
    private func answer(_ policy: PlaybackResumePolicy, opening: Int?) {
        guard let startChoice else {
            onPlay(policy)
            return
        }
        guard let answer = choiceGate.answer(policy: policy, opening: opening, now: startChoice.now()) else { return }
        isShowingStartChoice = false // erst verbraucht, dann geschlossen: genau einmal
        guard answer.isCurrent else { return }
        startChoice.answer(answer.policy, answer.held)
    }

    private func startPlayback() {
        if let startChoice {
            switch choiceGate.tap(requiresChoice: requiresStartChoice, now: startChoice.now()) {
            case .start: onPlay(.automatic)
            case .showChoice: isShowingStartChoice = true
            case .ignore: break
            }
            return
        }
        if requiresStartChoice {
            isShowingStartChoice = true
        } else {
            onPlay(.automatic)
        }
    }

    @ViewBuilder
    private var playLabel: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: Spacing.s12) {
                artwork
                episodeDetails
            }
        } else {
            HStack(alignment: .center, spacing: Spacing.s12) {
                artwork
                episodeDetails
            }
        }
    }

    private var episodeDetails: some View {
        episodeDetailLines.designMeasured("episode.details")
    }

    private var episodeDetailLines: some View {
        VStack(alignment: .leading, spacing: Spacing.s4) {
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s8) {
                if let eyebrow = item.eyebrowText {
                    Text(eyebrow)
                        .font(TextRole.small.font)
                        .tracking(TextRole.smallTracking)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                }
                // „Zuletzt" steht als Text, kein Abzeichen und kein Amber (Plan 3, Amber ist ein Signal).
                if item.isLatest {
                    Text("ZULETZT")
                        .font(TextRole.small.font)
                        .tracking(TextRole.smallTracking)
                        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                }
                Spacer(minLength: 0)
                if item.isFinished {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                        .accessibilityHidden(true)
                }
            }

            Text(item.title)
                .font(TextRole.lineTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .fixedSize(horizontal: false, vertical: true)

            metadataLine

            if let progress = item.progressFraction {
                // Flaches Amber auf der Spur, 4 pt, ohne Verlauf; die Restzeit steht als Text darüber
                // (Zustand nie nur Farbe). Die Ansage trägt die Zeile.
                CardProgressBar(progress: progress)
                    .clipShape(Capsule())
                    .accessibilityElement()
                    .accessibilityLabel(Text("Wiedergabefortschritt"))
                    .accessibilityValue(Text("\(Int((progress * 100).rounded()).formatted()) Prozent"))
            }
        }
    }

    @ViewBuilder
    private var metadataLine: some View {
        let status = item.isFinished ? String(localized: "Gesehen") : item.remainingText
        let values = [item.durationText, status].compactMap { $0 }
        if !values.isEmpty {
            Text(values.joined(separator: " · "))
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        }
    }

    @ViewBuilder
    private var artwork: some View {
        if let imageURL = item.imageURL, let url = URL(string: imageURL) {
            // B-823: Über den Bilderspeicher, damit Folgenbilder offline erscheinen.
            CachedPosterImage(
                url: url, targetSize: artworkSize,
                onUnavailable: onImageUnavailable.map { report in { report(imageURL, $0) } },
                fillsTarget: true
            ) { image in
                image
                    .resizable()
                    .scaledToFill()
            } placeholder: {
                artworkFallback
            }
            .id(url)
            .frame(width: artworkSize.width, height: artworkSize.height)
            .clipShape(RoundedRectangle(cornerRadius: Radius.current.medium, style: .continuous))
            .designMeasured("episode.artwork")
            .accessibilityHidden(true)
        } else {
            artworkFallback
                .frame(width: artworkSize.width, height: artworkSize.height)
                .clipShape(RoundedRectangle(cornerRadius: Radius.current.medium, style: .continuous))
                .designMeasured("episode.artwork")
                .accessibilityHidden(true)
        }
    }

    /// Ohne Standbild: flache Fläche 2 mit der Folgenbezeichnung, in beiden Modi lesbar.
    private var artworkFallback: some View {
        ZStack {
            DesignTokens.surface2(for: colorScheme)
            Text(item.episode.episodeLabel)
                .font(TextRole.mini.font.weight(.bold))
                // Die Fläche behält ihr Maß, die Folgennummer steht auch im Text daneben: Die Schrift im
                // Platzhalter wächst nur bis xxxLarge (wie die Initialen im Besetzungskreis).
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .multilineTextAlignment(.center)
                .designMeasured("episode.placeholder")
                .padding(Spacing.s8)
        }
    }

    private var normalizedPlot: String? {
        guard let plot = item.plot?.trimmingCharacters(in: .whitespacesAndNewlines), !plot.isEmpty else {
            return nil
        }
        return plot
    }

    private var accessibilityLabel: String { Self.accessibilityLabel(for: item) }

    /// Die gesprochene Ansage der Zeile als Funktion der Darstellung (B-908 P5d-3a, F11): Text unverändert; so lässt sie
    /// sich für VoiceOver prüfen, ohne die Zeile zu zeichnen.
    static func accessibilityLabel(for item: SeriesEpisodePresentation) -> String {
        var values = [item.eyebrowText, item.title].compactMap { $0 }
        if let duration = item.durationText { values.append(duration) }
        if item.isFinished {
            values.append(String(localized: "Gesehen"))
        } else if let remaining = item.remainingText {
            values.append(remaining)
        }
        return values.joined(separator: ", ")
    }

    /// Die Darstellung des Dialogs. Ohne Bindung wörtlich der gemeinsame Schalter. Mit Bindung schreibt das Schließen
    /// (`false`) **sofort und synchron** über die Kennung der eigenen Öffnung: erst das Gate (`close`), dann — nur wenn diese
    /// Öffnung noch die aktive war — der Schalter. Ein Schließbefehl einer alten Öffnung ändert weder Gate noch Darstellung
    /// einer neueren.
    private func presentation(opening: Int?) -> Binding<Bool> {
        guard startChoice != nil else { return $isShowingStartChoice }
        return Binding(
            get: { isShowingStartChoice },
            set: { shown in
                if shown {
                    isShowingStartChoice = true
                } else if choiceGate.close(opening: opening) {
                    isShowingStartChoice = false
                }
            }
        )
    }

    /// Prüfnaht (nur Tests): meldet Tipp-Weg, den echten Antwort-Weg des Dialogs, „ist offen“ und die Ansage.
    private func reportToProbe(opening: Int?) {
        choiceProbe?.observe(
            StartChoiceProbe.Frame(
                place: .row(item.id), announcement: accessibilityLabel, requiresChoice: requiresStartChoice,
                tap: startPlayback, answer: { answer($0, opening: opening) }, cancel: { presentation(opening: opening).wrappedValue = false },
                isOpen: { isShowingStartChoice }
            )
        )
    }

    private func toggleDescription() {
        if reduceMotion {
            onToggleDescription()
        } else {
            withAnimation(.easeInOut(duration: 0.18), onToggleDescription)
        }
    }
}
