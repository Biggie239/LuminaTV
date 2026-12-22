import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVSync

/// Was eine gesperrte Zielansicht gerade zeigt (B-876 PR 6, Schicht A).
enum ParentalGatePresentation: Equatable {
    /// Der Inhalt, wie ohne Jugendschutz.
    case content
    /// Der Inhalt läuft weiter, ist aber verdeckt und für Bedienhilfen verborgen — nur solange nach
    /// einer neuen Sperre (Hintergrund) die Prüfung läuft. Ein laufender Player wird so nicht
    /// abgerissen, wenn sich sein Titel als erlaubt erweist.
    case covered
    /// Noch kein Ergebnis: neutrale Fortschrittsanzeige, kein Inhalt.
    case checking
    /// Das Tor: „Gesperrt" und „PIN eingeben", ohne Titel, Bild oder Namen.
    case locked
}

/// Reine Entscheidung des Tors — testbar ohne Oberfläche.
enum ParentalGateDecision {
    /// - `gate`: Antwort des Modells.
    /// - `verdict`: Ergebnis der Zielprüfung **für den aktuellen Stand**, sonst `nil`.
    /// - `hasTarget`: `false` bei Zielen ohne Katalogbezug (nichts zu prüfen, aber ein „alles
    ///   gesperrt" gilt trotzdem).
    /// - `contentWasShown`: Der Inhalt stand schon (Player nach Hintergrund).
    /// - `defersInBackground`: Player. Solange die Szene nicht aktiv ist, bleibt ein laufender Inhalt
    ///   unberührt (Bild-in-Bild läuft weiter, nichts wird abgebaut); Abdeckung, Pause und Tor
    ///   folgen erst bei der Rückkehr.
    static func presentation(
        gate: ParentalContentGate, verdict: ContentLockVerdict?, hasTarget: Bool, contentWasShown: Bool,
        sceneIsActive: Bool = true, defersInBackground: Bool = false
    ) -> ParentalGatePresentation {
        if defersInBackground, !sceneIsActive, contentWasShown, gate != .blocked { return .content }
        switch gate {
        case .open:
            return .content
        case .blocked:
            return .locked
        case .loading:
            return contentWasShown ? .covered : .checking
        case .lookup:
            guard hasTarget else { return .content }
            switch verdict {
            case .allowed?: return .content
            case .locked?: return .locked
            case nil: return contentWasShown ? .covered : .checking
            }
        }
    }
}

/// **Das Tor der harten Grenze** (B-876 PR 6, Plan Abschnitt 3, Schicht A). Es sitzt *in* der
/// Zielansicht (Detailseiten, Player, Gruppenansichten), nicht an den Aufrufstellen: Ein vergessener
/// Einstieg kann so nichts anzeigen oder abspielen.
///
/// - **Ohne PIN oder Build-Schalter ein striktes No-op:** `contentGate == .open` zeigt den Inhalt
///   direkt, ohne Abfrage und ohne zusätzliche Ebene des Zustands.
/// - **Der Inhalt entsteht erst nach der Freigabe.** Der Inhalts-Block wird nur ausgewertet, wenn
///   er gezeigt wird — Aufgaben (`.task`), Wiedergabe und Netzwerkzugriffe der Zielansicht laufen
///   hinter dem Tor nie an.
/// - **Die Kategorie-Prüfung läuft abseits des Hauptakteurs** (`ContentLockResolver`, indexgestützte
///   Punktabfrage, kein Katalog-Scan). Solange kein Ergebnis da ist, steht eine neutrale
///   Fortschrittsanzeige, nie der Inhalt.
/// - **Fail-closed:** Nicht geladen, Speicher oder Liste unlesbar, Lesefehler und fehlende
///   Katalogzeile ergeben „gesperrt", sobald eine Sperre greift.
/// - **Neutral:** Das Tor nennt weder Titel noch Bild noch Kategorie des Ziels.
struct ParentalTargetGate<Content: View>: View {
    /// `nil` = kein Katalogbezug; dann entscheidet allein der Zustand des Modells.
    let target: ContentLockTarget?
    /// Beim Player: das Tor bietet „Schließen" an (ein `fullScreenCover` hat sonst keinen Ausweg).
    var showsCloseButton = false
    /// Wird einmal gerufen, wenn das Tor erscheint (der Player stoppt hier eine übernommene Sitzung).
    var onLocked: (() -> Void)?
    /// Der Player (`followsTarget`): Das Ziel folgt der laufenden Wiedergabe (Zappen, nächste Folge).
    /// Ein anderes Ziel baut den Inhalt dann **nicht** neu auf, sondern verlangt eine neue Prüfung;
    /// bis zum Ergebnis ist der Inhalt verdeckt.
    var followsTarget = false
    /// Der Player: Im Hintergrund bleibt alles stehen (Bild-in-Bild), die Prüfung gilt bei der Rückkehr.
    var defersInBackground = false
    /// Prüfer des Ziels; Vorgabe ist der echte `ContentLockResolver` abseits des Hauptakteurs. Eine
    /// Naht für Tests (verzögerte Antwort).
    var resolve: @Sendable (ContentLockTarget, ContentLockSnapshot, ModelContainer) async -> ContentLockVerdict =
        ParentalGateResolver.live
    /// `isCovered` ist wahr, solange der Inhalt nach einer neuen Sperre bis zum Ergebnis verdeckt
    /// weiterläuft; ein Player pausiert dann.
    @ViewBuilder let content: (_ isCovered: Bool) -> Content

    @Environment(ParentalControlModel.self) private var model
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.parentalGateResolveOverride) private var resolveOverride
    @State private var result: LookupResult?
    /// Für welches Ziel der Inhalt zuletzt stand. Ein anderes Ziel (wiederverwendete Ansicht) beginnt
    /// ohne Vorgeschichte — sein Inhalt entsteht nie vor dem Ergebnis.
    @State private var shownTarget: TargetBox?
    @State private var sheetMode: ParentalPINMode?

    init(
        target: ContentLockTarget?,
        showsCloseButton: Bool = false,
        followsTarget: Bool = false,
        defersInBackground: Bool = false,
        resolve: (@Sendable (ContentLockTarget, ContentLockSnapshot, ModelContainer) async -> ContentLockVerdict)? = nil,
        onLocked: (() -> Void)? = nil,
        @ViewBuilder content: @escaping (_ isCovered: Bool) -> Content
    ) {
        self.target = target
        self.showsCloseButton = showsCloseButton
        self.followsTarget = followsTarget
        self.defersInBackground = defersInBackground
        if let resolve { self.resolve = resolve }
        self.onLocked = onLocked
        self.content = content
    }

    /// Ohne Bedarf an `isCovered`.
    init(
        target: ContentLockTarget?,
        showsCloseButton: Bool = false,
        onLocked: (() -> Void)? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(target: target, showsCloseButton: showsCloseButton, onLocked: onLocked) { _ in content() }
    }

    /// Kennung der laufenden Prüfung: Ziel und Zustand des Modells. Ein Ergebnis gilt nur für genau
    /// diese Kennung; verlässt das Modell den Zustand „prüfen" (offen, dann wieder gesperrt),
    /// wird es verworfen.
    private struct Lookup: Hashable {
        let target: ContentLockTarget?
        let gate: ParentalContentGate
        /// B-876 PR 7a: Katalog-Zähler der Lese-Epoche — ein Import entwertet das Urteil. Ohne
        /// greifende Sperre fest 0, das Tor ändert sich dort nicht.
        let catalog: Int
    }

    private struct TargetBox: Equatable {
        let value: ContentLockTarget?
    }

    private var contentWasShown: Bool {
        followsTarget ? shownTarget != nil : shownTarget == TargetBox(value: target)
    }

    private struct LookupResult {
        let lookup: Lookup
        let verdict: ContentLockVerdict
    }

    private var currentLookup: Lookup {
        Lookup(target: target, gate: model.contentGate, catalog: model.lockEpoch.catalog)
    }

    private var presentation: ParentalGatePresentation {
        ParentalGateDecision.presentation(
            gate: model.contentGate,
            verdict: result.flatMap { $0.lookup == currentLookup ? $0.verdict : nil },
            hasTarget: target != nil,
            contentWasShown: contentWasShown,
            sceneIsActive: scenePhase == .active,
            defersInBackground: defersInBackground
        )
    }

    var body: some View {
        let state = presentation
        ZStack {
            if state == .content || state == .covered {
                content(state == .covered)
                    .accessibilityHidden(state == .covered)
                    .allowsHitTesting(state != .covered)
                    .onAppear { shownTarget = TargetBox(value: target) }
            }
            switch state {
            case .content:
                EmptyView()
            case .covered, .checking:
                neutralCover
            case .locked:
                ParentalGatePanel(
                    state: model.contentGate,
                    showsCloseButton: showsCloseButton,
                    onEnterPIN: { sheetMode = .unlock },
                    onRetry: { Task { await model.load() } },
                    onClose: { dismiss() }
                )
                .onAppear {
                    shownTarget = nil
                    onLocked?()
                }
            }
        }
        .id(followsTarget ? nil : target)
        .restartingTask(id: currentLookup) { await runLookup() }
        .onChange(of: model.contentGate) { _, gate in
            if gate != .lookup { result = nil }
        }
        #if os(tvOS)
        .fullScreenCover(item: $sheetMode) { mode in
            TVParentalPINScreen(mode: mode) { _ in }
        }
        #else
        .sheet(item: $sheetMode) { mode in
            ParentalPINSheet(mode: mode) { _ in }
        }
        #endif
    }

    private var neutralCover: some View {
        ZStack {
            DesignTokens.background(for: colorScheme).ignoresSafeArea()
            ProgressView()
                .accessibilityLabel(Text("Wird geprüft…"))
        }
    }

    /// Die Zielprüfung. Läuft nur im Zustand „prüfen"; das Ergebnis wird nur übernommen, wenn die
    /// Kennung unverändert ist (sonst hat ein neuer Lauf übernommen).
    private func runLookup() async {
        let lookup = currentLookup
        guard lookup.gate == .lookup, let target else { return }
        let snapshot = model.lockSnapshot
        let verdict = await (resolveOverride?.resolve ?? resolve)(target, snapshot, modelContext.container)
        guard !Task.isCancelled, RestartingTaskRun.isCurrentRun, lookup == currentLookup else { return }
        result = LookupResult(lookup: lookup, verdict: verdict)
    }
}

/// Die echte Zielprüfung: Der Resolver entsteht abseits des Hauptakteurs (eigener Kontext, eigene
/// Executor-Queue); übergeben werden nur das unveränderliche Ziel und der Sperrstand.
enum ParentalGateResolver {
    static let live: @Sendable (ContentLockTarget, ContentLockSnapshot, ModelContainer) async -> ContentLockVerdict = { target, snapshot, container in
        let resolver = await ContentLockResolver.makeBackground(modelContainer: container)
        return await resolver.verdict(for: target, snapshot: snapshot)
    }
}

/// Träger der Testnaht (ein Verweistyp, damit die Umgebung ihn über seine Identität vergleichen kann; ein
/// nacktes Closure in der Umgebung würde jede Aktualisierung als Änderung werten).
final class ParentalGateResolveOverride: Sendable {
    let resolve: @Sendable (ContentLockTarget, ContentLockSnapshot, ModelContainer) async -> ContentLockVerdict

    init(_ resolve: @escaping @Sendable (ContentLockTarget, ContentLockSnapshot, ModelContainer) async -> ContentLockVerdict) {
        self.resolve = resolve
    }
}

extension EnvironmentValues {
    /// **Testnaht**: ersetzt die Zielprüfung aller Tore im Teilbaum, etwa durch eine verzögerte Antwort,
    /// damit der Zustand „verdeckt“ (`.covered`) messbar bleibt. `nil` (Vorgabe, und in der App immer) heißt: die
    /// Prüfung des Tors selbst, also `ParentalGateResolver.live` — unverändertes Verhalten.
    @Entry var parentalGateResolveOverride: ParentalGateResolveOverride?
}
