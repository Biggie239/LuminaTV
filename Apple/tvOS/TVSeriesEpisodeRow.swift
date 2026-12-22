import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// **Folgenzeile der tvOS-Serienseite** (B-898 R6b, Plan R6 4.3): ersetzt die Zeile mit Kartenfläche aus
/// B-533③ innerhalb der Folgenliste von `TVSeriesDetailLayout` und wird von beiden Serien-Quellen gefüttert
/// (Xtream, M3U). Sie degradiert bei dünnen Daten still: Ohne Standbild steht eine flache Fläche, ohne Dauer,
/// Status oder Beschreibung entfällt die jeweilige Zeile.
///
/// **Aufbau:** Standbild (16:9, zwei von zwölf Spalten, Radius 16, Fortschritt als flaches Amber unten im
/// Bild), rechts Folgentitel (eine Zeile), Meta („45 Min · Gesehen“), Beschreibung — **fest zwei Zeilen, mit und
/// ohne Fokus** (B-957: Das frühere Aufklappen im Fokus aus B-628 ließ die Liste beim Durchscrollen springen; den
/// vollen Text liest VoiceOver) — und rechts ein Statusfeld. Keine Kartenfläche, kein Glas, kein Schatten je Zeile: Der Ring läuft
/// um die ganze Zeile (Radius 16, E8).
///
/// **Leistung (B-589):** Das Standbildmaß rechnet die Seite **einmal** (`TVDetailStageMetrics`) und reicht es
/// herein; die Zeile hat keinen `GeometryReader` und kein `ViewThatFits`. Die Liste ist ein `VStack` und
/// baut alle Zeilen sofort; jede Zeile bestellt ihr Standbild mit ihrem Aufbau.
///
/// **Fokus:** Der Fokus ändert am Inhalt der Zeile nichts (B-957); den Ring zeichnet der Knopfstil. Es gibt keine
/// gemeinsame Fokusbindung über alle Zeilen. Nur die bevorzugte
/// Zeile des Weiterschauen-Einstiegs bekommt von der Seite eine Bindung (`TVSeriesDetailLayout`).
struct TVSeriesEpisodeRow: View {
    let presentation: SeriesEpisodePresentation
    let requiresStartChoice: Bool
    /// Standbildmaß, einmal von der Seite gerechnet (`TVDetailStageMetrics.episodeArtworkSize`).
    let artworkSize: CGSize
    let onPlay: (PlaybackResumePolicy) -> Void
    /// Meldet eine nicht ladbare Bildadresse (B-753); B-902 PR 5b.
    var onImageUnavailable: ((String, PosterFailureKind) -> Void)?
    /// Nur für die bevorzugte Zeile des Weiterschauen-Einstiegs gesetzt (B-495): Die Zeile bindet sich an den
    /// Fokuszustand der Seite, damit der Startfokus auf ihr liegen kann. Alle anderen Zeilen bleiben ungebunden.
    var preferredFocus: FocusState<TVSeriesFocusTarget?>.Binding?
    /// Die Bindung des Dialogs an die Seite (B-908 P5d-3a, F2): Der Dialog hält das Angebot dieser Folge beim Öffnen fest,
    /// schließt bei einem geänderten Angebot und antwortet nur, wenn das Festgehaltene dem Angebot von jetzt noch gleicht.
    /// Vorgabe `nil`: wörtlich der bisherige Weg.
    var startChoice: StartChoiceBinding?

    @State private var isShowingStartChoice = false
    @State private var choiceGate = StartChoiceGate()
    @Environment(\.startChoiceProbe) private var choiceProbe

    var body: some View {
        // Kennung der Öffnung beim Aufbau der Antwortaktionen erfasst.
        let opening = choiceGate.active?.id
        // swiftlint:disable:next redundant_discardable_let
        let _ = reportToProbe(opening: opening)
        Button(action: startPlayback) {
            TVSeriesEpisodeRowLabel(presentation: presentation, artworkSize: artworkSize, onImageUnavailable: onImageUnavailable)
        }
        .buttonStyle(.iptvTvFocus(cornerRadius: TVDetailStageMetrics.episodeRadius))
        .modifier(PreferredEpisodeFocus(binding: preferredFocus))
        .accessibilityLabel(Text(accessibilityLabel))
        .accessibilityHint(Text("Spielt diese Folge ab"))
        .playbackStartConfirmation(
            isPresented: presentation(opening: opening),
            onContinue: { answer(.automatic, opening: opening) },
            onRestart: { answer(.fromStart, opening: opening) }
        )
        .onChange(of: startChoice?.now()) {
            // Die Entwertung gilt der Öffnung dieser Darstellung und liest das Angebot live.
            if choiceGate.invalidate(opening: opening, now: startChoice?.now()) { isShowingStartChoice = false }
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

    /// Zeilen-Start-Wahl (Muster `SeriesEpisodeRow.startPlayback`, iOS/iPadOS-Pendant): NUR bei
    /// tatsächlich vorhandenem Resume-Punkt erscheint der Dialog — sonst startet der Tap direkt.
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

    /// „Folge <Nr>, <Titel>, <Dauer>, Beschreibung, Gesehen/Als Nächstes“ — mit dem vollen Wort „Folge“ (anders als
    /// die kompakte Titelzeile), der Status immer als Text; VoiceOver liest die volle Beschreibung unabhängig vom
    /// Fokus.
    private var accessibilityLabel: String { Self.accessibilityLabel(for: presentation) }

    /// Die gesprochene Ansage der Zeile als Funktion der Darstellung (B-908 P5d-3a, F11): Text unverändert.
    static func accessibilityLabel(for presentation: SeriesEpisodePresentation) -> String {
        var parts: [String] = []
        // DES-0013: Rückfalltitel „Folge N“ nicht ein zweites Mal ansagen.
        if presentation.title != presentation.episode.episodeLabel {
            if let number = presentation.episode.episodeNumber {
                parts.append(String(localized: "Folge \(number.formatted())"))
            } else {
                parts.append(presentation.episode.episodeLabel)
            }
        }
        parts.append(presentation.title)
        if let durationText = presentation.durationText {
            parts.append(durationText)
        }
        if let plot = presentation.normalizedPlot {
            parts.append(plot)
        }
        if let statusText = presentation.tvStatusText {
            parts.append(statusText)
        }
        return parts.joined(separator: ", ")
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

    /// Prüfnaht (nur Tests und DEBUG-Prüfstand): meldet Tipp-Weg, den echten Antwort-Weg des Dialogs, „ist offen“ und
    /// die Ansage.
    private func reportToProbe(opening: Int?) {
        choiceProbe?.observe(
            StartChoiceProbe.Frame(
                place: .row(presentation.id), announcement: accessibilityLabel, requiresChoice: requiresStartChoice,
                tap: startPlayback, answer: { answer($0, opening: opening) }, cancel: { presentation(opening: opening).wrappedValue = false },
                isOpen: { isShowingStartChoice }
            )
        )
    }
}

/// Der Inhalt der Zeile; hängt nicht vom Fokus ab (B-957), damit Umbruch und Höhe beim Durchscrollen gleich bleiben.
private struct TVSeriesEpisodeRowLabel: View {
    let presentation: SeriesEpisodePresentation
    let artworkSize: CGSize
    var onImageUnavailable: ((String, PosterFailureKind) -> Void)?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(alignment: .top, spacing: TVDetailStageMetrics.episodeContentGap) {
            thumbnail
            VStack(alignment: .leading, spacing: Spacing.s8) {
                Text(titleLine)
                    .font(TextRole.lineTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .lineLimit(1)
                metadataLine
                episodeDescription
            }
            // Mindestens so hoch wie das Standbild; mit Beschreibung fest zwei Zeilen darunter (B-957).
            .frame(maxWidth: .infinity, minHeight: artworkSize.height, alignment: .topLeading)
            statusIcon
        }
        .padding(TVDetailStageMetrics.episodeRowInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(RoundedRectangle(cornerRadius: TVDetailStageMetrics.episodeRadius, style: .continuous))
    }

    // MARK: - Standbild

    private var thumbnail: some View {
        thumbnailImage
            .frame(width: artworkSize.width, height: artworkSize.height)
            .clipShape(RoundedRectangle(cornerRadius: TVDetailStageMetrics.episodeRadius, style: .continuous))
            .overlay(alignment: .bottom) {
                if let progress = progressValue {
                    CardProgressBar(progress: progress)
                }
            }
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var thumbnailImage: some View {
        if let imageURL = presentation.imageURL, let url = URL(string: imageURL) {
            // B-823: Über den Bilderspeicher, damit Folgenbilder auch ohne Netz erscheinen.
            CachedPosterImage(
                url: url, targetSize: artworkSize,
                onUnavailable: onImageUnavailable.map { report in { report(imageURL, $0) } },
                fillsTarget: true
            ) { image in
                image
                    .resizable()
                    .scaledToFill()
            } placeholder: {
                thumbnailFallback
            }
            .id(url)
        } else {
            thumbnailFallback
        }
    }

    /// Ohne Standbild: flache Fläche 2 mit der Folgenbezeichnung, in beiden Modi lesbar (kein Farbverlauf).
    private var thumbnailFallback: some View {
        ZStack {
            DesignTokens.surface2(for: colorScheme)
            Text(presentation.episode.episodeLabel)
                .font(TextRole.meta.font.weight(.bold))
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .multilineTextAlignment(.center)
                .padding(Spacing.s8)
        }
    }

    /// Volle Spur bei „Gesehen“ (`isFinished`), sonst der laufende Fortschritt; fehlt beides, entfällt der Balken.
    private var progressValue: Double? {
        if presentation.isFinished { return 1 }
        return presentation.progressFraction
    }

    // MARK: - Textzeilen

    /// „<Nr> · <Titel>“ — die reine Zahl statt des lokalisierten `episodeLabel`s („Folge 3“); fehlt die Nummer
    /// (dünnere M3U-Daten), degradiert die Zeile auf das Label selbst.
    private var titleLine: String {
        // DES-0013: Ist der Titel nur der Rückfallwert „Folge N“, sagt er die Nummer schon.
        if presentation.title == presentation.episode.episodeLabel { return presentation.title }
        let number = presentation.episode.episodeNumber.map(String.init) ?? presentation.episode.episodeLabel
        return "\(number) · \(presentation.title)"
    }

    /// „<Dauer> · <Status>“ — beide Teile entfallen unabhängig voneinander; die Zeile entfällt ganz, wenn nichts
    /// übrig bleibt. Der Status steht als **Text** (nie nur Symbol oder Farbe).
    @ViewBuilder
    private var metadataLine: some View {
        let parts = [presentation.durationText, presentation.tvStatusText].compactMap { $0 }
        if !parts.isEmpty {
            Text(parts.joined(separator: " · "))
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var episodeDescription: some View {
        if let plot = presentation.normalizedPlot {
            Text(plot)
                .font(TextRole.description.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                // Feste Zeilenzahl mit reserviertem Platz: Kürzere Texte machen die Zeile nicht niedriger (B-957).
                .lineLimit(TVDetailStageMetrics.episodeDescriptionLines, reservesSpace: true)
                .multilineTextAlignment(.leading)
        }
    }

    /// Statusfeld rechts: Haken bei „Gesehen“, Pfeil bei „Als Nächstes“ — in Textfarbe sekundär, nie Amber (A6);
    /// rein dekorativ, der Status steht als Text in der Meta-Zeile und in der Ansage. Das Feld hält seine Breite
    /// immer, damit der Text nicht springt.
    private var statusIcon: some View {
        Image(systemName: statusSymbol ?? "circle")
            .font(TextRole.lineTitle.font.weight(.bold))
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .opacity(statusSymbol == nil ? 0 : 1)
            .frame(width: TVDetailStageMetrics.episodeStatusBox, height: TVDetailStageMetrics.episodeStatusBox)
            .accessibilityHidden(true)
    }

    private var statusSymbol: String? {
        if presentation.isFinished { return "checkmark" }
        if presentation.isLatest { return "play.fill" }
        return nil
    }
}

extension SeriesEpisodePresentation {
    /// Status als Text — „Gesehen“ schlägt „Als Nächstes“; sonst keiner.
    var tvStatusText: String? {
        if isFinished { return String(localized: "Gesehen") }
        if isLatest { return String(localized: "Als Nächstes") }
        return nil
    }

    /// Die Beschreibung ohne Rand-Leerraum; leer heißt keine.
    var normalizedPlot: String? {
        guard let plot = plot?.trimmingCharacters(in: .whitespacesAndNewlines), !plot.isEmpty else { return nil }
        return plot
    }
}

/// Bindet die bevorzugte Zeile an den Fokuszustand der Seite; ohne Bindung bleibt die Zeile unverändert. Die Bindung
/// selbst (`$focusedControl`) ist für alle Zeilen dieselbe; **welche** Zeile sie bekommt, folgt dem Einstieg (`entry`)
/// und wird bei jeder Auswertung der Seite neu bestimmt: Ein Staffelwechsel (die bevorzugte Folge steht dann nicht mehr
/// in der Liste) oder neuer Fortschritt (die bevorzugte Folge ist dann eine andere oder keine mehr) verschiebt sie. Beim
/// Staffelwechsel liegt der Fokus auf dem Chip, nie auf der Zeile (`testStaffelwechselAmWeiterschauenEinstiegVerliertDenFokusNicht`).
/// Der Zweig dieses Modifiers wechselt dabei; ob der Fokus eine Zeile überlebt, die ihre Bindung **während** sie den Fokus
/// hat verliert (Rückkehr aus der Wiedergabe mit neuem Fortschritt), ist nicht abgedeckt und gehört in die Geräteabnahme.
private struct PreferredEpisodeFocus: ViewModifier {
    let binding: FocusState<TVSeriesFocusTarget?>.Binding?

    @ViewBuilder
    func body(content: Content) -> some View {
        if let binding {
            content.focused(binding, equals: .preferredEpisode)
        } else {
            content
        }
    }
}
