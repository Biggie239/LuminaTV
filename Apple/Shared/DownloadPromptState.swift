import Foundation
import IPTVSync
import SwiftUI
import IPTVDownloads

/// Der Dialog-Zustand einer Detailseite oder Liste (B-624, PR 5).
///
/// **Ein Halter für beide Rückfragen**, weil sie einander ausschließen: Es kann immer nur eine
/// offen sein, und getrennte Flags würden sich früher oder später widersprechen.
///
/// Die dritte — „Große Datei" — ist mit B-656 ersatzlos entfallen.
/// Bindet einen Download-Dialog an die Gültigkeit des aktuellen Seitenbesuchs (B-933).
/// Ein Wert statt eines nackten Closures, damit Aufrufe mit Start-Aktion eindeutig bleiben.
@MainActor
struct DownloadPromptVisit {
    let isCurrent: () -> Bool

    static var always: DownloadPromptVisit { DownloadPromptVisit { true } }

    init(_ isCurrent: @escaping () -> Bool) {
        self.isCurrent = isCurrent
    }
}

/// Ein kontogebundener Merker für den einmaligen Verbindungshinweis (B-859, B-933).
///
/// Der Nachschlag liest nur und schreibt nichts. Erst wenn die Nutzerin den tatsächlich gezeigten
/// Hinweis auf einer noch gültigen Seite bestätigt („OK“), schreibt `acknowledge()` den Merker
/// genau für das zuvor gelesene Konto.
struct ConnectionNoticeTicket: Sendable {
    private let markShown: @Sendable () -> Void

    init(markShown: @escaping @Sendable () -> Void = {}) {
        self.markShown = markShown
    }

    func acknowledge() {
        markShown()
    }
}

/// Die Frage „Muss jetzt der einmalige Kontohinweis erscheinen?" (B-859, B-933).
///
/// `prepare` liefert bei Bedarf ein `ConnectionNoticeTicket`, ohne den Merker vorab zu verbrauchen.
struct ConnectionNoticeCheck {
    let prepare: () async -> ConnectionNoticeTicket?

    init(prepare: @escaping () async -> ConnectionNoticeTicket?) {
        self.prepare = prepare
    }

    /// Ehrlich zur Lage: Ob der Anbieter fortsetzen kann, ist zu diesem Zeitpunkt noch nicht
    /// bekannt (Nutzerentscheid 2026-11-03).
    static var message: String {
        String(localized: """
            Dein Anbieter erlaubt nur eine Verbindung. Während du schaust, werden Downloads \
            unterbrochen. Kann der Anbieter nicht fortsetzen, beginnen sie danach von vorn. \
            Ein anderes Gerät kann sie ebenfalls unterbrechen.
            """)
    }
}

@MainActor
@Observable
final class DownloadPromptState {
    enum Kind: Equatable {
        /// Mobilfunk-Rückfrage; Größe nur, wenn bekannt.
        case cellular(expectedByteCount: Int64?)
        /// Das Löschen wurde abgelehnt, weil die Datei gerade abgespielt wird.
        case removalRejected
        /// Einmaliger Hinweis beim ersten Download eines Kontos mit Verbindungsgrenze 1 (B-859).
        /// Trägt die Netzfreigabe, mit der danach eingereiht wird.
        case connectionNotice(allowsCellular: Bool)
    }

    private struct PendingConnectionNotice {
        let allowsCellular: Bool
        let ticket: ConnectionNoticeTicket
        let start: (Bool) -> Void
        let isStillValid: () -> Bool
    }

    private(set) var kind: Kind?
    private var isViewActive = true
    private var requestToken: UInt64 = 0
    private var noticeTask: Task<Void, Never>?
    private var pendingStart: ((Bool) -> Void)?
    private var pendingNotice: ConnectionNoticeCheck?
    private var pendingDismiss: (() -> Void)?
    private var pendingIsStillValid: (() -> Bool)?
    private var pendingConnectionNotice: PendingConnectionNotice?

    var isPresented: Bool {
        get { kind != nil }
        // SwiftUI darf die Bindung beim Antippen eines Alert-Knopfs selbst absenken. Die
        // ausstehende Aktion bleibt deshalb bis zum ausdrücklichen Bestätigen oder Abbrechen
        // erhalten; andernfalls könnte sie vor der Button-Aktion verschwinden.
        set { if !newValue { kind = nil } }
    }

    /// Wendet die Entscheidung der reinen Regel an: Entweder startet der Download sofort, oder
    /// es öffnet sich genau der Dialog, der zu ihr gehört.
    func handle(
        _ prompt: DownloadStartPrompt,
        connectionNotice: ConnectionNoticeCheck? = nil,
        visit: DownloadPromptVisit = .always,
        start: @escaping (Bool) -> Void,
        onDismiss: @escaping () -> Void = {}
    ) {
        let isStillValid = visit.isCurrent
        guard isViewActive, isStillValid() else {
            invalidate()
            return
        }
        switch prompt {
        case let .start(allowsCellular):
            proceed(
                allowsCellular: allowsCellular,
                connectionNotice: connectionNotice,
                isStillValid: isStillValid,
                start: start
            )
        case let .askCellular(expectedByteCount):
            _ = clearPendingAction()
            pendingStart = start
            pendingNotice = connectionNotice
            pendingDismiss = onDismiss
            pendingIsStillValid = isStillValid
            kind = .cellular(expectedByteCount: expectedByteCount)
        }
    }

    /// **Die gemeinsame Startfreigabe** (B-859, B-933): Nach der Netzfreigabe und vor dem Einreihen
    /// prüft sie asynchron, ob der einmalige Kontohinweis nötig ist. Eine verspätete Antwort darf
    /// weder einen neueren Dialog derselben Seite überschreiben noch nach einem Seiten- oder
    /// Fassungswechsel noch wirken oder den Merker verbrauchen.
    private func proceed(
        allowsCellular: Bool,
        connectionNotice: ConnectionNoticeCheck?,
        isStillValid: @escaping () -> Bool,
        start: @escaping (Bool) -> Void
    ) {
        let token = clearPendingAction()
        guard isViewActive, isStillValid() else { return }
        guard let connectionNotice else {
            start(allowsCellular)
            return
        }
        noticeTask = Task { @MainActor [weak self] in
            let ticket = await connectionNotice.prepare()
            guard let self, !Task.isCancelled, self.isViewActive,
                  self.requestToken == token, isStillValid()
            else { return }
            self.noticeTask = nil
            if let ticket {
                self.pendingConnectionNotice = PendingConnectionNotice(
                    allowsCellular: allowsCellular,
                    ticket: ticket,
                    start: start,
                    isStillValid: isStillValid
                )
                self.kind = .connectionNotice(allowsCellular: allowsCellular)
            } else {
                start(allowsCellular)
            }
        }
    }

    func showRemovalRejected() {
        _ = clearPendingAction()
        guard isViewActive else { return }
        kind = .removalRejected
    }

    func confirm(allowsCellular: Bool) {
        let start = pendingStart
        let notice = pendingNotice
        let isStillValid = pendingIsStillValid ?? { true }
        _ = clearPendingAction()
        guard let start, isViewActive, isStillValid() else { return }
        proceed(
            allowsCellular: allowsCellular,
            connectionNotice: notice,
            isStillValid: isStillValid,
            start: start
        )
    }

    /// „OK" am Kontohinweis: Markiert genau das zuvor gelesene Konto und reiht ein — nur solange
    /// der Dialog noch zu einer gültigen Seite gehört.
    func acknowledgeConnectionNotice() {
        let pending = pendingConnectionNotice
        _ = clearPendingAction()
        guard let pending, isViewActive, pending.isStillValid() else { return }
        pending.ticket.acknowledge()
        pending.start(pending.allowsCellular)
    }

    func dismiss() {
        let onDismiss = pendingDismiss
        _ = clearPendingAction()
        onDismiss?()
    }

    func viewDidAppear() {
        isViewActive = true
    }

    func viewDidDisappear() {
        isViewActive = false
        invalidate()
    }

    /// Entwertet offenen Dialog und laufende Hinweis-Abfrage (z. B. beim Seiten- oder Fassungswechsel),
    /// ohne den Kontohinweis als gesehen zu markieren.
    func invalidate() {
        _ = clearPendingAction()
    }

    @discardableResult
    private func clearPendingAction() -> UInt64 {
        requestToken &+= 1
        noticeTask?.cancel()
        noticeTask = nil
        pendingStart = nil
        pendingNotice = nil
        pendingDismiss = nil
        pendingIsStillValid = nil
        pendingConnectionNotice = nil
        kind = nil
        return requestToken
    }

    var title: LocalizedStringKey {
        switch kind {
        // **Die Frage heißt jetzt anders, weil sie eine andere ist** (B-656): Hier ist nichts mehr
        // zu bejahen — über Mobilfunk wird an dieser Stelle nicht mehr geladen. Ein „Über Mobilfunk
        // laden?" mit zwei Knöpfen, von denen keiner das tut, wäre eine falsche Zusage.
        case .cellular: return "Netzwerk nicht freigegeben"
        case .removalRejected: return "Wird gerade abgespielt"
        case .connectionNotice: return "Hinweis zu Downloads"
        case nil: return ""
        }
    }

    var message: String {
        switch kind {
        // **Der Satz nennt jetzt den Ausweg, nicht nur das Hindernis** (B-656). Über Mobilfunk
        // laden lässt sich hier nicht mehr; wer es will, schaltet es einmalig in den Einstellungen
        // frei. Ohne diesen Hinweis stünde die Nutzerin vor einer Absage ohne Tür.
        case let .cellular(expectedByteCount):
            guard let size = Self.formatted(expectedByteCount) else {
                return String(localized: """
                    Der Download wartet auf eine unbeschränkte Verbindung. Mobilfunk und \
                    persönliche Hotspots erlaubst du in den Einstellungen.
                    """)
            }
            return String(
                localized: """
                    Der Download belegt etwa \(String(size)) und wartet auf eine unbeschränkte \
                    Verbindung. Mobilfunk und persönliche Hotspots erlaubst du in den Einstellungen.
                    """
            )
        case .removalRejected:
            return String(localized: "Schließe zuerst die Wiedergabe, dann lässt sich der Download entfernen.")
        case .connectionNotice:
            return ConnectionNoticeCheck.message
        case nil:
            return ""
        }
    }

    private static func formatted(_ bytes: Int64?) -> String? {
        guard let bytes, bytes > 0 else { return nil }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useMB, .useGB]
        return formatter.string(fromByteCount: bytes)
    }
}

extension View {
    /// Beide Rückfragen an einer Stelle — damit jeder Bildschirm dieselben Worte benutzt.
    func downloadPrompt(_ state: DownloadPromptState) -> some View {
        alert(state.title, isPresented: Binding(
            get: { state.isPresented },
            set: { state.isPresented = $0 }
        )) {
            switch state.kind {
            case .cellular:
                // **Zwei Wege, nicht drei** (B-656, Nutzerentscheid): Das einmalige Laden über
                // Mobilfunk ist hier entfallen. Die Kostenentscheidung wird einmal am Schalter
                // getroffen und nicht bei jedem Titel neu — sonst ist sie nach dem dritten Dialog
                // keine Entscheidung mehr, sondern ein Reflex.
                //
                // **„Später laden" bleibt** (B-624): „Nicht im aktuell teuren Netz"
                // heißt nicht „gar nicht". Ohne diese Wahl könnte man unterwegs nichts für später
                // vormerken — der Wunsch wäre mit dem Dialog verworfen, obwohl die Zeile auf ein
                // anderes, nicht als teuer eingestuftes Netz warten kann.
                Button("Später laden") {
                    state.confirm(allowsCellular: false)
                }
                Button("Abbrechen", role: .cancel) { state.dismiss() }
            case .connectionNotice:
                Button("OK") { state.acknowledgeConnectionNotice() }
            case .removalRejected, nil:
                Button("OK", role: .cancel) { state.dismiss() }
            }
        } message: {
            Text(state.message)
        }
        .onAppear { state.viewDidAppear() }
        .onDisappear { state.viewDidDisappear() }
    }
}

/// Ein einziger Dialog je bestätigter Staffelaktion. Die eingefrorenen Ziele liegen in den
/// übergebenen Closures; ein späterer Staffelwechsel kann sie deshalb nicht mehr verändern.
@MainActor
@Observable
final class SeasonDownloadPromptState {
    enum StartMode {
        case wifi
        case cellular
        case waitForWifi
        case queued
    }

    enum Kind {
        /// `deferredCellular` zählt die Zeilen, die diese Sammelaktion ausnimmt, weil sie ihre
        /// Mobilfunk-Freigabe bereits tragen (`DownloadPolicy.seasonStartDefers`). Sie steckt im
        /// Dialog, nicht in einem Hinweis danach: Der Dialog ist die Stelle, an der die Nutzerin
        /// entscheidet, und eine Zusage, die zwei Bildschirme später eingeschränkt wird, ist keine.
        case start(count: Int, isNumberedSeason: Bool, mode: StartMode, deferredCellular: Int)
        case remove(count: Int, isNumberedSeason: Bool)
    }

    private struct PendingConnectionNotice {
        let ticket: ConnectionNoticeTicket
        let action: () -> Void
        let isStillValid: () -> Bool
    }

    private(set) var kind: Kind?
    private(set) var notice: String?
    private var isViewActive = true
    private var requestToken: UInt64 = 0
    private var noticeTask: Task<Void, Never>?
    private var pendingAction: (() -> Void)?
    private var pendingConnectionCheck: ConnectionNoticeCheck?
    private var pendingIsStillValid: (() -> Bool)?
    /// Läuft nach Bestätigung („OK“) des Hinweises „Dein Anbieter erlaubt nur eine Verbindung" (B-859, B-933).
    private var pendingConnectionNotice: PendingConnectionNotice?

    var isPresented: Bool {
        get { kind != nil }
        set { if !newValue { kind = nil } }
    }

    var isNoticePresented: Bool {
        get { notice != nil }
        set { if !newValue { notice = nil } }
    }

    func presentStart(
        count: Int,
        isNumberedSeason: Bool,
        mode: StartMode,
        deferredCellular: Int = 0,
        connectionNotice: ConnectionNoticeCheck? = nil,
        visit: DownloadPromptVisit = .always,
        action: @escaping () -> Void
    ) {
        let isStillValid = visit.isCurrent
        guard isViewActive, isStillValid() else {
            invalidate()
            return
        }
        _ = resetDialogState()
        // Die Staffelbestätigung ist die Freigabe; der einmalige Kontohinweis folgt ihr und geht
        // dem Einreihen voran (B-859, B-933, gemeinsame Startfreigabe wie beim Einzelstart).
        pendingAction = action
        pendingConnectionCheck = connectionNotice
        pendingIsStillValid = isStillValid
        kind = .start(
            count: count, isNumberedSeason: isNumberedSeason, mode: mode,
            deferredCellular: deferredCellular
        )
    }

    func presentRemoval(
        count: Int,
        isNumberedSeason: Bool,
        visit: DownloadPromptVisit = .always,
        action: @escaping () -> Void
    ) {
        let isStillValid = visit.isCurrent
        guard isViewActive, isStillValid() else {
            invalidate()
            return
        }
        _ = resetDialogState()
        pendingAction = action
        pendingIsStillValid = isStillValid
        kind = .remove(count: count, isNumberedSeason: isNumberedSeason)
    }

    func confirm() {
        let action = pendingAction
        let check = pendingConnectionCheck
        let isStillValid = pendingIsStillValid ?? { true }
        let token = resetDialogState()
        guard let action, isViewActive, isStillValid() else { return }
        guard let check else {
            action()
            return
        }
        noticeTask = Task { @MainActor [weak self] in
            let ticket = await check.prepare()
            guard let self, !Task.isCancelled, self.isViewActive,
                  self.requestToken == token, isStillValid()
            else { return }
            self.noticeTask = nil
            if let ticket {
                self.pendingConnectionNotice = PendingConnectionNotice(
                    ticket: ticket,
                    action: action,
                    isStillValid: isStillValid
                )
                self.notice = ConnectionNoticeCheck.message
            } else {
                action()
            }
        }
    }

    func dismiss() {
        _ = resetDialogState()
    }

    func showNotice(_ message: String) {
        _ = resetDialogState()
        guard isViewActive else { return }
        notice = message
    }

    func dismissNotice() {
        let pending = pendingConnectionNotice
        _ = resetDialogState()
        guard let pending, isViewActive, pending.isStillValid() else { return }
        pending.ticket.acknowledge()
        pending.action()
    }

    func viewDidAppear() {
        isViewActive = true
    }

    func viewDidDisappear() {
        isViewActive = false
        invalidate()
    }

    /// Entwertet offenen Dialog, laufende Hinweis-Abfrage und offenen Hinweis, ohne den
    /// Kontohinweis als gesehen zu markieren.
    func invalidate() {
        _ = resetDialogState()
    }

    @discardableResult
    private func resetDialogState() -> UInt64 {
        requestToken &+= 1
        noticeTask?.cancel()
        noticeTask = nil
        pendingAction = nil
        pendingConnectionCheck = nil
        pendingIsStillValid = nil
        pendingConnectionNotice = nil
        kind = nil
        notice = nil
        return requestToken
    }

    var title: String {
        switch kind {
        case let .start(_, isNumberedSeason, _, _):
            if isNumberedSeason {
                String(localized: "Staffel herunterladen?")
            } else {
                String(localized: "Folgen herunterladen?")
            }
        case let .remove(_, isNumberedSeason):
            if isNumberedSeason {
                String(localized: "Staffel entfernen?")
            } else {
                String(localized: "Folgen entfernen?")
            }
        case nil:
            ""
        }
    }

    /// Die WLAN-Zusage nennt die ausgenommenen Zeilen mit, sobald es welche gibt — sonst verspräche
    /// der Dialog der Auswahl mehr, als die Aktion einlöst.
    private static func waitForWifiMessage(count: Int, deferredCellular: Int) -> String {
        let queued = CountedText.downloadQueuedForUnrestricted(count)
        guard deferredCellular > 0 else { return queued }
        // Zwei eigenständige Sätze, deshalb zwei Einträge: Die Ausnahme steht nicht in jedem
        // Dialog, und ein zusammengesetzter Schlüssel zwänge beide Sprachen in dieselbe Satzfolge.
        let exempt = CountedText.downloadCellularExempt(deferredCellular)
        return "\(queued) \(exempt)"
    }

    var message: String {
        switch kind {
        case let .start(count, _, mode, deferredCellular):
            switch mode {
            case .wifi:
                CountedText.downloadSequentially(count)
            case .cellular:
                CountedText.downloadOverCellular(count)
            case .waitForWifi:
                Self.waitForWifiMessage(count: count, deferredCellular: deferredCellular)
            case .queued:
                CountedText.downloadQueued(count)
            }
        case let .remove(count, _):
            CountedText.downloadsRemoved(count)
        case nil:
            ""
        }
    }

    var confirmationTitle: LocalizedStringKey {
        switch kind {
        case let .start(_, _, mode, _):
            mode == .waitForWifi ? "Später laden" : "Herunterladen"
        case .remove:
            "Entfernen"
        case nil:
            "OK"
        }
    }
}

extension View {
    func seasonDownloadPrompt(_ state: SeasonDownloadPromptState) -> some View {
        confirmationDialog(
            state.title,
            isPresented: Binding(get: { state.isPresented }, set: { state.isPresented = $0 }),
            titleVisibility: .visible
        ) {
            Button(state.confirmationTitle, role: state.kind.isRemoval ? .destructive : nil) {
                state.confirm()
            }
            Button("Abbrechen", role: .cancel) { state.dismiss() }
        } message: {
            Text(state.message)
        }
        .alert(
            "Staffel-Downloads",
            isPresented: Binding(
                get: { state.isNoticePresented }, set: { state.isNoticePresented = $0 }
            )
        ) {
            Button("OK", role: .cancel) { state.dismissNotice() }
        } message: {
            Text(state.notice ?? "")
        }
        .onAppear { state.viewDidAppear() }
        .onDisappear { state.viewDidDisappear() }
    }
}

private extension SeasonDownloadPromptState.Kind? {
    var isRemoval: Bool {
        guard case .remove = self else { return false }
        return true
    }
}
