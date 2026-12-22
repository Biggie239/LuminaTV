import SwiftUI
import IPTVEPG
import IPTVModels
import IPTVSync
import IPTVDesignSystem
import IPTVPresentation

/// Eine angetippte, nicht laufende Sendung des Rasters.
struct EPGGridInfoItem: Identifiable {
    let row: EPGGridRow
    let programme: GridProgramme
    var id: String { "\(row.id)|\(programme.start.timeIntervalSince1970)" }
}

/// Die drei Zustände der nachgeladenen Beschreibung (B-890): **lädt** (nichts zeigen — kein
/// Flackern), **keine Beschreibung** (ruhige Leerzeile) und **Text**. Ohne den Zwischenzustand wäre
/// „noch nicht gelesen" von „es gibt keine" nicht zu unterscheiden.
enum EPGDescriptionState: Equatable {
    case loading
    case none
    case text(String)

    init(_ loaded: String?) { self = loaded.map { .text($0) } ?? .none }
}

/// Kennung der Beschreibungsaufgabe der Info-Blätter: Sendung und Stand der Spuren. Bei offenem Schalter
/// startet die Aufgabe neu, wenn eine verworfene Anfrage auf eine geladene Spur wartete (B-905 PR 5d).
struct EPGDescriptionTaskID: Hashable {
    let item: String
    let revision: Int
}

/// **Das Ergebnis einer Beschreibungsanfrage samt Anfragekennung** (B-905 PR 5d, B10, §23.11).
///
/// Die Beschreibung kommt erst nach einem `await` in den Views an. Damit eine späte Antwort nicht auf eine
/// andere Sendung oder einen geleerten Stand fällt, trägt sie Kennung, Spur, Sendung und Epochen bis zur
/// tatsächlichen Zuweisung; die View fragt unmittelbar davor `EPGGridViewStore.accepts(_:)`.
/// **`.discarded` ist nicht „keine Beschreibung“:** Der Text ist unbekannt, die View zeigt weiter „lädt“.
struct EPGDescriptionResult {
    enum Outcome: Equatable {
        case text(String?)
        case discarded
    }

    let outcome: Outcome
    let requestID: UInt64
    let localEpoch: Int
    let publishedEpoch: UInt64

    /// Der Text; `nil` bei „keine Beschreibung“ **und** bei einem verworfenen Rücklauf — wer beides
    /// unterscheiden muss, liest `outcome`.
    var text: String? {
        if case .text(let text) = outcome { text } else { nil }
    }
}

// MARK: - Beschreibung (beim Antippen)

extension EPGGridViewStore {
    /// Die Beschreibung einer angetippten Sendung, gelesen über **genau** den Sender, auf den die
    /// Spur aufgelöst wurde. `.text(nil)`, wenn es keine gibt oder die Spur nie einen Sender fand.
    ///
    /// **B10 (nur bei offenem Schalter):** Die Anfrage trägt Kennung und Epochen; ist die Spur
    /// inzwischen geleert, die Epoche gewechselt oder ein neuere Anfrage gestartet, ist das Ergebnis
    /// `.discarded` — nicht „keine Beschreibung“. Geschlossen wie auf `release/2.0`.
    func programmeDescription(for lookup: Lookup, programme: GridProgramme) async -> EPGDescriptionResult {
        descriptionRequests += 1
        let requestID = descriptionRequests
        descriptionAsks: for _ in 0..<Self.maxDescriptionAsks {
            switch await descriptionStep(lookup, programme, requestID: requestID) {
            case .done(let result): return result
            case .askAgain: continue
            case .stop: break descriptionAsks
            }
        }
        if ownsDescription(requestID) { descriptionAwaitsLane = true }
        return EPGDescriptionResult(
            outcome: .discarded, requestID: requestID, localEpoch: epoch, publishedEpoch: consumerGuard.epoch
        )
    }

    private enum DescriptionStep { case done(EPGDescriptionResult), askAgain, stop }

    private func descriptionStep(_ lookup: Lookup, _ programme: GridProgramme, requestID: UInt64) async -> DescriptionStep {
        let asked = EPGAskStamp(
            published: consumerGuard.epoch, local: UInt64(epoch), owner: requestID, order: versionOrder.count
        )
        let (localEpoch, publishedEpoch) = (epoch, asked.published)
        func result(_ outcome: EPGDescriptionResult.Outcome) -> EPGDescriptionResult {
            EPGDescriptionResult(
                outcome: outcome, requestID: requestID, localEpoch: localEpoch, publishedEpoch: publishedEpoch
            )
        }
        guard let channel = resolved[lookup] else {
            // Offen: Eine noch nicht (wieder) geladene Spur kennt ihren Sender nicht — das ist keine Aussage.
            guard consumerGuard.isEnforced, !isLaneLoaded(lookup) else { return .done(result(.text(nil))) }
            if ownsDescription(requestID) { descriptionAwaitsLane = true }
            return .done(result(.discarded))
        }
        do {
            let read = try await reader.programmeDescription(channel: channel, programme: programme, sourceID: sourceID)
            switch reviewDescriptionRead(asked: asked, version: read.version) {
            case .overtaken: return .done(result(.discarded))
            case .askAgain: return .askAgain
            case .laneResolvedAgain: return .stop
            case .proceed: break
            }
            let answer = result(.text(read.description))
            if accepts(answer) { return .done(answer) }
            // Nur eine inzwischen überholte Anfrage gibt auf; sonst (Ereignis, Invalidierung) neu fragen.
            return requestID == descriptionRequests ? .askAgain : .stop
        } catch {
            epgGridLogger.error("epg-grid-desc-failed type=\(String(describing: type(of: error)), privacy: .public)")
            // Ein Lesefehler ist keine Aussage über die Beschreibung; geschlossen bleibt es bei „nil“.
            return .done(result(consumerGuard.isEnforced ? .discarded : .text(nil)))
        }
    }

    enum DescriptionVerdict { case proceed, overtaken, askAgain, laneResolvedAgain }

    /// **Besitz vor jeder Mutation** (V-15, Z R12): dieselbe Annahme wie überall — abgebrochen oder ersetzt (jüngere Anfrage):
    /// nichts; Spur- oder Veröffentlichungsstand gewechselt: nur neu fragen; erst danach die Fassung (Ordnung nach
    /// Happens-before): nachweislich neuer heißt, die Spur ist veraltet und wird neu aufgelöst, unvergleichbar nur neu
    /// fragen. Geschlossen: immer `.proceed`.
    private func reviewDescriptionRead(asked: EPGAskStamp, version: EPGReadVersion) -> DescriptionVerdict {
        guard consumerGuard.isEnforced else { return .proceed }
        let now = EPGAskStamp(
            published: consumerGuard.epoch, local: UInt64(epoch), owner: descriptionRequests, order: versionOrder.count
        )
        switch EPGStandVerdict.judge(asked: asked, now: now, isCancelled: Task.isCancelled, isActive: true) {
        case .drop(.cancelled), .drop(.superseded): return .overtaken
        case .drop, .askAgain: return .askAgain
        case .current: break
        }
        switch versionOrder.judge(consumerGuard.token(version), askedAt: asked.order) {
        case .newer:
            invalidateAll()
            return .laneResolvedAgain
        case .unordered: return .askAgain
        case .first, .same: return .proceed
        }
    }

    /// Die Anfrage ist noch die jüngste und nicht abgebrochen — nur dann darf sie Zustand ändern oder anstoßen.
    private func ownsDescription(_ requestID: UInt64) -> Bool {
        requestID == descriptionRequests && !Task.isCancelled
    }

    /// **Die Prüfung unmittelbar vor der Zuweisung in der View** (B10): Bei offenem Schalter zählt nur die
    /// jüngste Anfrage, und nur, wenn weder Spurstand noch Veröffentlichungsepoche gewechselt haben.
    /// Geschlossen gilt jedes Ergebnis wie bisher.
    func accepts(_ result: EPGDescriptionResult) -> Bool {
        guard consumerGuard.isEnforced, result.outcome != .discarded else { return !consumerGuard.isEnforced }
        let asked = EPGAskStamp(
            published: result.publishedEpoch, local: UInt64(result.localEpoch), owner: result.requestID
        )
        let now = EPGAskStamp(published: consumerGuard.epoch, local: UInt64(epoch), owner: descriptionRequests)
        return EPGStandVerdict.judge(asked: asked, now: now, isCancelled: false, isActive: true) == .current
    }

    /// **Die eine synchrone Annahmeentscheidung vor der Zuweisung** in beiden Info-Blättern (iOS, tvOS):
    /// Die View ruft sie unmittelbar nach dem `await` auf; `nil` heißt „nichts zuweisen“ (verworfen, überholt oder
    /// abgebrochen — das ist nicht „keine Beschreibung“). Geschlossen gilt jedes Ergebnis wie bisher.
    func acceptedState(_ result: EPGDescriptionResult) -> EPGDescriptionState? {
        if consumerGuard.isEnforced, Task.isCancelled { return nil }
        guard accepts(result), case .text(let text) = result.outcome else { return nil }
        return EPGDescriptionState(text)
    }

    private func isLaneLoaded(_ lookup: Lookup) -> Bool {
        if case .loaded = boxes[lookup]?.state { true } else { false }
    }
}

extension EPGDescriptionState {
    /// **Der eine Zuweisungsweg beider Info-Blätter** (iOS und tvOS, V-15): Frage, Annahme und Ergebnis in
    /// einem Ablauf ohne Suspension zwischen Annahme und Rückgabe. `nil` heißt „nichts zuweisen“ (verworfen, überholt,
    /// abgebrochen oder verschoben); ohne Sendeschlüssel gilt „keine Beschreibung“. Beide Blätter weisen nur das Ergebnis zu.
    @MainActor static func load(for item: EPGGridInfoItem, from store: EPGGridViewStore) async -> EPGDescriptionState? {
        guard let lookup = item.row.lookup else { return EPGDescriptionState.none }
        let result = await store.programmeDescription(for: lookup, programme: item.programme)
        return store.acceptedState(result)
    }
}

#if !os(tvOS)
/// **Info-Blatt einer Sendung** (B-878 C, Entwurf): Greifer, Sender mit Logo, Titel, Tag und
/// Zeitspanne mit Abstand zu jetzt, Beschreibung falls vorhanden, Knopf „Sender jetzt ansehen".
///
/// Das Blatt ist keine Inhalts-Detailseite (Design.md: „Detailseiten sind Pushes"), sondern eine
/// kurze Auskunft im Raster. Die Beschreibung wird erst hier nachgeladen — das Raster trägt sie
/// nicht — und über genau den Sender gelesen, auf den die Spur aufgelöst wurde.
///
/// „Sender jetzt ansehen" schließt nur das Blatt; den Player startet der Aufrufer im `onDismiss`
/// (Blatt und Player-Cover dürfen nicht gleichzeitig präsentiert werden).
struct EPGProgrammeInfoSheet: View {
    let item: EPGGridInfoItem
    let store: EPGGridViewStore
    let onWatch: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var description: EPGDescriptionState = .loading
    /// Höhe des Inhalts — das Blatt ist so hoch wie nötig (Entwurf), nicht pauschal halbhoch.
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: Spacing.s8) {
                    EPGChannelLogo(
                        logoURL: item.row.channel.logoURL, name: item.row.channel.name,
                        slot: EPGChannelLogo.infoSheetSlot, epgIcon: item.row.channel.epgIconKey
                    )
                    Text(verbatim: item.row.channel.name)
                        .font(TextRole.meta.font)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                        .lineLimit(2)
                }
                Text(verbatim: item.programme.title)
                    .font(TextRole.rowTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .padding(.top, Spacing.s12)
                    .accessibilityAddTraits(.isHeader)
                TimelineView(.everyMinute) { context in
                    Text(verbatim: EPGGridText.infoTimeLine(for: item.programme, now: context.date))
                        .font(TextRole.description.font.weight(.semibold))
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                }
                .padding(.top, Spacing.s4)
                descriptionView
                    .padding(.top, Spacing.s12)
                // Primärknopf der Leinwand-Sprache (R8b-1): flaches Amber, Höhe aus `ControlMetrics`.
                Button(action: onWatch) {
                    Text("Sender jetzt ansehen")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.leinwandPrimary)
                .padding(.top, Spacing.s16)
                .accessibilityHint(Text("Startet, was auf diesem Sender gerade läuft"))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Spacing.s20)
            .padding(.top, Spacing.s20)
            .padding(.bottom, Spacing.s24)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(DesignTokens.elevatedBackground(for: colorScheme))
        .presentationDetents(detents)
        .presentationDragIndicator(.visible)
        .presentationBackground(DesignTokens.elevatedBackground(for: colorScheme))
        .task(id: EPGDescriptionTaskID(item: item.id, revision: store.descriptionRevision)) {
            // B10: Ein verworfener Rücklauf weist nichts zu; die Aufgabe startet neu, sobald die Spur wieder steht.
            if let loaded = await EPGDescriptionState.load(for: item, from: store) { description = loaded }
        }
    }

    @ViewBuilder
    private var descriptionView: some View {
        switch description {
        case .loading:
            EmptyView()
        case .none:
            Text("Keine Beschreibung vorhanden")
                .font(TextRole.description.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        case .text(let text):
            VStack(alignment: .leading, spacing: Spacing.s12) {
                ForEach(Array(ProgrammeDescriptionBlocks.split(text).enumerated()), id: \.offset) { _, block in
                    Text(verbatim: block)
                        .font(TextRole.description.font)
                        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                }
            }
        }
    }

    private var detents: Set<PresentationDetent> {
        if dynamicTypeSize.isAccessibilitySize { return [.large] }
        guard contentHeight > 0 else { return [.medium, .large] }
        // Greifer und Rand kommen hinzu; mehr als die halbe Höhe übernimmt `.large`.
        return [.height(contentHeight + Spacing.s12), .large]
    }
}
#endif

extension EPGGridText {
    /// Zeitzeile des Info-Blatts (iOS und tvOS): „Heute, 15:15 – 16:00 · beginnt in 35 Min."
    static func infoTimeLine(for programme: GridProgramme, now: Date) -> String {
        let day = EPGGridText.relativeDay(for: programme.start, now: now)
        let range = "\(EPGGridText.time(programme.start)) – \(EPGGridText.time(programme.stop))"
        let relative: String
        switch EPGGridLayout.state(of: programme, at: now) {
        case .upcoming:
            // Auf ganze Minuten aufgerundet — Sekunden wären im Raster eine Scheingenauigkeit.
            let minutes = max(1, Int((programme.start.timeIntervalSince(now) / 60).rounded(.up)))
            let distance = Duration.seconds(minutes * 60)
                .formatted(.units(allowed: [.days, .hours, .minutes], width: .abbreviated))
            relative = String(localized: "beginnt in \(String(distance))")
        case .running:
            relative = String(localized: "läuft jetzt")
        case .past:
            relative = String(localized: "bereits gelaufen")
        }
        return "\(day), \(range) · \(relative)"
    }
}
