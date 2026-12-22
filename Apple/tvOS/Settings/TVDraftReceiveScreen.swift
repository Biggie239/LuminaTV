import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVMetadata
import IPTVSync
import IPTVPairing

/// Vollbild-Empfang einer Draft-Sitzung (B-525 Task 6) — für die dritte 3a-Karte „Vom iPhone
/// übertragen" (`mode: .newSource`). Den 5e-Weg für den TMDB-Key gibt es seit B-822 (PR 5b) nicht mehr.
/// Bettet `TVPairingEntryCard` zentriert ein; nach einem erfolgreichen Empfang übernimmt dieser
/// Screen SOFORT (M7: Payload bleibt lokal in `handleReceived`, nie in `@State`):
/// - Quell-Draft (`.m3u`/`.xtream`): `AddSourceService.addSource` + `ImportFlowController.start` +
///   Push von `TVAddSourceResultScreen` (5c/5d, Task 5) — 1:1-Sequenz zu
///   `TVAddSourceFormScreen.createNewAndImport`/dessen Overlay-Beobachtung.
/// - Alles andere (`.tmdbKey`) lehnt `handleSourceDraft` mit einer Meldung ab. Die Karte fordert es
///   nie an und der Koordinator reicht es nicht durch; die Ablehnung hier ist der letzte Riegel.
struct TVDraftReceiveScreen: View {
    let mode: TVPairingEntryCard.Mode
    /// B-905 PR 7c (AT-1, E-09): Bei offenem Schalter wird eine mitgelieferte XMLTV-Altadresse entfernt.
    var epgSourcesOffered: Bool = EPGSourcesReleaseGate.isOfferedInThisBuild
    /// Poppt den KOMPLETTEN Flow zurück ins Quellen-Pane (Muster `TVAddSourceTypeScreen.onFinish`).
    var onFinish: () -> Void = {}

    @Environment(\.modelContext) private var modelContext
    @Environment(ImportFlowController.self) private var importController
    @Environment(SourceSwitchCoordinator.self) private var sourceSwitchCoordinator
    @Environment(ParentalControlModel.self) private var parentalControl
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss

    /// Muster `TVAddSourceFormScreen`: gesetzt, sobald `AddSourceService.addSource` in dieser
    /// Screen-Sitzung einmal erfolgreich war. Neben der Overlay-Beobachtung unten (Zuordnung des
    /// Import-Ergebnisses) steuert dieser Wert auch die Idempotenz in `handleSourceDraft` (ein
    /// erneut über die Karte gesendeter Draft MIT GLEICHEM Quelltyp aktualisiert nur noch das
    /// Secret der bestehenden Quelle; ein Draft mit ANDEREM Quelltyp löscht die alte Quelle und
    /// legt eine frische an, s. dortige Doku) sowie „Erneut versuchen" auf 5d
    /// (`retryFromResultScreen`) — Retry startet den Import DERSELBEN Quelle neu, statt eine neue
    /// anzulegen (s. dortige Doku). Beide Wiederverwendungs-/Löschzweige greifen aber
    /// NUR, solange `createdSourceImported == false` — s. dortige Doku.
    @State private var createdSource: SourceSnapshot?
    /// „Erfolgreiche Quelle darf nie verloren gehen":
    /// `true` GENAU dann, wenn `createdSource` den Import bereits ERFOLGREICH durchlaufen hat
    /// (gesetzt exakt dort, wo die Overlay-Beobachtung unten `.success(...)` ableitet). Tippt die
    /// Nutzerin danach per tvOS-Zurück auf diesen Screen zurück und sendet über „Neu anzeigen"
    /// einen weiteren Draft, darf `handleSourceDraft` diese bereits erfolgreiche `createdSource`
    /// NIE mehr löschen oder überschreiben — s. dortige Doku für die drei resultierenden Pfade.
    @State private var createdSourceImported = false
    @State private var awaitingImportOverlayDismiss = false
    @State private var outcome: AddSourceOutcome?
    /// B-569: Reload-Token für den Vollbild-QR. Ein Erhöhen re-mountet die eingebettete
    /// `TVPairingEntryCard` (`.id(reloadToken)`) und erzwingt so eine frische Pairing-Sitzung (neues
    /// Schlüsselpaar/QR/Kurzcode) — dieser Screen besitzt die Reload-Aktion damit selbst (die Karte
    /// läuft mit `showsInlineReload: false`), statt sie doppelt neben der Fußzeile zu zeigen.
    @State private var reloadToken = 0
    /// B-569: Fokus-Anker. Der Vollbild-QR-Screen hatte im aktiven Zustand KEIN fokussierbares
    /// Element (nur QR-Bild + Kurzcode bzw. ein Ladekreisel). Ein per `NavigationStack` gepushtes
    /// tvOS-Ziel ohne fokussierbaren Inhalt nimmt keinen Fokus auf — die Menü-/Zurück-Taste greift
    /// dann nicht mehr am Stack, sondern verlässt LuminaTV zum Home-Bildschirm. Der immer sichtbare,
    /// standardfokussierte „Abbrechen"-Button (Fußzeile) ist dieser Anker: mit ihm poppt die
    /// Menü-Taste wieder korrekt zur Typwahl bzw. in die Einstellungen zurück.
    @FocusState private var isCancelFocused: Bool

    var body: some View {
        VStack(spacing: Spacing.s32) {
            Text(titleText)
                .font(TextRole.pageTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .accessibilityAddTraits(.isHeader)

            TVPairingEntryCard(mode: mode, showsInlineReload: false, onReceive: handleReceived)
                .frame(maxWidth: 640) // raster-ausnahme: Breite der Karte, gleich in `TVMDBListTransferScreen`
                .id(reloadToken)

            footer
        }
        .padding(Spacing.s48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .leinwandScreenBackground(colorScheme)
        // B-569: Startfokus auf „Abbrechen" — sicherer Standard und zugleich der Fokus-Anker, der die
        // native Menü-Zurück-Navigation im gepushten Ziel überhaupt erst funktionieren lässt.
        .defaultFocus($isCancelFocused, true)
        // Overlay-Beobachtung (Muster `TVAddSourceFormScreen`/`CredentialPairingReceiveView`):
        // reagiert NUR auf den true→false-Übergang, während `awaitingImportOverlayDismiss` das
        // aktiv erwartet.
        .onChange(of: importController.isPresented) { wasPresented, isPresented in
            guard awaitingImportOverlayDismiss, wasPresented, !isPresented else { return }
            awaitingImportOverlayDismiss = false
            guard let createdSource else { return }
            if let derived = Self.deriveOutcome(
                from: importController.phase, displayName: createdSource.displayName, sourceID: createdSource.id
            ) {
                // GENAU hier, wo `.success(...)` abgeleitet wird, gilt die Quelle als
                // dauerhaft erfolgreich importiert — `handleSourceDraft` darf sie ab jetzt nie mehr
                // löschen/überschreiben, s. `createdSourceImported`-Doku.
                if case .success = derived {
                    createdSourceImported = true
                }
                outcome = derived
            } else {
                onFinish()
            }
        }
        .navigationDestination(item: $outcome) { outcome in
            TVAddSourceResultScreen(
                outcome: outcome,
                onActivate: { activateImportedSource($0) },
                onDone: onFinish,
                onRetry: retryFromResultScreen
            )
        }
    }

    /// B-569: permanent sichtbare, fokussierbare Fußzeile des Vollbild-QR-Screens. „Code neu
    /// anzeigen" erzeugt über `reloadToken` eine frische Pairing-Sitzung (löst auch einen bereits
    /// abgelaufenen Code auf und erklärt den nächsten Schritt); „Abbrechen" poppt über `dismiss()`
    /// diesen einen Screen zurück zur Typwahl (3a).
    /// Beide Buttons sind gleich gestaltete Fokusziele und liegen in einer eigenen `focusSection`,
    /// damit die Siri-Remote sauber zwischen ihnen wechselt.
    private var footer: some View {
        DialogButtonStack {
            footerButton("Code neu anzeigen") { reloadToken += 1 }
            footerButton("Abbrechen") { dismiss() }
                .focused($isCancelFocused)
        }
        .focusSection()
        .padding(.top, Spacing.s8)
    }

    private func footerButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            DialogButtonLabel(title: title)
        }
        .dialogButtonStyle()
        .accessibilityLabel(Text(title))
    }

    /// „Erneut versuchen" auf 5d: war `createdSource`
    /// bereits gesetzt, ist die Quelle in dieser Sitzung schon angelegt worden — nur der IMPORT
    /// scheiterte. Vorher poppte dieser Callback nur zurück zur Karte, die eine komplett neue
    /// Draft-Sitzung anbot; sendete die Nutzerin denselben Draft erneut, lief `handleSourceDraft`
    /// wieder komplett durch `addSource` → doppelte Quelle mit denselben Zugangsdaten (`addSource`
    /// erzeugt bei jedem Aufruf einen frischen `credentialRef`, die Dubletten-Prüfung im Repository
    /// greift deshalb nie). Fix (Muster `TVAddSourceFormScreen.retryFromResultScreen`): den Import
    /// DERSELBEN Quelle neu anstoßen, statt zur Karte zurückzukehren — das Secret liegt bereits
    /// unter `createdSource.credentialRef` in der Keychain (aus dem vorherigen `addSource`-Lauf),
    /// ein erneutes Schreiben ist dafür nicht nötig.
    /// Ist `createdSource == nil` (schon `addSource` selbst schlug fehl, keine Quelle entstand),
    /// bleibt der alte Rückweg zur Karte korrekt — dort startet eine komplett neue Sitzung.
    /// „Als aktive Quelle verwenden": eine Nutzeraktion; die Berechtigung entsteht beim Klick frisch,
    /// `commitAfterImport` verlangt sie an der Schreibstelle (B-906 PR A).
    private func activateImportedSource(_ sourceID: UUID) {
        guard let authorization = parentalControl.authorization(for: .sourceManagement) else { return }
        sourceSwitchCoordinator.commitAfterImport(authorization: authorization, sourceID: sourceID)
    }

    private func retryFromResultScreen() {
        outcome = nil
        guard createdSource != nil else { return }
        retryImport()
    }

    /// Startet den Import der bereits angelegten `createdSource` neu (Muster
    /// `CredentialPairingReceiveView`/`TVAddSourceFormScreen.resubmitAfterEdit`): `retry()` nutzt
    /// die zuletzt per `start(source:container:)` übergebene Quelle/Container intern weiter, ein
    /// erneutes `start(...)` ist deshalb nicht nötig. `isPresented` steht nach dem vorherigen
    /// Fehlschlag bereits wieder auf `false` (die Nutzerin hat das Overlay gesehen und weggetippt,
    /// bevor 5d erschien) — hier wieder explizit auf `true`, rein konsumierend, keine
    /// `ImportFlowController`-Änderung.
    private func retryImport() {
        awaitingImportOverlayDismiss = true
        importController.isPresented = true
        importController.retry()
    }

    private var titleText: LocalizedStringKey {
        switch mode {
        case .newSource, .sourceKind, .mdblistKey: "Vom iPhone übertragen"
        }
    }

    /// M7: `payload` ist eine LOKALE Parameter-Variable — wird hier synchron/asynchron verarbeitet
    /// und danach fallengelassen, nie in `@State` abgelegt. `throws` —
    /// schlägt die Übernahme fehl, wirft dieser Router die `PairingApplyFailure` der jeweiligen
    /// Übernahme-Funktion weiter, damit `TVPairingEntryCard` NUR bei echtem Erfolg „Übertragen" zeigt.
    private func handleReceived(_ payload: PairingDraftPayload) async throws {
        try await handleSourceDraft(payload)
    }

    /// 1:1-Sequenz zu `TVAddSourceFormScreen.createNewAndImport`: `AddSourceService.addSource` →
    /// frischer Snapshot → `ImportFlowController.start`. Das globale `ImportProgressScreen`-Overlay
    /// übernimmt, dieser Screen bleibt währenddessen unsichtbar darunter stehen (Muster
    /// `awaitingImportOverlayDismiss`) und pusht erst danach 5c/5d.
    ///
    /// Schlägt `addSource` fehl oder ist der frische Snapshot nicht ladbar,
    /// wirft diese Funktion zusätzlich zum bestehenden `outcome = .failure(...)` (5d-Push) eine
    /// `PairingApplyFailure` — sonst hätte `TVPairingEntryCard` trotz Fehlschlag „Übertragen" gezeigt.
    ///
    /// „Erfolgreiche Quelle darf nie verloren gehen": drei sich gegenseitig
    /// ausschließende Pfade, jeder endet mit GENAU einer konsistenten Quelle:
    /// 1. `createdSource == nil` (erster Versuch dieser Sitzung) → normaler `addSource`-Pfad unten.
    /// 2. `createdSource` gesetzt, aber NOCH NICHT erfolgreich importiert (voriger Import scheiterte
    ///    oder läuft noch) → die bisherigen Wiederverwendungs-/Löschzweige (s. unten):
    ///    gleicher Quelltyp aktualisiert nur das Secret, anderer Quelltyp löscht die alte (ohnehin
    ///    gescheiterte) Quelle vor dem `addSource`-Pfad.
    /// 3. `createdSource` gesetzt UND bereits erfolgreich importiert (`createdSourceImported`) — z. B.
    ///    die Nutzerin ging per tvOS-Zurück von 5c zurück auf diesen Screen und sendet über „Neu
    ///    anzeigen" einen weiteren Draft. Die Wiederverwendungs-/Löschzweige dürfen HIER NICHT
    ///    laufen (sie würden die bereits erfolgreich angelegte Quelle löschen oder ihr Secret
    ///    überschreiben — Datenverlust). Stattdessen fällt dieser Pfad direkt durch zum normalen
    ///    `addSource`-Pfad: der neue Draft wird als frische, ZUSÄTZLICHE Quelle behandelt, die
    ///    bestehende bleibt unangetastet stehen, `createdSource`/`createdSourceImported` werden auf
    ///    die neue Quelle zurückgesetzt.
    /// Nutzerentscheid 2026-08-21 (Blocker 1, Punkt 4 kehrt sich um): schreibt bewusst KEINEN
    /// B-733-Marker (`Source.epgOverrideSetAt`) — auch wenn `payload.secret` eine v2-Nutzlast mit
    /// Übersteuerung trägt (seit diesem PR möglich, `CredentialPairingSendDraftView` schickt das
    /// Feld mit). Der Marker reist über CloudKit auf alle Geräte, die tvOS-Keychain synchronisiert
    /// aber grundsätzlich nie (Architekturregel 4, B-517) — ein hier gesetzter Marker würde auf
    /// iPhone und iPad eine Adresse als erwartet melden, die sie nie bekommen können. Die
    /// entstehende Quelle trägt die Übersteuerung deshalb NUR gerätelokal im Secret; iPhone und
    /// iPad leiten für sie automatisch ab, weil sie die Adresse dort tatsächlich nicht haben — das
    /// ist hier der korrekte, erwartete Zustand, nicht ein Rückstand. NICHT „reparieren"
    /// (nachträglich `updateDetails`/`rename` mit Marker ergänzen) — genau das würde Blocker 1
    /// wieder einführen.
    private func handleSourceDraft(_ payload: PairingDraftPayload) async throws {
        let container = modelContext.container
        do {
            // B-822 / B-765 / B-905 PR 8 (AT-1): Zieltypisierte Prüfung gegen die gewählte
            // Entwurfsart VOR jeder Mutation (Neuanlage und Neuversuch nach Fehlimport).
            guard let draft = try PairingSecretValidation.validatedSourceDraft(
                from: payload, epgSourcesOffered: epgSourcesOffered
            ) else {
                throw PairingApplyFailure(message: String(localized: "Dieser Inhalt wird nicht mehr unterstützt."))
            }
            let funnel = SourceWriteJobs.funnel(parental: parentalControl, container: container)
            // Pfad 2 (s. Doku oben): nur relevant, solange die bestehende `createdSource` NOCH NICHT
            // erfolgreich importiert wurde — sonst (Pfad 3) fällt dieser gesamte Block durch zum
            // `addSource`-Pfad unten, OHNE die bereits erfolgreiche Quelle anzufassen.
            if let createdSource, !createdSourceImported {
                try await resendExisting(
                    createdSource, draft: draft, funnel: funnel, displayName: payload.displayName,
                    container: container
                )
                return
            }
            try await createFresh(draft, funnel: funnel, container: container)
        } catch let failure as PairingApplyFailure {
            throw failure
        } catch {
            let message = SourceFormLogic.errorDescription(for: error)
            outcome = .failure(message: message)
            throw PairingApplyFailure(message: message)
        }
    }

    /// Erneuter Versand nach Fehlimport: gleicher Typ überschreibt und benennt um, anderer Typ ersetzt die
    /// alte Quelle (B-805). `createdSource` wird genau geleert, wenn die alte Quelle bestätigt
    /// weg ist (`sourceMissing`, `createFailed`, `refused(missing)`); Plan 9b.
    private func resendExisting(
        _ existing: SourceSnapshot, draft: SourceDraft, funnel: SourceMutationFunnel,
        displayName: String, container: ModelContainer
    ) async throws {
        if existing.kind == draft.kind {
            try await overwrite(existing, draft: draft, funnel: funnel, displayName: displayName)
            return
        }
        switch await funnel.replace(staleID: existing.id, credentialHint: existing.credentialRef, with: draft) {
        case .replaced(let snapshot):
            adopt(snapshot, container: container)
        case .refused(let state):
            if state == .missing { createdSource = nil }
            throw reject(ParentalSensitiveArea.lockedWriteMessage)
        case .deleteFailed:
            throw reject(SourceCreateResult.failureText)
        case .createFailed:
            createdSource = nil
            throw reject(SourceCreateResult.failureText)
        case .createFailedSecretLeftBehind:
            createdSource = nil
            throw reject(SourceCreateResult.rollbackFailureText)
        }
    }

    /// Gleicher Typ: Secret überschreiben und umbenennen, Import derselben Quelle neu anstoßen.
    private func overwrite(
        _ existing: SourceSnapshot, draft: SourceDraft, funnel: SourceMutationFunnel, displayName: String
    ) async throws {
        guard existing.credentialRef != nil else {
            throw reject(String(localized: "Zugangsdaten konnten nicht aktualisiert werden."))
        }
        // Auch den Anzeigenamen des Drafts übernehmen — sonst importierte ein
        // korrigierter Draft unter dem ALTEN `Source.displayName`. Der Trichter liest Referenz und
        // Freigabe im Tor und liefert den frischen Snapshot für 5c.
        switch await funnel.update(.init(id: existing.id, displayName: displayName, secret: draft.secret)) {
        case .updated(let refreshed):
            createdSource = refreshed
            retryImport()
        case .refused:
            throw reject(ParentalSensitiveArea.lockedWriteMessage)
        case .sourceMissing:
            createdSource = nil // bestätigt weg: kein Verweis, kein Secret für sie
            throw reject(SourceCreateResult.failureText)
        case .failed:
            throw reject(SourceCreateResult.failureText)
        case .rollbackFailed:
            throw reject(SourceCreateResult.rollbackFailureText)
        }
    }

    private func createFresh(
        _ draft: SourceDraft, funnel: SourceMutationFunnel, container: ModelContainer
    ) async throws {
        switch await funnel.create(draft) {
        case .created(let snapshot): adopt(snapshot, container: container)
        case .refused: throw reject(ParentalSensitiveArea.lockedWriteMessage)
        case .failed: throw reject(SourceCreateResult.failureText)
        case .failedSecretLeftBehind: throw reject(SourceCreateResult.rollbackFailureText)
        }
    }

    /// Meldet einen Fehler an die Karte und setzt das 5d-Ergebnis (nichts wurde über den Trichter verändert
    /// oder der Trichter hat zurückgenommen).
    private func reject(_ message: String) -> PairingApplyFailure {
        outcome = .failure(message: message)
        return PairingApplyFailure(message: message)
    }

    /// Übernimmt die frisch angelegte Quelle und startet ihren Import.
    private func adopt(_ snapshot: SourceSnapshot, container: ModelContainer) {
        createdSource = snapshot
        createdSourceImported = false
        awaitingImportOverlayDismiss = true
        importController.start(source: snapshot, container: container)
    }

    /// Identisch zu `TVAddSourceFormScreen.deriveOutcome` (dort `private`, keine Code-Teilung ohne
    /// Änderung jener Datei möglich) — übersetzt die Overlay-`phase` beim Schließen in ein
    /// Ergebnis; `nil` bedeutet „kein Ergebnis-Screen, sauber zurück" (Nutzer-Abbruch im Overlay).
    private static func deriveOutcome(
        from phase: ImportFlowController.Phase, displayName: String, sourceID: UUID
    ) -> AddSourceOutcome? {
        switch phase {
        case .finished(let summary):
            return .success(sourceID: sourceID, displayName: displayName, summary: summary)
        case .failed(let message):
            return .failure(message: message)
        case .running:
            return nil
        case .queueSummary:
            return nil
        }
    }
}
