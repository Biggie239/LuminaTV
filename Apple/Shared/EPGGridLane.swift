import SwiftUI
import IPTVEPG
import IPTVModels
import IPTVSync
import IPTVDesignSystem
import IPTVPresentation

/// Inhalt einer Spur, wie der Speicher ihn liefert (drei Zustände).
nonisolated enum EPGGridLaneState: Equatable, Sendable {
    /// Noch nicht gelesen (oder nach einer Invalidierung geleert) — Spur ohne Inhalt.
    case notLoaded
    case loaded(EPGGridLaneData)
    /// Lesen schlug fehl; der Speicher versucht es verzögert erneut. Für den Nutzer wie `notLoaded`.
    case failed
}

/// Fertig zerlegte Spur — gerechnet abseits des Hauptthreads (`EPGGridViewStore`).
nonisolated struct EPGGridLaneData: Equatable, Sendable {
    let segments: [EPGGridLayout.Segment]
    /// `TimelineView(.explicit)`-Futter; beginnt immer mit `window.lowerBound`.
    let boundaries: [Date]
    let hasProgrammes: Bool
}

/// **Eine Senderspur.** Enthält nur Segmente; die Senderzelle ist ein führendes Overlay, das über
/// `visualEffect` am linken Rand haftet (im Spike belegt).
///
/// **Laufzustand je Spur, nicht je Raster**: `TimelineView(.explicit(boundaries))`
/// feuert nur, wenn in DIESER Spur eine Sendung beginnt oder endet. Balken und Restzeit tickt nur
/// die laufende Zelle selbst.
///
/// **`.equatable()`-Beweis** (wie `ChannelRow.==`): Die `onActivate`-Closure fängt `row`, und
/// `row.id` ist die `ForEach`-Identität (`"\(index)|\(channel.id)"`). Eine als „gleich"
/// übersprungene Spur hält damit nie eine Closure, die einen anderen Sender oder eine andere
/// Fensterposition meint. Verglichen werden ausschließlich Werte.
struct EPGGridLaneView: View, Equatable {
    let row: EPGGridRow
    let state: EPGGridLaneState
    let window: Range<Date>
    let metrics: EPGGridMetrics
    /// Was die Spur baut: sichtbarer Zeitraum (gerastert), Vorrat und Zellendeckel. Der Rest des
    /// 36-Stunden-Fensters bleibt leerer Platz derselben Breite.
    let render: EPGGridRender
    let isFavorite: Bool
    let onActivate: (EPGGridActivation) -> Void
    let onToggleFavorite: () -> Void
    #if os(tvOS)
    /// Fokus des Rasters (B-878 D). Nicht im Vergleich: Die Bindung zeigt immer auf denselben
    /// `@FocusState` der tvOS-Hülle.
    let focus: FocusState<EPGGridFocusID?>.Binding
    #endif

    @Environment(\.colorScheme) private var colorScheme

    nonisolated static func == (lhs: EPGGridLaneView, rhs: EPGGridLaneView) -> Bool {
        lhs.row == rhs.row && lhs.state == rhs.state && lhs.window == rhs.window
            && lhs.metrics == rhs.metrics && lhs.isFavorite == rhs.isFavorite
            && lhs.render.plan.build == rhs.render.plan.build && lhs.render.maxCount == rhs.render.maxCount
            && (!lhs.usesVisibleRange || lhs.render.plan.visible == rhs.render.plan.visible)
    }

    /// Nur eine Spur mit mehr Segmenten als Deckel hängt vom sichtbaren Zeitraum ab — alle anderen
    /// bauen ihren ganzen Vorrat und werden beim viertelstündlichen Wechsel übersprungen.
    private nonisolated var usesVisibleRange: Bool {
        if case .loaded(let data) = state { return data.segments.count > render.maxCount }
        return false
    }

    var body: some View {
        laneContent
            .frame(width: metrics.contentWidth(of: window), height: metrics.laneHeight, alignment: .leading)
            .overlay(alignment: .bottom) {
                Rectangle().fill(DesignTokens.separator(for: colorScheme)).frame(height: Spacing.hairline)
            }
            .overlay(alignment: .leading) {
                EPGChannelCell(
                    channel: row.channel, metrics: metrics, isFavorite: isFavorite,
                    onStart: { onActivate(.startChannel(row)) },
                    onScrollToNow: { onActivate(.scrollToNow) },
                    onToggleFavorite: onToggleFavorite
                )
                .visualEffect { content, proxy in
                    // Haftet am sichtbaren linken Rand: genau um den waagerechten Scrollversatz
                    // verschoben. Kein Zustand, kein Neuaufbau beim Scrollen.
                    let minX = proxy.frame(in: .scrollView(axis: .horizontal)).minX
                    return content.offset(x: max(0, -minX))
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(verbatim: row.channel.isRadio
                ? "\(row.channel.name), \(String(localized: "Radio"))" : row.channel.name))
    }

    @ViewBuilder
    private var laneContent: some View {
        #if os(tvOS)
        // tvOS: Platzhalter (lädt noch / Lesen gescheitert) und Leerspur (ohne EPG) sind DIESELBE
        // Ansicht im selben Zweig. Wechselte die Spur zwischen zwei getrennten Knöpfen, verlor das
        // System beim Fertigladen den Fokus und setzte ihn auf den Kopf (Fokusprotokoll)
        // — obwohl die Jetzt-Kennung dieselbe blieb.
        if case .loaded(let data) = state, data.hasProgrammes {
            programmeCells(data)
        } else {
            tvWholeLaneTarget(isEmptyLane: state != .notLoaded && state != .failed)
        }
        #else
        switch state {
        case .notLoaded, .failed:
            // „EPG lädt noch": Spur ohne Inhalt, keine Platzhalter-Animation (Plan §5).
            Color.clear
        case .loaded(let data):
            if !data.hasProgrammes, let only = data.segments.first {
                EPGEmptyLaneCell(metrics: metrics)
                    .frame(width: metrics.width(of: only.range))
                    .padding(.leading, metrics.columnWidth)
                    .contentShape(Rectangle())
                    .onTapGesture { onActivate(.startChannel(row)) }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("Keine Programmdaten"))
                    .accessibilityHint(Text("Startet den Sender"))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { onActivate(.startChannel(row)) }
            } else {
                programmeCells(data)
            }
        }
        #endif
    }

    #if os(tvOS)
    /// Das Jetzt-Ziel über das ganze Fenster: solange die Spur lädt ohne Inhalt, als
    /// Leerspur mit „Keine Programmdaten". Enthält den Cursor immer — die Achse springt nicht.
    private func tvWholeLaneTarget(isEmptyLane: Bool) -> some View {
        Button { onActivate(.startChannel(row)) } label: {
            ZStack(alignment: .leading) {
                if isEmptyLane {
                    EPGEmptyLaneCell(metrics: metrics)
                } else {
                    Color.clear
                }
            }
            .frame(width: metrics.width(of: window), height: metrics.laneHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.iptvTvFocus(cornerRadius: metrics.programme.cellRadius))
        .focused(focus, equals: EPGGridFocusID(lane: row.id, slot: .now))
        .padding(.leading, metrics.columnWidth)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(isEmptyLane ? Text("Keine Programmdaten") : Text("Sender starten"))
        .accessibilityHint(Text("Startet den Sender"))
        .accessibilityAddTraits(.isButton)
    }
    #endif

    private func programmeCells(_ data: EPGGridLaneData) -> some View {
        let slice = renderedSlice(of: data.segments)
        return TimelineView(.explicit(data.boundaries)) { context in
            HStack(spacing: 0) {
                Color.clear.frame(width: metrics.columnWidth + slice.leading)
                ForEach(slice.segments, id: \.range.lowerBound) { segment in
                    cell(for: segment, laneHasProgrammes: data.hasProgrammes, at: context.date)
                }
            }
        }
    }

    /// Sichtbare Segmente zuerst, dann Nachbarn nach außen im Vorrat (`EPGGridLayout.renderedSlice`),
    /// und die Breite davor. Die Segmente schließen lückenlos aneinander an; der Platz danach bleibt leer.
    private func renderedSlice(of segments: [EPGGridLayout.Segment]) -> (leading: CGFloat, segments: [EPGGridLayout.Segment]) {
        let capped = EPGGridLayout.renderedSlice(segments, plan: render.plan, maxCount: render.maxCount)
        guard let first = capped.first else { return (0, []) }
        return (metrics.width(of: window.lowerBound..<first.range.lowerBound), capped)
    }

    @ViewBuilder
    private func cell(
        for segment: EPGGridLayout.Segment, laneHasProgrammes: Bool, at boundary: Date
    ) -> some View {
        // Zustand zum Grenz-Zeitpunkt der Spur — zwischen zwei Grenzen ändert er sich nicht.
        let presentation = EPGGridCellPresentation.make(
            segment: segment, laneHasProgrammes: laneHasProgrammes, at: boundary
        )
        let width = metrics.width(of: segment.range)
        if presentation.activation == .none {
            Color.clear.frame(width: width)
                .accessibilityHidden(true)
        } else {
            Button {
                activate(segment: segment, laneHasProgrammes: laneHasProgrammes)
            } label: {
                EPGGridCell(
                    segment: segment, laneHasProgrammes: laneHasProgrammes,
                    kind: presentation.kind, state: presentation.state,
                    width: width, metrics: metrics
                )
                .equatable()
            }
            #if os(tvOS)
            // B-754: der Amber-Ring ist das einzige Fokus-Signal — keine helle, vergrößerte Kachel
            // (Nutzerentscheid 2026-11-14). R8b-1: Fokusradius gleich Zellradius (16 auf dem Apple TV).
            .buttonStyle(.iptvTvFocus(cornerRadius: metrics.programme.cellRadius))
            .focused(focus, equals: EPGGridFocusID(
                lane: row.id,
                slot: EPGGridFocusID.slot(for: segment, laneHasProgrammes: laneHasProgrammes, at: boundary)
            ))
            #else
            .buttonStyle(.plain)
            #endif
            .accessibilityAction(named: Text("Zur laufenden Sendung")) {
                onActivate(.scrollToNow)
            }
            .epgGridCellInfoActions(presentation.secondaryActivation, row: row, programme: segment.programme, onActivate: onActivate)
        }
    }

    /// Der Laufzustand wird **im Moment des Tippens** mit `Date.now` neu bestimmt (Plan §5): Die
    /// Spur kennt nur den letzten Grenz-Zeitpunkt.
    private func activate(segment: EPGGridLayout.Segment, laneHasProgrammes: Bool) {
        let presentation = EPGGridCellPresentation.make(
            segment: segment, laneHasProgrammes: laneHasProgrammes, at: .now
        )
        switch presentation.activation {
        case .startChannel: onActivate(.startChannel(row))
        case .showInfo:
            if let programme = segment.programme { onActivate(.showInfo(row, programme)) }
        case .none: break
        }
    }
}

// MARK: - Senderzelle

/// Haftende Senderzelle: Logo und Name (Entwurf; der Name behebt zugleich den Fall, dass ohne Logo
/// alle Sender dasselbe Platzhaltersymbol zeigten). Deckend, damit die Zellen darunter verschwinden.
struct EPGChannelCell: View {
    let channel: CachedChannelSnapshot
    let metrics: EPGGridMetrics
    let isFavorite: Bool
    let onStart: () -> Void
    let onScrollToNow: () -> Void
    let onToggleFavorite: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        #if os(tvOS)
        // tvOS: Die Senderspalte ist nicht fokussierbar (Plan §4) — sonst läge zwischen den Spuren
        // eine zweite Fokusreihe, und links/rechts fiele aus der Zeit heraus. Gestartet wird über
        // das Jetzt-Ziel jeder Spur; Favoriten bleiben in der Listenansicht.
        label
            .background(DesignTokens.background(for: colorScheme))
            .overlay(alignment: .trailing) {
                Rectangle().fill(DesignTokens.separator(for: colorScheme)).frame(width: Spacing.hairline)
            }
            // Der Sendername steht bereits am Spur-Container.
            .accessibilityHidden(true)
        #else
        Button(action: onStart) {
            label
        }
        .buttonStyle(.plain)
        .background(DesignTokens.background(for: colorScheme))
        .overlay(alignment: .trailing) {
            Rectangle().fill(DesignTokens.separator(for: colorScheme)).frame(width: Spacing.hairline)
        }
        .contextMenu {
            Button(
                isFavorite ? "Aus Favoriten entfernen" : "Zu Favoriten hinzufügen",
                systemImage: isFavorite ? "star.slash" : "star",
                action: onToggleFavorite
            )
        }
        // Der Sendername steht bereits am Spur-Container (nicht doppelt).
        .accessibilityLabel(Text("Sender starten"))
        .accessibilityValue(isFavorite ? Text("Favorit") : Text(verbatim: ""))
        .accessibilityAction(named: Text("Zur laufenden Sendung"), onScrollToNow)
        #endif
    }

    /// Senderspalte (R8b-1): Logofeld Kompakt nach Rasterbreite, Name in der Schriftrolle Mini, Stern neutral
    /// (Text sekundär, nie Amber — Annahme A3).
    private var label: some View {
        VStack(spacing: Spacing.s4) {
            EPGChannelLogo(
                logoURL: channel.logoURL, name: channel.name,
                slot: LogoFieldMetrics.slot(role: .compact, class: metrics.logoClass),
                epgIcon: channel.epgIconKey
            )
            .designMeasured("epg-logo")
            HStack(spacing: Spacing.s4) {
                if isFavorite {
                    Image(systemName: "star.fill")
                        .font(TextRole.mini.font)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                }
                if channel.isRadio { RadioGlyph() } // B-893 Teil 3: nur das Symbol; „Radio" sagt die Spur an
                Text(verbatim: channel.name)
                    .font(TextRole.mini.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .lineLimit(metrics.isAccessibilitySize ? 2 : 1)
                    .minimumScaleFactor(0.85)
                    .designMeasured("epg-name")
            }
            .padding(.horizontal, metrics.programme.channelNameInset)
        }
        .frame(width: metrics.columnWidth, height: metrics.laneHeight)
        .contentShape(Rectangle())
    }
}

/// Logo einer Sender-Zelle und der Info-Blätter: `ChannelLogoView` im Logofeld aus
/// `LogoFieldMetrics` (Senderspalte: Kompakt nach Rasterbreite; Info-Blatt: Klein, Apple TV Kompakt).
/// Die Spaltenbreite des Rasters (`EPGGridMetrics`) bleibt unverändert.
struct EPGChannelLogo: View {
    let logoURL: String?
    let name: String
    let slot: ChannelLogoSlot
    /// B-904 PR 3: Logo-Schlüssel des Senders, bewusst ohne Vorgabe (ein Aufrufer ohne ihn soll nicht kompilieren).
    let epgIcon: EPGIconKey?

    /// Info-Blatt: iPhone und iPad Klein (48 × 32), Apple TV Kompakt (96 × 64).
    static let infoSheetSlot = LogoFieldMetrics.slot(role: .small, class: .regular)
    static let tvInfoSheetSlot = LogoFieldMetrics.slot(role: .compact, class: .tv)

    var body: some View {
        ChannelLogoView(urlString: logoURL, name: name, slot: slot, epgIcon: epgIcon)
            .keyed()
    }
}

// MARK: - Zelle

/// **Eine Rasterzelle als reiner Wert** — keine Closure, kein Store (B-410/B-732-Klasse). Die
/// Aktion hängt am umschließenden `Button` der Spur.
///
/// Was sie zeigt und ansagt, entscheidet `EPGGridCellPresentation` (eine Regel für Anzeige UND
/// Ansage, Lehre aus B-787). Nur die **laufende** Zelle hat einen eigenen Minutentakt für Balken
/// und Restzeit.
struct EPGGridCell: View, Equatable {
    let segment: EPGGridLayout.Segment
    let laneHasProgrammes: Bool
    let kind: EPGGridCellPresentation.Kind
    let state: EPGGridLayout.ProgrammeState?
    let width: CGFloat
    let metrics: EPGGridMetrics

    @Environment(\.colorScheme) private var colorScheme
    /// tvOS: Fokus des umschließenden Knopfs (auf iOS immer `false`).
    @Environment(\.isFocused) private var isFocused

    nonisolated static func == (lhs: EPGGridCell, rhs: EPGGridCell) -> Bool {
        lhs.segment == rhs.segment && lhs.laneHasProgrammes == rhs.laneHasProgrammes
            && lhs.kind == rhs.kind && lhs.state == rhs.state && lhs.width == rhs.width
            && lhs.metrics == rhs.metrics
    }

    var body: some View {
        Group {
            if kind == .programme, state == .running {
                TimelineView(.everyMinute) { context in
                    content(presentation(at: context.date))
                }
            } else {
                content(presentation(at: .now))
            }
        }
        .frame(width: width, height: metrics.laneHeight)
    }

    private func presentation(at date: Date) -> EPGGridCellPresentation {
        EPGGridCellPresentation.make(segment: segment, laneHasProgrammes: laneHasProgrammes, at: date)
    }

    @ViewBuilder
    private func content(_ presentation: EPGGridCellPresentation) -> some View {
        let running = presentation.isRunning
        let past = presentation.state == .past
        let grid = metrics.programme
        // Eine Breitenentscheidung für Textstufe und Haftreserve.
        let level = running ? grid.remainingTimeLevel(cellWidth: width, textScale: metrics.labelScale) : nil
        let reserve = grid.stickyLabelReserve(level: level, textScale: metrics.labelScale)
        let shape = RoundedRectangle(cornerRadius: grid.cellRadius, style: .continuous)
        // Eine Ebene je Zelle wie vorher: Füllung, Grenze, Titel, Balken (Plan 9). Kein Glas, kein Schatten.
        ZStack(alignment: .topLeading) {
            shape.fill(fill(running: running, past: past, gap: presentation.kind == .gapContainingNow))
            if presentation.kind == .gapContainingNow {
                shape.strokeBorder(
                    DesignTokens.controlOutline(for: colorScheme),
                    style: StrokeStyle(lineWidth: Spacing.hairline, dash: [4, 3]) // raster-ausnahme: Strichmuster der Lücke
                )
            } else {
                shape.strokeBorder(DesignTokens.controlOutline(for: colorScheme), lineWidth: Spacing.hairline)
            }
            // Am Rand haftender Titel NUR für die laufende Zelle (eine je Spur): Ein `visualEffect`
            // je Zelle wird bei jedem Scroll-Bild neu ausgewertet und machte das schnelle Scrollen
            // messbar zäh. Ohne ihn verlöre aber eine lange laufende Sendung, die vor Stunden begann,
            // ihren Titel ganz aus dem Bild.
            // tvOS (B-878 D): auch die FOKUSSIERTE Zelle — eine fokussierte Sechs-Stunden-Sendung, die
            // links unter der Senderspalte beginnt, zeigte sonst nur das Ende ihres Titels. Es ist
            // höchstens eine Zelle zusätzlich, und am Fernseher scrollt die Achse nur in Schritten.
            if width >= 24 {
                if running || isFocused {
                    label(presentation, running: running, past: past, level: level)
                        .padding(.horizontal, grid.labelInsetHorizontal)
                        .padding(.vertical, grid.labelInsetVertical)
                        .visualEffect { [width, column = metrics.columnWidth, reserve] content, proxy in
                            let minX = proxy.frame(in: .scrollView(axis: .horizontal)).minX
                            return content.offset(x: ProgrammeGridMetrics.stickyLabelOffset(
                                scrollEdge: column, cellMinX: minX, cellWidth: width, reserve: reserve
                            ))
                        }
                } else {
                    label(presentation, running: running, past: past, level: level)
                        .padding(.horizontal, grid.labelInsetHorizontal)
                        .padding(.vertical, grid.labelInsetVertical)
                }
            }
            if running, let progress = presentation.progress {
                progressBar(progress)
            }
        }
        // Der haftende Titel darf nicht in die Nachbarzelle laufen.
        .clipShape(shape)
        .padding(.horizontal, grid.cellInsetHorizontal)
        .padding(.vertical, grid.cellInsetVertical)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: EPGGridSpeech.label(for: presentation)))
        .accessibilityHint(presentation.activation == .startChannel
                           ? Text("Startet den Sender") : Text("Zeigt Informationen zur Sendung"))
        .accessibilityAddTraits(.isButton)
    }

    /// Titel in der Rolle Beschreibung (halbfett), Zeit in der Rolle Klein mit Tabellenziffern. Vergangenes nicht
    /// über Deckkraft, sondern über Text sekundär (Kontrast).
    @ViewBuilder
    private func label(
        _ presentation: EPGGridCellPresentation, running: Bool, past: Bool,
        level: ProgrammeGridMetrics.RemainingTimeLevel?
    ) -> some View {
        let primary = DesignTokens.primaryText(for: colorScheme)
        let secondary = DesignTokens.secondaryText(for: colorScheme)
        VStack(alignment: .leading, spacing: metrics.programme.labelLineSpacing) {
            if presentation.kind == .gapContainingNow {
                Text("Keine Programminfo")
                    .font(TextRole.description.font.weight(.medium))
                    .foregroundStyle(secondary)
                    .lineLimit(1)
            } else {
                Text(verbatim: presentation.title ?? "")
                    .font(TextRole.description.font.weight(.semibold))
                    .foregroundStyle(past ? secondary : primary)
                    .lineLimit(metrics.isAccessibilitySize ? 2 : 1)
                if let range = presentation.timeRange {
                    timeLine(range: range, remaining: presentation.remainingMinutes, running: running, level: level)
                }
            }
        }
    }

    /// Zeitzeile. **Laufend: Restzeit zuerst, dann die Zeitspanne** (Vorrang der Restzeit): Bei Platzmangel
    /// entfällt zuerst die Zeitspanne, dann „noch“, zuletzt die Zeile (`ProgrammeGridMetrics.remainingTimeLevel`).
    /// Die Restzeit steht vorn, damit der haftende Titel sie auch dann zeigt, wenn nur das Zellende sichtbar ist.
    private func timeLine(
        range: Range<Date>, remaining: Int?, running: Bool, level: ProgrammeGridMetrics.RemainingTimeLevel?
    ) -> some View {
        let secondary = DesignTokens.secondaryText(for: colorScheme)
        let primary = DesignTokens.primaryText(for: colorScheme)
        return Group {
            if running, let remaining, let level {
                if level != .none {
                    HStack(spacing: 0) {
                        remainingText(remaining, short: level == .shortRemaining)
                            .fontWeight(.semibold)
                            .foregroundStyle(primary)
                        if level == .remainingAndRange {
                            Text(verbatim: " · \(EPGGridText.timeRange(range))")
                                .foregroundStyle(secondary)
                                .designReportedText("epg-range", EPGGridText.timeRange(range))
                        }
                    }
                }
            } else if running {
                Text(verbatim: EPGGridText.timeRange(range)).foregroundStyle(secondary)
            } else {
                Text(verbatim: EPGGridText.time(range.lowerBound)).foregroundStyle(secondary)
            }
        }
        .font(TextRole.small.font)
        .monospacedDigit()
        .lineLimit(1)
    }

    /// „noch 5 Min.“ bzw. Kurzform „5 Min“ (beide Sprachen in der Sprachtabelle). Neutral, nicht Amber (Annahme A3).
    private func remainingText(_ remaining: Int, short: Bool) -> some View {
        Group {
            if short {
                Text("\(String(remaining)) Min")
            } else {
                Text("noch \(String(remaining)) Min.")
            }
        }
        .designReportedText("epg-remaining", String(remaining))
        .designMeasured("epg-remaining-frame")
    }

    /// Flacher Balken (Plan 7.1: 4, Apple TV 8) in `actionFill` auf einer Spur; kein Zugänglichkeitselement.
    private func progressBar(_ progress: Double) -> some View {
        let grid = metrics.programme
        let barWidth = max(0, width - 2 * (grid.cellInsetHorizontal + grid.barInset))
        let value = progress.isFinite ? min(max(progress, 0), 1) : 0
        return Capsule().fill(DesignTokens.elevatedBackground(for: colorScheme))
            .frame(width: barWidth, height: grid.barHeight)
            .overlay(alignment: .leading) {
                Capsule().fill(DesignTokens.actionFill)
                    .frame(width: barWidth * value, height: grid.barHeight)
            }
            .padding(.leading, grid.barInset)
            .frame(maxHeight: .infinity, alignment: .bottom)
            .padding(.bottom, grid.barInset)
            .accessibilityHidden(true)
    }

    /// Füllung nach Rolle (Plan 7.1): vergangen Boden, kommend Fläche, laufend Fläche 2.
    private func fill(running: Bool, past: Bool, gap: Bool) -> Color {
        if gap { return .clear }
        if running { return DesignTokens.surface2(for: colorScheme) }
        return past ? DesignTokens.background(for: colorScheme) : DesignTokens.elevatedBackground(for: colorScheme)
    }
}

/// Spur eines Senders ohne Programmdaten: gestrichelt, Text am sichtbaren Rand (Entwurf).
private struct EPGEmptyLaneCell: View {
    let metrics: EPGGridMetrics

    @Environment(\.colorScheme) private var colorScheme

    private var hint: Text {
        #if os(tvOS)
        Text("Auswählen startet den Sender")
        #else
        Text("Tippen startet den Sender")
        #endif
    }

    var body: some View {
        let grid = metrics.programme
        let shape = RoundedRectangle(cornerRadius: grid.cellRadius, style: .continuous)
        ZStack(alignment: .topLeading) {
            shape.strokeBorder(
                DesignTokens.controlOutline(for: colorScheme),
                style: StrokeStyle(lineWidth: Spacing.hairline, dash: [4, 3]) // raster-ausnahme: Strichmuster der Leerspur
            )
            VStack(alignment: .leading, spacing: grid.labelLineSpacing) {
                Text("Keine Programmdaten")
                    .font(TextRole.description.font.weight(.medium))
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                hint
                    .font(TextRole.small.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
            .lineLimit(1)
            .padding(.horizontal, grid.labelInsetHorizontal)
            .padding(.vertical, grid.labelInsetVertical)
            .visualEffect { content, proxy in
                let minX = proxy.frame(in: .scrollView(axis: .horizontal)).minX
                return content.offset(x: max(0, metrics.columnWidth - minX))
            }
        }
        .padding(.horizontal, grid.cellInsetHorizontal)
        .padding(.vertical, grid.cellInsetVertical)
        .frame(height: metrics.laneHeight)
    }
}

// MARK: - Ansage

/// Setzt die Ansage-Reihenfolge von `EPGGridCellPresentation.speechOrder` in Text um.
enum EPGGridSpeech {
    static func label(for presentation: EPGGridCellPresentation) -> String {
        presentation.speechOrder.compactMap { part -> String? in
            switch part {
            case .title: return presentation.title
            case .timeRange: return presentation.timeRange.map(EPGGridText.spokenTimeRange)
            case .state(let state):
                switch state {
                case .running: return String(localized: "läuft jetzt")
                case .past: return String(localized: "bereits gelaufen")
                case .upcoming: return String(localized: "kommt noch")
                }
            case .noProgrammeInfo: return String(localized: "Keine Programminfo")
            case .noProgrammeData: return String(localized: "Keine Programmdaten")
            }
        }
        .joined(separator: ", ")
    }
}
