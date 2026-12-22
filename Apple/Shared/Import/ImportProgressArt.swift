import SwiftUI
import IPTVDesignSystem
import IPTVModels
import IPTVPresentation
import IPTVSync

// Gemeinsame Bausteine der Import-Screens (iPhone, iPad, Apple TV und Quellenwechsel). Leinwand-
// Stand (B-898 R10a-7, Nutzerentscheid N7a; B-970): flacher Ring mit dem App-Glyph in der Mitte,
// Wortmarke darunter, Zählerzeile, festes Stufenraster — ohne Schein, Verlauf und Schimmer. Farben
// nur über Rollen (Fortschritt in Text primär, Flächen, Text), keine Systemfarben.
//
// EHRLICHKEITS-REGEL (Produktentscheidung 2026-07-24): Eine Gesamtzahl existiert im Importer nicht —
// `ImportProgressEvent` meldet ausschließlich den bereits geschriebenen Bestand (`stageProgress`),
// nie eine erwartete Gesamtmenge (die steht bei M3U erst nach vollständigem Parsen fest). Ring und
// Leiste laufen deshalb UNBESTIMMT; die Zählerzeile nennt die tatsächlich geladene Menge statt einer
// erfundenen Prozentzahl.

// MARK: - Fortschrittsring

/// Flacher Ring (Spur plus Bogen in Text primär) mit dem App-Glyph in der Mitte (B-970).
///
/// Läuft: Der Bogen kreist (`Motion.ringRotation`) und wird im eigenen Takt (`Motion.ringBreath`)
/// länger und kürzer. Erfolg (Haken): Der Bogen schließt sich zum vollen Kreis, danach ersetzt der
/// Haken den Glyph, ohne Federn. Jeder andere Endzustand: Der Bogen blendet aus, das Symbol ein.
/// Die Drehung läuft unter dem geschlossenen Kreis weiter; ein voller Kreis sieht in jeder Lage
/// gleich aus, so springt nichts beim Anhalten. Bewegung reduzieren: Teilbogen steht still, Glyph
/// und Symbol blenden nur über.
struct ImportProgressRing: View {
    let size: CGFloat
    /// `false` in den Endzuständen.
    let isRunning: Bool
    /// Symbol für die Endzustände (Haken/Ausrufezeichen); im laufenden Zustand ungenutzt.
    var endStateSymbol: String?
    /// Farbe des Endzustands; jeder Aufrufer setzt sie ausdrücklich (keine Systemfarbe als Vorgabe).
    let endStateColor: Color
    /// Dauer des Schließens nach Erfolg.
    var closeDuration: TimeInterval = Motion.ringClose

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spin = false
    @State private var breathe = false

    /// Strichstärke folgt der Ringgröße (Verhältnis, keine Abstandsskala).
    private var lineWidth: CGFloat { size * 0.05 }
    /// Nur ein Erfolg schließt den Ring; Fehler und Warnstufen nicht.
    private var closes: Bool { !isRunning && endStateSymbol == "checkmark" }
    private var showsArc: Bool { isRunning || closes }
    private var showsSymbol: Bool { !isRunning && endStateSymbol != nil }

    /// Bogenende: voller Kreis nach Erfolg, sonst zwischen 18 % und 65 % atmend.
    private var arcEnd: CGFloat {
        if closes { return 1 }
        if reduceMotion { return 0.66 }
        return breathe ? 0.65 : 0.18
    }

    var body: some View {
        ZStack {
            // Ruhespur des Rings: Fläche 2, flach.
            Circle()
                .stroke(DesignTokens.surface2(for: scheme), lineWidth: lineWidth)

            Circle()
                .trim(from: 0, to: arcEnd)
                .stroke(
                    DesignTokens.primaryText(for: scheme),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                .rotationEffect(.degrees(spin ? 270 : -90))
                .animation(
                    reduceMotion ? nil : .linear(duration: Motion.ringRotation).repeatForever(autoreverses: false),
                    value: spin
                )
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: Motion.ringBreath).repeatForever(autoreverses: true),
                    value: breathe
                )
                .animation(reduceMotion ? nil : .easeInOut(duration: closeDuration), value: closes)
                .opacity(showsArc ? 1 : 0)
                .animation(Motion.fadeAnimation, value: showsArc)

            LuminaTVGlyphView(style: .flat(for: scheme), size: size * 0.44)
                .opacity(showsSymbol ? 0 : 1)
                .animation(Motion.fadeAnimation, value: showsSymbol)

            if let endStateSymbol {
                Image(systemName: endStateSymbol)
                    // raster-ausnahme: Symbol folgt der Ringgröße
                    .font(.system(size: size * 0.3, weight: .bold))
                    .foregroundStyle(endStateColor)
                    .scaleEffect(showsSymbol || reduceMotion ? 1 : 0.92)
                    .opacity(showsSymbol ? 1 : 0)
                    .animation(symbolAnimation, value: showsSymbol)
            }
        }
        .frame(width: size, height: size)
        .onAppear { startMotion() }
        // Erneuter Lauf (Warteschlange, Erneut versuchen): Das Schließen hat das Atmen ersetzt,
        // ein Umschalten startet es neu.
        .onChange(of: isRunning) { _, running in
            if running { breathe.toggle() }
        }
        .accessibilityHidden(true) // Der Zustand wird über Titel, Zählerzeile und Raster vorgelesen.
    }

    /// Das Symbol kommt erst, wenn der Glyph ausgeblendet ist, damit beide nie übereinander stehen.
    private var symbolAnimation: Animation {
        guard !reduceMotion else { return Motion.fadeAnimation }
        return .easeOut(duration: Motion.fade).delay(Motion.fade)
    }

    private func startMotion() {
        guard !reduceMotion else { return }
        spin = true
        breathe = true
    }
}

// MARK: - Gestaffelter Eintritt

/// Blendet eine Inhaltsgruppe nach `Motion.staggerStep` × `step` ein (B-970, Quellenwechsel): Der
/// Boden steht ab dem ersten Bild, die Inhalte kommen kurz nacheinander. Bewegung reduzieren: nur
/// Überblendung, ohne Versatz.
struct StaggeredReveal: ViewModifier {
    let isRevealed: Bool
    let step: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(isRevealed ? 1 : 0)
            .offset(y: isRevealed || reduceMotion ? 0 : Spacing.s8)
            .animation(.easeOut(duration: Motion.fade).delay(Motion.staggerStep * Double(step)), value: isRevealed)
    }
}

extension View {
    func staggeredReveal(_ isRevealed: Bool, step: Int) -> some View {
        modifier(StaggeredReveal(isRevealed: isRevealed, step: step))
    }
}

// MARK: - Wortmarke und Zählerzeile

/// Wortmarke „LuminaTV“ unter dem Ring (B-970): „Lumina“ in Text primär, „TV“ in Akzent.
struct ImportWordmark: View {
    var font: Font = .statePanelWordmark

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 0) {
            Text(verbatim: "Lumina")
                .foregroundStyle(DesignTokens.primaryText(for: scheme))
            Text(verbatim: "TV")
                .foregroundStyle(DesignTokens.accent(for: scheme))
        }
        .font(font)
        .accessibilityElement()
        .accessibilityLabel(Text(verbatim: "LuminaTV"))
    }
}

/// Zählerzeile des Imports („8.412 Titel geladen“): nur Katalogstufen, nie die Sendungen des
/// Programmführers. Nur die Ziffern rollen. Solange nichts gemeldet wurde, hält die Zeile ihre Höhe.
struct ImportCountLine: View {
    let count: Int?
    let font: Font

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(verbatim: CountedText.titlesLoaded(count ?? 0))
            .font(font)
            .monospacedDigit()
            .contentTransition(.numericText(value: Double(count ?? 0)))
            .foregroundStyle(DesignTokens.secondaryText(for: scheme))
            .multilineTextAlignment(.center)
            .opacity(count == nil ? 0 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: Motion.fade), value: count)
            .accessibilityHidden(count == nil)
            .accessibilityAddTraits(.updatesFrequently)
    }
}

// MARK: - Shimmer-Leiste

/// Unbestimmte Fortschrittsleiste: ein flaches Segment in Text primär wandert über die Spur (Fläche 2). Bewusst
/// KEIN prozentualer Füllstand (siehe Ehrlichkeits-Regel oben). Reduce Motion zeigt eine ruhige,
/// teilgefüllte Spur ohne Bewegung. Auf dem iPhone entfällt die Leiste (der Ring trägt den Lauf);
/// Apple TV und Quellenwechsel zeigen sie weiter, nun ohne Verlauf.
struct ImportShimmerBar: View {
    let width: CGFloat
    let height: CGFloat

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var slide = false

    var body: some View {
        let segment = width * 0.38
        ZStack(alignment: .leading) {
            Capsule()
                .fill(DesignTokens.surface2(for: scheme))
                .frame(width: width, height: height)

            Capsule()
                .fill(DesignTokens.primaryText(for: scheme))
                .frame(width: segment, height: height)
                .offset(x: reduceMotion ? 0 : (slide ? width - segment : 0))
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: 1.9).repeatForever(autoreverses: true),
                    value: slide
                )
        }
        .frame(width: width, height: height)
        .clipShape(Capsule())
        .onAppear { slide = true }
        .accessibilityHidden(true)
    }
}

// MARK: - Stufenraster

/// Festes Stufenraster (B-970): Alle Stufen der Quellenart stehen von Anfang an da — Xtream 2×2,
/// M3U 1×2. Kompakte, einzeilige Kapseln „✓ Kanäle · 25“, alle gleich breit, nur so breit wie die
/// längste Stufe, zentriert (Nutzerentscheid 2026-12-18). Der Platz für die Zahl ist reserviert,
/// damit wachsende Zahlen die Kapseln nicht umbauen. Passen zwei Kapseln nicht nebeneinander oder
/// ist Bedienungshilfen-Schrift eingestellt, stehen sie untereinander. Der Stand steht im Zeichen
/// (Haken, Punkt, Warndreieck, Pünktchen, Strich, Kreuz, gestrichelter Kreis) und im VoiceOver-Satz,
/// nie nur in der Farbe; nur „entfällt“ steht zusätzlich als Wort.
struct ImportStageGridView: View {
    let rows: [ImportStageGrid.Row]
    let sourceKind: SourceKind?
    /// Basisgröße der Schrift (unterscheidet iPhone/iPad und Apple TV), skaliert über `typeScale`.
    var fontSize: CGFloat = ImportStageGridView.phoneFontSize
    /// Basisgröße auf iPhone und iPad.
    static let phoneFontSize: CGFloat = 14 // raster-ausnahme: Basis der Kapselschrift, skaliert über @ScaledMetric
    /// Umriss des wartenden Punkts.
    static let pendingDotStroke: CGFloat = 2 // raster-ausnahme: Linienstärke des Umrisspunkts
    /// Platzhalter für die breiteste zu erwartende Zahl.
    /// Mit derselben Formatierung wie die sichtbare Zahl, damit Gruppierungszeichen der Sprache mitzählen.
    /// Sechsstellig reicht für Kataloge und die allermeisten Programmführer; größere Zahlen machen die
    /// Kapsel breiter, im Grenzfall stehen die Kapseln dann untereinander.
    private static var countPlaceholder: String { 999_999.formatted() }

    /// Alle Texte, die hinter dem Namen stehen können. Die Kapsel reserviert die Breite des längsten,
    /// damit ihre Breite — und damit die Spaltenentscheidung — nie vom aktuellen Stand abhängt.
    private static var trailingCandidates: [String] {
        [countPlaceholder] + [statusText(.notApplicable)].compactMap { $0 }
    }

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// Dynamic-Type-Faktor relativ zu `.subheadline`; auf tvOS bleibt er 1.
    @ScaledMetric(relativeTo: .subheadline) private var typeScale: CGFloat = 1 // raster-ausnahme: Skalierungsfaktor, kein Maß

    private var scaledFontSize: CGFloat { fontSize * typeScale }

    var body: some View {
        EqualColumnsLayout(
            maxColumns: dynamicTypeSize.isAccessibilitySize ? 1 : ImportStageGrid.columnCount(for: rows.count),
            spacing: scaledFontSize * 0.6,
            fillsWidth: dynamicTypeSize.isAccessibilitySize
        ) {
            ForEach(rows) { row in
                chip(row)
            }
        }
    }

    private func chip(_ row: ImportStageGrid.Row) -> some View {
        HStack(spacing: scaledFontSize * 0.45) {
            marker(row.status)
            Text(verbatim: row.stage.importStage.gridTitle(kind: sourceKind))
                .foregroundStyle(foreground(row.status))
            if dynamicTypeSize.isAccessibilitySize { Spacer(minLength: scaledFontSize * 0.4) }
            ZStack(alignment: .trailing) {
                ForEach(Self.trailingCandidates, id: \.self) { candidate in
                    Text(verbatim: candidate).hidden()
                }
                Text(verbatim: trailingText(row.status) ?? "")
                    .foregroundStyle(DesignTokens.secondaryText(for: scheme))
                    .contentTransition(.numericText())
            }
            .monospacedDigit()
            .fontWeight(.semibold)
        }
        // raster-ausnahme: Kapselschrift = Basis mal Dynamic-Type-Faktor
        .font(.system(size: scaledFontSize, weight: .bold))
        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
        .padding(.horizontal, scaledFontSize * 0.95)
        .padding(.vertical, scaledFontSize * 0.5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(background(row.status), in: Capsule())
        .overlay(Capsule().strokeBorder(DesignTokens.separator(for: scheme)))
        .animation(Motion.fadeAnimation, value: row.status)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(accessibilityText(row)))
    }

    @ViewBuilder
    private func marker(_ status: ImportStageGrid.Status) -> some View {
        let side = scaledFontSize * 0.9
        ZStack {
            switch status {
            case .done:
                Image(systemName: "checkmark")
                    // raster-ausnahme: Symbol folgt der Kapselschrift
                    .font(.system(size: scaledFontSize * 0.9, weight: .heavy))
                    .foregroundStyle(DesignTokens.primaryText(for: scheme))
            case .running:
                ImportPulsingDot(diameter: scaledFontSize * 0.58, color: DesignTokens.primaryText(for: scheme))
            case .skipped:
                Image(systemName: "exclamationmark.triangle.fill")
                    // raster-ausnahme: Symbol folgt der Kapselschrift
                    .font(.system(size: scaledFontSize * 0.85, weight: .bold))
                    .foregroundStyle(DesignTokens.secondaryText(for: scheme))
            case .checking:
                Image(systemName: "ellipsis")
                    // raster-ausnahme: Symbol folgt der Kapselschrift
                    .font(.system(size: scaledFontSize * 0.85, weight: .bold))
                    .foregroundStyle(DesignTokens.secondaryText(for: scheme))
            case .notApplicable:
                Image(systemName: "minus")
                    // raster-ausnahme: Symbol folgt der Kapselschrift
                    .font(.system(size: scaledFontSize * 0.85, weight: .bold))
                    .foregroundStyle(DesignTokens.secondaryText(for: scheme))
            case .interrupted:
                Image(systemName: "xmark")
                    // raster-ausnahme: Symbol folgt der Kapselschrift
                    .font(.system(size: scaledFontSize * 0.8, weight: .bold))
                    .foregroundStyle(DesignTokens.secondaryText(for: scheme))
            case .notReached:
                Circle()
                    .strokeBorder(
                        DesignTokens.secondaryText(for: scheme),
                        style: StrokeStyle(lineWidth: Self.pendingDotStroke, dash: [Self.pendingDotStroke, Self.pendingDotStroke])
                    )
                    .frame(width: scaledFontSize * 0.58, height: scaledFontSize * 0.58)
            case .pending:
                Circle()
                    .strokeBorder(DesignTokens.secondaryText(for: scheme), lineWidth: Self.pendingDotStroke)
                    .frame(width: scaledFontSize * 0.58, height: scaledFontSize * 0.58)
            }
        }
        .frame(width: side, height: side)
    }

    private func trailingText(_ status: ImportStageGrid.Status) -> String? {
        switch status {
        case .done(let count), .running(let count): count?.formatted()
        case .notApplicable: Self.statusText(status)
        case .pending, .skipped, .checking, .notReached, .interrupted: nil
        }
    }

    /// Wort für Stände ohne Zahl; `nil` für Stände, die eine Zahl oder nichts zeigen.
    private static func statusText(_ status: ImportStageGrid.Status) -> String? {
        switch status {
        case .skipped: String(localized: "übersprungen")
        case .checking: String(localized: "wird geprüft")
        case .notApplicable: String(localized: "entfällt")
        case .notReached: String(localized: "nicht erreicht")
        case .interrupted: String(localized: "abgebrochen")
        case .pending, .running, .done: nil
        }
    }

    private func accessibilityText(_ row: ImportStageGrid.Row) -> String {
        let title = row.stage.importStage.gridTitle(kind: sourceKind)
        switch row.status {
        case .pending:
            return String(localized: "\(String(title)): wartet")
        case .running(let count):
            if let count {
                return String(localized: "\(String(title)): wird geladen, bisher \(count.formatted())")
            }
            return String(localized: "\(String(title)): wird geladen")
        case .done(let count):
            if let count {
                return String(localized: "\(String(title)): abgeschlossen, \(count.formatted())")
            }
            return String(localized: "\(String(title)): abgeschlossen")
        case .skipped:
            return String(localized: "\(String(title)): übersprungen")
        case .checking:
            return String(localized: "\(String(title)): wird geprüft")
        case .notApplicable:
            return String(localized: "\(String(title)): entfällt")
        case .notReached:
            return String(localized: "\(String(title)): nicht erreicht")
        case .interrupted:
            return String(localized: "\(String(title)): abgebrochen")
        }
    }

    /// Name: erledigt und laufend Text primär, alles Übrige Text sekundär.
    private func foreground(_ status: ImportStageGrid.Status) -> Color {
        switch status {
        case .done, .running: DesignTokens.primaryText(for: scheme)
        case .pending, .skipped, .checking, .notApplicable, .notReached, .interrupted:
            DesignTokens.secondaryText(for: scheme)
        }
    }

    /// Fläche: begonnene Stufen liegen auf Fläche, alle anderen ohne Füllung auf dem Boden.
    private func background(_ status: ImportStageGrid.Status) -> Color {
        switch status {
        case .done, .running, .skipped, .interrupted: DesignTokens.elevatedBackground(for: scheme)
        case .pending, .checking, .notApplicable, .notReached: .clear
        }
    }
}

/// Raster mit gleich breiten Spalten und gleich hohen Zeilen (B-970). Passt das breiteste Element nicht
/// in eine Spalte, fällt es auf eine Spalte zurück — die Entscheidung hängt an der Breite des
/// breitesten Elements, nicht an der Summe, damit keine Kapsel überläuft.
struct EqualColumnsLayout: Layout {
    let maxColumns: Int
    let spacing: CGFloat
    /// `true`: Spalten füllen die angebotene Breite (Bedienungshilfen-Schrift); sonst so breit wie das
    /// breiteste Element, als Gruppe zentriert.
    var fillsWidth = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let grid = arrange(width: proposal.width, subviews: subviews)
        let height = grid.rowHeights.reduce(0, +) + spacing * CGFloat(max(grid.rowHeights.count - 1, 0))
        return CGSize(width: fillsWidth ? grid.width : grid.usedWidth, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty else { return }
        let grid = arrange(width: bounds.width, subviews: subviews)
        let originX = bounds.minX + max(0, (bounds.width - grid.usedWidth) / 2)
        var y = bounds.minY
        for (rowIndex, rowHeight) in grid.rowHeights.enumerated() {
            for column in 0..<grid.columns {
                let index = rowIndex * grid.columns + column
                guard index < subviews.count else { break }
                let x = originX + CGFloat(column) * (grid.columnWidth + spacing)
                subviews[index].place(
                    at: CGPoint(x: x, y: y),
                    proposal: ProposedViewSize(width: grid.columnWidth, height: rowHeight)
                )
            }
            y += rowHeight + spacing
        }
    }

    private struct Arrangement {
        let columns: Int
        let columnWidth: CGFloat
        let width: CGFloat
        let usedWidth: CGFloat
        let rowHeights: [CGFloat]
    }

    private func arrange(width proposedWidth: CGFloat?, subviews: Subviews) -> Arrangement {
        let widest = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let wanted = max(1, maxColumns)
        let width = proposedWidth.flatMap { $0.isFinite ? $0 : nil }
            ?? widest * CGFloat(wanted) + spacing * CGFloat(wanted - 1)
        let columns = ImportStageGrid.fittingColumns(
            widest: Double(widest), available: Double(width), spacing: Double(spacing), wanted: wanted
        )
        let available = (width - spacing * CGFloat(columns - 1)) / CGFloat(columns)
        let columnWidth = fillsWidth ? available : min(widest, available)
        let usedWidth = columnWidth * CGFloat(columns) + spacing * CGFloat(max(columns - 1, 0))
        let rowHeights = stride(from: 0, to: subviews.count, by: columns).map { start in
            subviews[start..<min(start + columns, subviews.count)]
                .map { $0.sizeThatFits(ProposedViewSize(width: columnWidth, height: nil)).height }
                .max() ?? 0
        }
        return Arrangement(columns: columns, columnWidth: columnWidth, width: width, usedWidth: usedWidth, rowHeights: rowHeights)
    }
}

/// Pulsierender Punkt der laufenden Stufe. Bewegung reduzieren: ruhiger, voll sichtbarer Punkt.
struct ImportPulsingDot: View {
    let diameter: CGFloat
    var color: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dim = false

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: diameter, height: diameter)
            .opacity(reduceMotion ? 1 : (dim ? 0.45 : 1))
            .animation(
                reduceMotion ? nil : .easeInOut(duration: Motion.stagePulse / 2).repeatForever(autoreverses: true),
                value: dim
            )
            .onAppear { dim = true }
    }
}

// MARK: - Ableitung aus dem Controller

extension ImportStageGrid.Stage {
    init(_ stage: ImportStage) {
        switch stage {
        case .channels: self = .channels
        case .vod: self = .movies
        case .series: self = .series
        case .epg: self = .guide
        }
    }

    var importStage: ImportStage {
        switch self {
        case .channels: .channels
        case .movies: .vod
        case .series: .series
        case .guide: .epg
        }
    }
}

extension ImportFlowController {
    /// Rasterzeilen der laufenden bzw. zuletzt gelaufenen Quelle (B-970).
    var stageGridRows: [ImportStageGrid.Row] {
        let layout: ImportStageGrid.Layout = switch sourceKind {
        case .xtream: .xtream
        case .m3uURL: .m3u
        case .stalker, nil: .reportedOnly
        }
        var reported: [ImportStageGrid.Stage: ImportStageGrid.Reported] = [:]
        for row in stageStates {
            switch row.status {
            case .pending: continue
            case .running: reported[.init(row.stage)] = .running(count: row.progressCount)
            case .done(let count): reported[.init(row.stage)] = .done(count: count)
            case .skipped: reported[.init(row.stage)] = .skipped
            }
        }
        let summaryNoAddress: Bool? = switch phase {
        case .finished(let summary):
            summary.epgSkipped
                && summary.epgSkipReason == .noAddressInPlaylist
                && !summary.partialFailures.contains(.epg)
        case .running, .failed, .queueSummary:
            nil
        }
        let run: ImportStageGrid.RunState = switch phase {
        case .running: .running
        case .finished, .queueSummary: .succeeded
        case .failed: .failed
        }
        return ImportStageGrid.rows(
            layout: layout,
            reported: reported,
            guideSkip: ImportStageGrid.guideSkipKnowledge(
                layout: layout, summaryNoAddress: summaryNoAddress, isRunning: run == .running
            ),
            run: run
        )
    }

    /// Bewegung der Filmstreifen (B-970): laufen beim Import, bremsen nach Erfolg weich aus, stehen
    /// nach einem Fehler sofort. Eine Warteschlangen-Bilanz gilt als Erfolg, wenn mindestens eine Quelle
    /// aktiviert wurde.
    var backdropActivity: FilmStripBackdrop.Activity {
        switch phase {
        case .running: .running
        case .finished: .finished
        case .failed: .stopped
        case .queueSummary(let summary): summary.succeededCount > 0 ? .finished : .stopped
        }
    }

    /// Gesamtzahl der geladenen Titel ohne Programmführer.
    var loadedTitleCount: Int? { ImportStageGrid.catalogCount(stageGridRows) }
}
