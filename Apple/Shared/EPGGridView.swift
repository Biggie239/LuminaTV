import SwiftUI
import IPTVEPG
import IPTVSync
import IPTVDesignSystem

/// Was die Spuren bauen: Bauplan und Zellendeckel (aus der sichtbaren Breite).
nonisolated struct EPGGridRender: Equatable, Sendable {
    let plan: EPGGridLayout.RenderPlan
    let maxCount: Int
}

/// **Der Bauplan als beobachtbarer Halter, nicht als Zustand des Rasters**.
///
/// Der sichtbare Zeitraum wechselt beim Scrollen jede Viertelstunde. Läge er im `@State` des
/// Rasters, würde dessen ganzer Rumpf samt aller Spuren-Closures bei jedem Wechsel neu ausgewertet
/// (gemessen: mehr lange Bilder als vorher). Hier beobachtet nur, wer ihn liest: Den sichtbaren
/// Teil lesen ausschließlich Spuren mit mehr Segmenten als Deckel — alle anderen bauen ihren ganzen
/// Vorrat und hängen nur am Vorrat, der sich in Vier-Stunden-Stufen ändert.
@MainActor @Observable
final class EPGGridRenderState {
    private(set) var build: Range<Date>?
    private(set) var visible: Range<Date>?
    private(set) var maxCount = 64

    func update(_ plan: EPGGridLayout.RenderPlan, maxCount: Int) {
        if build != plan.build { build = plan.build }
        if visible != plan.visible { visible = plan.visible }
        if self.maxCount != maxCount { self.maxCount = maxCount }
    }

    /// Bauplan für eine Spur. `dense`: Die Spur hat mehr Segmente als Deckel — nur dann zählt
    /// (und beobachtet sie) der sichtbare Zeitraum.
    func render(dense: Bool, fallback window: Range<Date>) -> EPGGridRender {
        let build = build ?? window
        let visible = dense ? (self.visible ?? build) : build
        return EPGGridRender(plan: EPGGridLayout.RenderPlan(build: build, visible: visible), maxCount: maxCount)
    }
}

/// Eine Spur des Rasters: Sender, Position in `channels` (für den Zap-Index) und Programmschlüssel.
///
/// **`id` folgt `ChannelGroupIndexedRow.id`** (`"\(index)|\(channel.id)"`): Alles, wovon ein Tipp
/// abhängt (`channel`, `windowIndex`), steckt damit in der `ForEach`-Identität — eine als „gleich"
/// übersprungene Spur hält nie eine Closure, die einen anderen Sender meint (Beweis wie
/// `ChannelRow.==`).
nonisolated struct EPGGridRow: Identifiable, Equatable, Sendable {
    let id: String
    let channel: CachedChannelSnapshot
    /// Position in `ChannelGroupScreen.channels` — nur so trifft der Zap-Kontext die echten
    /// Nachbarn (B-787 Befund B). Auf tvOS unter HD die **wahre** Fensterposition
    /// (`absoluteOffset`), nicht die Position in der gefilterten Liste; unter ★ `nil` — Favoriten
    /// liegen außerhalb des geladenen Fensters, der Player startet dann ohne Zap-Kontext.
    let windowIndex: Int?
    let lookup: LiveProgrammeLayout.ChannelLookup?
}

/// Was ein Tipp im Raster auslöst. Die Entscheidung trifft `EPGGridCellPresentation`; die Spur
/// reicht nur weiter.
enum EPGGridActivation {
    case startChannel(EPGGridRow)
    case showInfo(EPGGridRow, GridProgramme)
    case scrollToNow
}

/// Maße des Rasters (B-878). An die **verfügbare Breite** gebunden, nicht an die Size Class
/// (`app-resizability`): Ein iPad im schmalen Fenster bekommt die iPhone-Maße.
///
/// Dichte nach Entwurf: rund zwei Stunden sichtbar. Ab Accessibility-Größen wächst
/// die Punktzahl je Minute um die Hälfte, damit kurze Sendungen lesbar bleiben; Spur- und
/// Kopfhöhe wachsen mit der Schrift.
nonisolated struct EPGGridMetrics: Equatable, Sendable {
    let pointsPerMinute: Double
    let columnWidth: CGFloat
    let laneHeight: CGFloat
    let headerHeight: CGFloat
    /// Basismaße und Innenmaße nach Rolle (R8b-1, Plan 7.1): Klasse nach der verfügbaren Rasterbreite und der
    /// Schwelle 700, nicht nach der Fensterbreite (R8a-1, Fassung 2 F4). Die Zeitrechnung (Punkte je Minute,
    /// Schwelle, Strichschritt) bleibt hier.
    let programme: ProgrammeGridMetrics
    /// Schritt der beschrifteten Striche: 30 Minuten, solange die Beschriftung hineinpasst.
    let tickStep: TimeInterval
    let isAccessibilitySize: Bool
    /// Schriftfaktor der **Zeilenschrift** (`.caption`, Apple TV 1), nicht geklemmt: Die Restzeit-Stufe und die Haftreserve
    /// einer laufenden Zelle wachsen mit der tatsächlichen Textbreite.
    let labelScale: CGFloat

    /// Maßklasse des Senderlogos in der Senderspalte (Rolle Kompakt).
    var logoClass: LogoFieldClass { programme.fieldClass }

    static let wideThreshold: CGFloat = LogoFieldMetrics.gridRegularThreshold

    static func make(
        availableWidth: CGFloat, textScale: CGFloat, isAccessibilitySize: Bool,
        labelScale: CGFloat = 1 // raster-ausnahme: Standardfaktor der Zeilenschrift
    ) -> EPGGridMetrics {
        #if os(tvOS)
        // Apple TV (B-878 D, Plan §3): 8 pt je Minute — bei 1760 pt Breite rund 3 h sichtbar —,
        // Senderspalte mit Logo und Name, Spurhöhe für die tvOS-Schriftgrößen. tvOS kennt keine
        // Dynamic-Type-Stufen; die Maße sind fest.
        let programme = ProgrammeGridMetrics(fieldClass: .tv)
        return EPGGridMetrics(
            pointsPerMinute: 8, columnWidth: programme.columnWidth, laneHeight: programme.laneHeight,
            headerHeight: programme.headerHeight, programme: programme,
            tickStep: 30 * 60, isAccessibilitySize: false, labelScale: 1
        )
        #else
        let programme = ProgrammeGridMetrics(gridWidth: availableWidth)
        let wide = availableWidth >= wideThreshold
        let scale = programme.clampedTextScale(textScale, isAccessibilitySize: isAccessibilitySize)
        var ppm: Double = wide ? 4.5 : 2.6 // raster-ausnahme: Zeitmaßstab (Punkte je Minute, Plan 7.1)
        if isAccessibilitySize { ppm *= 1.5 }
        // Platz je Beschriftung: „14:30" in der Rolle Klein braucht rund 36 pt, dazu Luft.
        let labelSpacing = 64 * scale
        return EPGGridMetrics(
            pointsPerMinute: ppm,
            columnWidth: programme.columnWidth(isAccessibilitySize: isAccessibilitySize),
            laneHeight: programme.laneHeight(textScale: textScale, isAccessibilitySize: isAccessibilitySize),
            headerHeight: programme.headerHeight(textScale: textScale, isAccessibilitySize: isAccessibilitySize),
            programme: programme,
            tickStep: 30 * ppm >= labelSpacing ? 30 * 60 : 60 * 60,
            isAccessibilitySize: isAccessibilitySize,
            labelScale: labelScale
        )
        #endif
    }

    func x(for date: Date, in window: Range<Date>) -> CGFloat {
        columnWidth + CGFloat(EPGGridLayout.x(for: date, in: window, pointsPerMinute: pointsPerMinute))
    }

    func width(of range: Range<Date>) -> CGFloat {
        CGFloat(EPGGridLayout.width(of: range, pointsPerMinute: pointsPerMinute))
    }

    func contentWidth(of window: Range<Date>) -> CGFloat {
        columnWidth + CGFloat(EPGGridLayout.contentWidth(of: window, pointsPerMinute: pointsPerMinute))
    }

    /// Waagerechter Versatz, bei dem `date` direkt rechts der Senderspalte steht.
    func offset(showing date: Date, in window: Range<Date>) -> CGFloat {
        max(0, x(for: date, in: window) - columnWidth)
    }
}

/// **tvOS: Die Zeitachse gehorcht dem Fokus-Cursor** (B-878 D).
///
/// Das System-Fokusscrollen richtet eine überbreite Zelle (eine Sechs-Stunden-Sendung ist bei 8 pt
/// je Minute fast dreimal so breit wie das Bild) nach eigenem Ermessen aus — die Zeitachse sprang
/// dann um Stunden. Stattdessen legt die tvOS-Hülle hier den gewünschten linken Rand fest
/// (`lockedLeading`, aus `EPGFocusCursor.leadingTime`), und das Raster hält die waagerechte Achse
/// dort: Jede Abweichung durch das System-Fokusscrollen wird im selben Bild ohne Animation
/// zurückgesetzt (Muster B-841: nur das Abfangen im ersten Bild wirkt, `scrollDisabled` nicht).
///
/// Beobachtet werden nur `cursor` (von den Spuren, für ihr Fokusziel) und `lockedLeading` (vom
/// Raster); der genaue Rand ändert sich in jedem Scroll-Bild und bleibt unbeobachtet.
@MainActor @Observable
final class EPGGridFocusAxis {
    /// Der Zeit-Cursor: Hoch/runter bleibt er stehen, links/rechts folgt er der fokussierten Sendung.
    private(set) var cursor: Date
    /// Der linke Rand, den das Raster festhält. `nil`, bis die Hülle ihn zum ersten Mal setzt.
    private(set) var lockedLeading: Date?
    /// Genauer linker Rand und sichtbare Dauer, wie das Raster sie zuletzt gemessen hat.
    @ObservationIgnored private(set) var measuredLeading: Date?
    @ObservationIgnored private(set) var visibleSpan: TimeInterval = 0

    init(cursor: Date) {
        self.cursor = cursor
    }

    /// Sichtbarer Zeitraum rechts der Senderspalte — gemessen, sonst der festgehaltene Rand.
    var visible: Range<Date>? {
        guard let leading = measuredLeading ?? lockedLeading, visibleSpan > 0 else { return nil }
        return leading..<leading.addingTimeInterval(visibleSpan)
    }

    func moveCursor(to date: Date) {
        if cursor != date { cursor = date }
    }

    func lock(leading: Date) {
        if lockedLeading != leading { lockedLeading = leading }
    }

    func measure(leading: Date, span: TimeInterval) {
        measuredLeading = leading
        visibleSpan = span
    }
}

/// Merker für Werte, die sich bei jedem Scroll-Bild ändern, aber keinen Neuaufbau auslösen dürfen.
@MainActor
private final class EPGGridScrollTracker {
    /// Koordination der waagerechten Zeitachse (B-1006): hält Randzeit und Maßstab synchron,
    /// ohne bei jedem Scroll-Bild den SwiftUI-Zustand zu invalidieren.
    var axis = EPGGridHorizontalAxis()
}

/// Gerasterte Rohgeometrie des waagerechten `ScrollView` (ohne Maßstabs-Division im Transform-Closure, B-1006).
private struct EPGGridScrollSample: Equatable {
    let offsetX: Int
    let contentWidth: Int
    let containerWidth: Int
}

/// **Das EPG-Raster** (B-878 C) — Aufbau im Spike belegt:
///
/// ```text
/// ScrollView(.horizontal)                 ← Zeitachse
///   VStack
///     EPGTimeHeader                       ← oben fest: liegt außerhalb des senkrechten Bereichs
///     ScrollView(.vertical)               ← Senderachse
///       LazyVStack  ForEach(rows) Spur    ← Spur = nur Segmente; Senderzelle als haftendes Overlay
///   Overlay: Jetzt-Linie                  ← eigenes Blatt mit Minutentakt, unter der Spalte unsichtbar
/// Eckzelle über der Spalte                ← außerhalb des Scrollbereichs, deckend
/// ```
///
/// - **Achsensperre ohne UIKit:** Zwei senkrecht zueinander stehende Scrollbereiche entscheiden
///   die Wischrichtung selbst (B-459).
/// - **Kein gemeinsamer Takt** (B-410/B-732): Der Laufzustand hängt an der Spur, Balken und
///   Restzeit nur an der laufenden Zelle, die Jetzt-Linie an sich selbst.
/// - **Anfangsposition über `ScrollPosition`**, derselbe Weg wie „Jetzt ↺"; bei
///   geänderten Maßen bleibt die Zeit am linken Rand stehen.
struct EPGGridView<Lane: View>: View {
    let rows: [EPGGridRow]
    let window: Range<Date>
    /// Zählt hoch, wenn die Ansicht von außen auf „jetzt" springen soll (neuer Anker).
    let scrollToNowRequest: Int
    let onReachEnd: () -> Void
    /// tvOS: Achse, die dem Fokus-Cursor folgt (siehe `EPGGridFocusAxis`). Auf iOS `nil`.
    var focusAxis: EPGGridFocusAxis?
    let lane: (EPGGridRow, EPGGridMetrics, EPGGridRenderState) -> Lane

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1 // raster-ausnahme: Startwert der Schrift-Skalierung (Faktor, kein Maß)
    @ScaledMetric(relativeTo: .caption) private var labelScale: CGFloat = 1 // raster-ausnahme: Startwert der Zeilenschrift (Faktor, kein Maß)

    @State private var availableWidth: CGFloat = 0
    @State private var timePosition = ScrollPosition(idType: Never.self)
    @State private var tracker = EPGGridScrollTracker()
    /// Beginn des Tages am linken Rand — wechselt höchstens zwei- bis dreimal im Fenster.
    @State private var visibleDayStart: Date?
    /// Bauplan der Spuren: sichtbarer Zeitraum in Viertelstunden,
    /// Vorrat in Vier-Stunden-Stufen — beides ändert sich beim Scrollen nur in Stufen.
    @State private var renderState = EPGGridRenderState()

    var body: some View {
        VStack(spacing: 0) {
            if availableWidth > 0 {
                let metrics = currentMetrics
                dayRow(metrics: metrics)
                grid(metrics: metrics)
            } else {
                Color.clear
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            guard width > 0 else { return }
            availableWidth = width
            // Breitere Ansicht (Drehen, Fenstergröße): Bauplan und Deckel sofort an die neue
            // sichtbare Dauer anpassen — und vor dem ersten Bild des Rasters.
            updatePlan(leading: tracker.axis.leadingTime ?? EPGGridText.leadingTimeForNow(.now), metrics: currentMetrics)
        }
    }

    private var currentMetrics: EPGGridMetrics {
        EPGGridMetrics.make(
            availableWidth: availableWidth, textScale: textScale,
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize, labelScale: labelScale
        )
    }

    // MARK: - Tageszeile

    private func dayRow(metrics: EPGGridMetrics) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.s12) {
            Text(verbatim: EPGGridText.dayLabel(for: visibleDayStart ?? Date.now, now: .now))
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)
            Spacer(minLength: Spacing.s8)
            #if !os(tvOS)
            // tvOS: kein Knopf zwischen Umschalter und Raster — der erste Druck nach unten soll in
            // der laufenden Sendung der ersten Spur landen, nicht hier (B-878 D).
            Button {
                scrollToNow(metrics: metrics, animated: true)
            } label: {
                Label("Jetzt", systemImage: "arrow.counterclockwise")
                    .labelStyle(.titleAndIcon)
                    .font(TextRole.meta.font.weight(.semibold))
                    .foregroundStyle(DesignTokens.accent(for: colorScheme))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Zur aktuellen Uhrzeit"))
            #endif
        }
        // Rasterrand nach Fensterbreite (R8b-1); auf dem Apple TV trägt die Hülle den Rand 80 schon.
        .padding(.horizontal, dayRowMargin)
        .padding(.top, Spacing.s4)
        .padding(.bottom, Spacing.s4)
        .background(DesignTokens.background(for: colorScheme))
    }

    /// Rand der Tageszeile: auf iPhone und iPad der Rasterrand nach der verfügbaren Breite (20 unter 520, sonst 32),
    /// auf dem Apple TV 0 — dort sitzt die Zeile schon auf der Randlinie der Hülle.
    private var dayRowMargin: CGFloat {
        #if os(tvOS)
        0
        #else
        GridMetrics(windowWidth: availableWidth).margin
        #endif
    }

    // MARK: - Raster

    private func grid(metrics: EPGGridMetrics) -> some View {
        let frame = axisFrame(for: metrics)
        return ZStack(alignment: .topLeading) {
            timeScroll(metrics: metrics)
                .scrollIndicators(.hidden, axes: .horizontal)
                .scrollPosition($timePosition)
                .onScrollGeometryChange(for: EPGGridScrollSample.self) { geometry in
                    EPGGridScrollSample(
                        offsetX: Int((geometry.contentOffset.x + geometry.contentInsets.leading).rounded()),
                        contentWidth: Int(geometry.contentSize.width.rounded()),
                        containerWidth: Int(geometry.containerSize.width.rounded())
                    )
                } action: { _, sample in
                    handleScrollSample(sample, frame: frame, metrics: metrics)
                }
                .onScrollPhaseChange { _, phase in
                    handleScrollPhase(phase, frame: frame, metrics: metrics)
                }
                .onChange(of: frame, initial: true) { _, newFrame in
                    handleFrameChange(newFrame, metrics: metrics)
                }
                .onChange(of: scrollToNowRequest) {
                    scrollToNow(metrics: metrics, animated: false)
                }
                #if os(tvOS)
                .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, x in
                    holdAxis(at: x, metrics: metrics)
                }
                .onChange(of: focusAxis?.lockedLeading) { _, leading in
                    guard let leading else { return }
                    snap(to: metrics.offset(showing: leading, in: window))
                }
                #endif

            corner(metrics: metrics)
        }
    }

    /// Der waagerechte Scrollbereich (Zeitachse) mit Zeitleiste und senkrechtem Spurenbereich.
    private func timeScroll(metrics: EPGGridMetrics) -> some View {
        let contentWidth = metrics.contentWidth(of: window)
        return ScrollView(.horizontal) {
            VStack(spacing: 0) {
                EPGTimeHeader(window: window, metrics: metrics)
                    .equatable()
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(rows) { row in
                            lane(row, metrics, renderState)
                                .id(row.id)
                                .onAppear {
                                    if row.id == rows.last?.id { onReachEnd() }
                                }
                        }
                    }
                    .frame(width: contentWidth, alignment: .leading)
                    // Rotor „Sender": von Spur zu Spur, statt durch 70 Zellen je Spur zu wischen.
                    .accessibilityRotor(Text("Sender"), entries: rows, entryID: \.id, entryLabel: \.channel.name)
                }
                .scrollIndicators(.automatic, axes: .vertical)
                .overlay(alignment: .topLeading) {
                    // Nur so hoch wie die Spuren — nicht durch den leeren Raum darunter.
                    EPGNowLine(window: window, metrics: metrics)
                        .frame(maxHeight: CGFloat(rows.count) * metrics.laneHeight, alignment: .top)
                }
            }
            .frame(width: contentWidth)
        }
    }

    /// Deckende Ecke über der Senderspalte: Die Zeitleiste läuft darunter durch.
    private func corner(metrics: EPGGridMetrics) -> some View {
        Rectangle()
            .fill(DesignTokens.background(for: colorScheme))
            .frame(width: metrics.columnWidth, height: metrics.headerHeight)
            .overlay(alignment: .trailing) {
                Rectangle()
                    .fill(DesignTokens.separator(for: colorScheme))
                    .frame(width: Spacing.hairline)
            }
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(DesignTokens.separator(for: colorScheme))
                    .frame(height: Spacing.hairline)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: - Position

private extension EPGGridView {
    /// Sichtbare Dauer rechts der Senderspalte.
    func visibleSpan(_ metrics: EPGGridMetrics) -> TimeInterval {
        Double(max(0, availableWidth - metrics.columnWidth)) / metrics.pointsPerMinute * 60
    }

    func updatePlan(leading: Date, metrics: EPGGridMetrics) {
        let span = visibleSpan(metrics)
        renderState.update(
            EPGGridLayout.renderPlan(leadingTime: leading, visibleSpan: span, window: window),
            maxCount: EPGGridLayout.renderBudget(visibleSpan: span)
        )
    }

    func axisFrame(for metrics: EPGGridMetrics) -> EPGGridHorizontalAxis.Frame {
        EPGGridHorizontalAxis.Frame(
            pointsPerMinute: metrics.pointsPerMinute,
            contentWidth: Double(metrics.contentWidth(of: window)),
            window: window
        )
    }

    func handleScrollSample(
        _ sample: EPGGridScrollSample, frame: EPGGridHorizontalAxis.Frame, metrics: EPGGridMetrics
    ) {
        if focusAxis != nil {
            if let planTime = tracker.axis.observeExternallyControlled(offsetX: Double(sample.offsetX), in: frame) {
                applyPlanTime(planTime, metrics: metrics)
            }
            return
        }
        let geometry = EPGGridHorizontalAxis.Geometry(
            offsetX: Double(sample.offsetX),
            contentWidth: Double(sample.contentWidth),
            containerWidth: Double(sample.containerWidth)
        )
        apply(tracker.axis.receive(geometry: geometry, in: frame), metrics: metrics)
    }

    func handleScrollPhase(
        _ phase: ScrollPhase, frame: EPGGridHorizontalAxis.Frame, metrics: EPGGridMetrics
    ) {
        guard focusAxis == nil else { return }
        switch phase {
        case .interacting:
            apply(tracker.axis.userInteractionStarted(in: frame), metrics: metrics)
        case .idle:
            apply(tracker.axis.scrollBecameIdle(in: frame), metrics: metrics)
        case .tracking, .decelerating, .animating:
            break
        }
    }

    /// Erstposition „jetzt"; bei späteren Maß- oder Fensterwechseln (Falten, Drehen, Schriftgröße)
    /// bleibt die Zeit am linken Rand stehen statt eines Pixelversatzes (B-1006).
    func handleFrameChange(_ frame: EPGGridHorizontalAxis.Frame, metrics: EPGGridMetrics) {
        if focusAxis != nil {
            if tracker.axis.leadingTime == nil {
                scrollToNow(metrics: metrics, animated: false)
            }
            return
        }
        let action = tracker.axis.frameChanged(to: frame, fallbackNow: EPGGridText.leadingTimeForNow(.now))
        apply(action, metrics: metrics)
    }

    func scrollToNow(metrics: EPGGridMetrics, animated: Bool) {
        let leading = EPGGridText.leadingTimeForNow(Date.now)
        #if os(tvOS)
        if let focusAxis {
            // Die Achse gehört dem Fokus-Cursor: „jetzt" heißt dort, Rand UND Cursor neu setzen.
            focusAxis.moveCursor(to: Date.now)
            focusAxis.lock(leading: leading)
            _ = tracker.axis.observeExternallyControlled(
                offsetX: Double(metrics.offset(showing: leading, in: window)), in: axisFrame(for: metrics)
            )
            applyPlanTime(leading, metrics: metrics)
            snap(to: metrics.offset(showing: leading, in: window))
            return
        }
        #endif
        let action = tracker.axis.position(to: leading, in: axisFrame(for: metrics), animated: animated)
        apply(action, metrics: metrics)
    }

    func apply(_ action: EPGGridHorizontalAxis.Action, metrics: EPGGridMetrics) {
        if let planTime = action.planLeadingTime {
            applyPlanTime(planTime, metrics: metrics)
        }
        guard let targetX = action.scrollToX else { return }
        let x = CGFloat(targetX)
        if action.animated && !reduceMotion {
            withAnimation(.smooth) { timePosition.scrollTo(x: x) }
        } else {
            snap(to: x)
        }
    }

    func applyPlanTime(_ time: Date, metrics: EPGGridMetrics) {
        let day = Calendar.current.startOfDay(for: time)
        if day != visibleDayStart { visibleDayStart = day }
        updatePlan(leading: time, metrics: metrics)
    }

    /// Ohne Animation: Bei Falt-/Größenwechseln und auf tvOS soll der Versatz sofort sitzen,
    /// ohne gegen laufende Layout- oder System-Fokusanimationen zu arbeiten.
    func snap(to x: CGFloat) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { timePosition.scrollTo(x: x) }
    }

    #if os(tvOS)
    /// Misst den Rand für den Cursor und setzt jede Abweichung vom festgehaltenen Rand im selben
    /// Bild zurück — das System-Fokusscrollen kommt so nie zum Zug (siehe `EPGGridFocusAxis`).
    func holdAxis(at x: CGFloat, metrics: EPGGridMetrics) {
        guard let focusAxis else { return }
        let leading = window.lowerBound.addingTimeInterval(Double(x) / metrics.pointsPerMinute * 60)
        focusAxis.measure(leading: leading, span: visibleSpan(metrics))
        guard let locked = focusAxis.lockedLeading else { return }
        let target = metrics.offset(showing: locked, in: window)
        if abs(target - x) > 0.5 { snap(to: target) }
    }
    #endif
}

// MARK: - Texte

/// Formatierungen des Rasters an einer Stelle (Tag, Zeitspanne, Restzeit).
enum EPGGridText {
    /// „Heute, Sa. 14. Nov." — „Gestern"/„Morgen" entsprechend, sonst nur das Datum.
    static func dayLabel(for date: Date, now: Date) -> String {
        let day = EPGGridLayout.day(containing: date, now: now)
        let formatted = day.start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
        switch day.offsetFromToday {
        case 0: return String(localized: "Heute, \(String(formatted))")
        case 1: return String(localized: "Morgen, \(String(formatted))")
        case -1: return String(localized: "Gestern, \(String(formatted))")
        default: return formatted
        }
    }

    /// „Heute" / „Morgen" / „Gestern", sonst „Di. 17. Nov." — für das Info-Blatt.
    static func relativeDay(for date: Date, now: Date) -> String {
        let day = EPGGridLayout.day(containing: date, now: now)
        switch day.offsetFromToday {
        case 0: return String(localized: "Heute")
        case 1: return String(localized: "Morgen")
        case -1: return String(localized: "Gestern")
        default: return shortDay(day.start)
        }
    }

    /// „So. 15. Nov." an der Mitternachtsmarke.
    static func shortDay(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }

    static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }

    /// „14:15–15:15"
    static func timeRange(_ range: Range<Date>) -> String {
        "\(time(range.lowerBound))–\(time(range.upperBound))"
    }

    /// Gesprochene Zeitspanne: „14:15 bis 15:15".
    static func spokenTimeRange(_ range: Range<Date>) -> String {
        String(localized: "\(String(time(range.lowerBound))) bis \(String(time(range.upperBound)))")
    }

    /// Linker Rand bei „jetzt": die vorige volle halbe Stunde minus 30 Minuten — so steht die
    /// Jetzt-Linie im ersten Drittel und etwas Vergangenheit ist sichtbar (Entwurf: 14:00 bei 14:40).
    static func leadingTimeForNow(_ now: Date) -> Date {
        EPGGridLayout.anchor(for: now).addingTimeInterval(-30 * 60)
    }
}
