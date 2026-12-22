import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync
import IPTVPairing

/// Spaltenbreiten des Formulars (R10b-7b), bewusst lokal benannt.
private enum AddSourceFormMetrics {
    /// Höchstbreite der Formularspalte.
    static let formColumnMaxWidth: CGFloat = 720 // raster-ausnahme: Spaltenbreite des Formulars laut Handoff
    /// Höchstbreite der iPhone-Karte neben dem Formular.
    static let iPhoneCardMaxWidth: CGFloat = 520 // raster-ausnahme: Kartenbreite neben dem Formular laut Handoff
}

/// Formular 3b (Xtream) / 4b (M3U) — EINE Datei für beide, `kind` (aus der Typ-Wahl 3a) entscheidet
/// über die gezeigten Felder (B-525 Task 5). Speichern-Sequenz identisch zu `SourceEditView+Actions.
/// saveNewSource`: `AddSourceService.addSource` → frischer Snapshot via `repository.source(id:)` →
/// `ImportFlowController.start(source:container:)`. Das globale `ImportProgressScreen`-Overlay
/// übernimmt während des Imports (unverändert, `AppRootView`); dieser Screen bleibt währenddessen
/// UNSICHTBAR darunter im `NavigationStack` stehen (Muster `CredentialPairingReceiveView`s
/// `awaitingImportOverlayDismiss`) und pusht ERST NACH dessen Schließen den Ergebnis-Screen
/// (5c/5d, `TVAddSourceResultScreen`) über eine EIGENE, lokale `.navigationDestination(item:)`.
///
/// Schlägt bereits `AddSourceService.addSource` fehl (Save-Fehler VOR jedem Import), erscheint 5d
/// DIREKT, ohne dass das Overlay je sichtbar wird (Entscheidungsnotiz Brief).
struct TVAddSourceFormScreen: View {
    let kind: SourceKind
    /// B-905 PR 7c (E-09, AT-1): Bei offenem Schalter entfällt das XMLTV-Feld und keine Altadresse geht in die Nutzlast.
    var epgSourcesOffered: Bool = EPGSourcesReleaseGate.isOfferedInThisBuild
    /// Poppt den KOMPLETTEN Flow zurück ins Quellen-Pane — durchgereicht bis zu
    /// `TVAddSourceResultScreen`s „Fertig"/„Als aktive Quelle verwenden" (s. dortige Doku).
    let onFinish: () -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(ImportFlowController.self) private var importController
    @Environment(SourceSwitchCoordinator.self) private var sourceSwitchCoordinator
    @Environment(ParentalControlModel.self) private var parentalControl
    @Environment(\.colorScheme) private var colorScheme
    // Nicht `private` (nur modul-intern sichtbar) — die ausgelagerte `applyDraft`-Extension in
    // `TVAddSourceFormScreen+Draft.swift` (file_length-Aufteilung, Task 6) schreibt in diese Felder;
    // Swifts `private` ist datei-scoped und wäre für eine Extension in einer ANDEREN Datei nicht
    // erreichbar. Exakt dasselbe SE-0169-Muster wie `SourceEditView`s `@State`-Member (dort
    // dokumentiert). Die übrigen `@State`-Member unten bleiben `private` (nur dieser Screen nutzt sie).
    @State var displayName = ""
    @State var playlistURL = ""
    @State var epgOverrideURL = ""
    @State var serverURL = ""
    @State var username = ""
    @State var password = ""

    /// Gesetzt, sobald `AddSourceService.addSource` in DIESER Flow-Sitzung einmal erfolgreich war —
    /// ein erneuter Submit (nach „Eingaben ändern" auf 5d) aktualisiert dann NUR noch das Secret
    /// unter derselben `credentialRef` statt erneut `addSource` aufzurufen (sonst Doppel-/
    /// Fehlversuch auf einer bereits existierenden Quelle); Reuse nur bei `!createdSourceImported`.
    @State private var createdSource: SourceSnapshot?
    /// `true`, sobald `createdSource` den Import erfolgreich durchlaufen hat
    /// (dieselbe Klasse wie `TVDraftReceiveScreen.createdSourceImported`): danach darf ein erneuter
    /// Submit (tvOS-Zurück vom 5c-Screen) die Quelle NIE überschreiben — er legt frisch zusätzlich an.
    @State private var createdSourceImported = false
    @State private var isSubmitting = false
    /// Muster `CredentialPairingReceiveView.awaitingImportOverlayDismiss` (B-526-fokus-sicher):
    /// `true` GENAU zwischen Import-Start und dem Wieder-Schließen des globalen Overlays — erst
    /// dann darf `outcome` gesetzt werden (sonst ein spurious 5c/5d, falls das Overlay aus anderem
    /// Grund kurz auf/zu ginge).
    @State private var awaitingImportOverlayDismiss = false
    @State private var outcome: AddSourceOutcome?

    @FocusState private var focusedField: FormFocusField?

    /// Task 6 (Pairing v2) hat diese Konstante angehoben — der iPhone-Karten-Slot ist damit
    /// permanent sichtbar (Handoff 3b/4b).
    private static let isIPhoneTransferAvailable = true

    private var trimmedDisplayName: String {
        displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isValid: Bool {
        SourceFormLogic.isFormValid(
            kind: kind, displayName: displayName, playlistURL: playlistURL,
            serverURL: serverURL, username: username, password: password,
            epgOverrideURL: EPGSourceTVRules.effectiveCreateEPGOverride(epgOverrideURL, epgSourcesOffered: epgSourcesOffered)
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s32) {
                Text(titleText)
                    .font(TextRole.pageTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .accessibilityAddTraits(.isHeader)

                HStack(alignment: .top, spacing: Spacing.s64) {
                    formColumn
                        .frame(maxWidth: AddSourceFormMetrics.formColumnMaxWidth, alignment: .leading)

                    // iPhone-Karten-Slot (Handoff 3b/4b): Task 6 aktiviert ihn — s. Konstante oben.
                    if Self.isIPhoneTransferAvailable {
                        iPhoneCardSlot
                    }
                }
            }
            .padding(.horizontal, Spacing.s80)
            .padding(.vertical, Spacing.s48)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .leinwandScreenBackground(colorScheme)
        .defaultFocus($focusedField, .name)
        // Overlay-Beobachtung (Muster `CredentialPairingReceiveView`): reagiert NUR auf den
        // true→false-Übergang, während `awaitingImportOverlayDismiss` das aktiv erwartet — kein
        // spurious 5c/5d durch ein Overlay, das aus einem anderen Grund (z. B. Refresh einer
        // anderen Quelle) kurz auf/zu geht.
        .onChange(of: importController.isPresented) { wasPresented, isPresented in
            guard awaitingImportOverlayDismiss, wasPresented, !isPresented else { return }
            awaitingImportOverlayDismiss = false
            guard let createdSource else { return }
            if let derived = Self.deriveOutcome(
                from: importController.phase, displayName: trimmedDisplayName, sourceID: createdSource.id
            ) {
                if case .success = derived { createdSourceImported = true } // dauerhaft importiert
                outcome = derived
            } else {
                // Abbruch (`deriveOutcome` == nil, phase noch `.running` beim Overlay-Schließen):
                // die angelegte Quelle bleibt bestehen (`addSource` lief VOR `start`) — sauber
                // zurück ins Quellen-Pane statt eines irreführenden 5d. Details s. `deriveOutcome`.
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

    // MARK: - Formular-Spalte

    private var formColumn: some View {
        VStack(alignment: .leading, spacing: Spacing.s20) {
            FormFieldCard(
                label: "Name", placeholder: "Erforderlich", text: $displayName,
                colorScheme: colorScheme, focusedField: $focusedField, focusValue: .name
            )

            switch kind {
            case .m3uURL:
                FormFieldCard(
                    label: "Playlist-URL", placeholder: "Erforderlich", text: $playlistURL,
                    colorScheme: colorScheme, focusedField: $focusedField, focusValue: .primaryURL
                )
                if SourceFormLogic.isPlainHTTPAddress(playlistURL) {
                    plainHTTPWarning
                }
                if !epgSourcesOffered {
                    FormFieldCard(
                        label: "Eigene XMLTV-Adresse", placeholder: "Optional", text: $epgOverrideURL,
                        colorScheme: colorScheme, focusedField: $focusedField, focusValue: .epgOverride
                    )
                    // Nutzerentscheid 2026-08-21 (Blocker 1): wie der B-517-Hinweis zu Zugangsdaten —
                    // gerätelokal, kein Marker, keine Synchronisierung (Preis bewusst angenommen).
                    Text("Gilt nur für dieses Apple TV und wird nicht mit anderen Geräten geteilt.")
                        .font(TextRole.meta.font)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                }
            case .xtream:
                FormFieldCard(
                    label: "Server-URL", placeholder: "Erforderlich", text: $serverURL,
                    colorScheme: colorScheme, focusedField: $focusedField, focusValue: .primaryURL
                )
                if SourceFormLogic.isPlainHTTPAddress(serverURL) {
                    plainHTTPWarning
                }
                FormFieldCard(
                    label: "Benutzername", placeholder: "Erforderlich", text: $username,
                    colorScheme: colorScheme, focusedField: $focusedField, focusValue: .username
                )
                FormFieldCard(
                    label: "Passwort", placeholder: "Erforderlich", text: $password, isSecure: true,
                    colorScheme: colorScheme, focusedField: $focusedField, focusValue: .password
                )
            case .stalker:
                EmptyView()
            }

            ctaButton
        }
    }

    private var ctaButton: some View {
        Button(action: submit) {
            // Der Fortschritt ersetzt das Zeichen; unter dem Kreisel wird die Fläche nicht matt.
            TVActionRowLabel(title: "Hinzufügen", symbol: "plus.circle", isWorking: isSubmitting)
        }
        .tvActionRowButtonStyle()
        .disabled(!isValid || isSubmitting)
        .accessibilityLabel(Text("Quelle hinzufügen"))
        .padding(.top, Spacing.s8)
        // Task 6: Fokus-Ziel für `applyDraft(...)` — „Fokus springt auf die CTA" (Handoff 3b/4b),
        // sobald ein Draft vom iPhone die Felder befüllt hat.
        .focused($focusedField, equals: .submit)
    }

    /// B-767: Hinweis unter dem URL-Feld, sobald die eingegebene Adresse mit `http://` beginnt —
    /// gleiche Prüfung (`SourceFormLogic.isPlainHTTPAddress`) und gleicher Wortlaut wie die
    /// iOS-Fassung (`SourceEditForm+Fields.swift`), nur in der lokalen tvOS-Fußnotengröße
    /// (Muster: die „Gilt nur für dieses Apple TV…"-Zeile direkt darüber). `lock.open` trägt den
    /// Zustand zusätzlich zum Text, damit er nicht ausschließlich über Farbe vermittelt wird.
    private var plainHTTPWarning: some View {
        Label {
            Text("Unverschlüsselte Verbindung. Zugangsdaten werden im Klartext übertragen.")
        } icon: {
            Image(systemName: "lock.open")
        }
        .font(TextRole.meta.font)
        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        .accessibilityLabel(Text("Unverschlüsselte Verbindung. Zugangsdaten werden im Klartext übertragen."))
    }

    private var titleText: LocalizedStringKey {
        switch kind {
        case .m3uURL: "M3U-Playlist"
        case .xtream: "Xtream-Zugang"
        case .stalker: ""
        }
    }

    /// iPhone-Karten-Slot (Task 6, Handoff 3b/4b: „Lieber am iPhone eingeben?", permanent
    /// sichtbar, kind-gebundene Draft-Sitzung — die Karte fordert deshalb NUR den zu diesem
    /// Formular passenden `PairingDraftKind` an, s. `TVPairingEntryCard.Mode.sourceKind`). Jeder
    /// empfangene Entwurf füllt die Felder LIVE über `applyDraft(...)` und schiebt den Fokus auf
    /// die CTA (Handoff: „Fokus springt auf die CTA").
    @ViewBuilder
    private var iPhoneCardSlot: some View {
        TVPairingEntryCard(mode: .sourceKind(kind)) { payload in
            guard let draftKind = Self.sourceKind(for: payload.kind) else { return }
            applyDraft(
                kind: draftKind, displayName: payload.displayName,
                secretFields: Self.draftFields(from: payload)
            )
            focusedField = .submit
        }
        .frame(maxWidth: AddSourceFormMetrics.iPhoneCardMaxWidth)
    }

    // MARK: - Speichern/Import

    /// B-905 PR 7c: Eine gemeinsame Auflösung für Erstversuch und Neuversuch, damit
    /// bei offenem Schalter auch nach „Erneut versuchen“ keine Altadresse in die Nutzlast gelangt.
    private func resolveCreatePayload() -> SourceFormLogic.CreateResolution? {
        SourceFormLogic.resolveForCreate(
            kind: kind, playlistURL: playlistURL, serverURL: serverURL, username: username, password: password,
            epgOverrideURL: EPGSourceTVRules.effectiveCreateEPGOverride(
                epgOverrideURL, epgSourcesOffered: epgSourcesOffered
            )
        )
    }

    private func submit() {
        guard isValid, !isSubmitting else { return } // !isSubmitting: kein Doppel-Anlegen bei schnellem Retry-Doppeltipp
        guard let resolution = resolveCreatePayload() else {
            // Save-Fehler VOR jedem Import (Entscheidungsnotiz Brief): 5d direkt, ohne dass das
            // Overlay je erscheint. Sollte praktisch nie eintreten — `isValid` prüft die URL bereits.
            outcome = .failure(message: String(localized: "Ungültige Server-URL."))
            return
        }
        // Binding umbenennen: `if let createdSource` würde das @State beschatten und
        // `createdSource = nil` im create-Closure als Zuweisung an eine let-Konstante scheitern
        // (Release-Archive, Swift 6).
        if let pendingSource = createdSource, !createdSourceImported {
            switch SourceFormLogic.provisionalResubmitPlan(
                existingKind: pendingSource.kind, resolution: resolution
            ) {
            case .updateInPlace(let secret):
                resubmitAfterEdit(
                    createdSource: pendingSource, displayName: trimmedDisplayName, secret: secret
                )
            case .replaceAfterDelete(let resolvedKind, let secret):
                // Typ-Wechsel (z. B. stille M3U→Xtream-Hebung): Löschung muss gelingen, sonst
                // Fehler statt Doppelquelle (B-805). B-906 PR A (Plan 9b):
                // Der erneute Versand ist eine NEUE Nutzeraktion; Löschen und Anlegen laufen als ein
                // Auftrag im Trichter (Freigabe im Tor, Tor der alten Quelle bis nach der Neuanlage).
                isSubmitting = true
                let container = modelContext.container
                let funnel = SourceWriteJobs.funnel(parental: parentalControl, container: container)
                let stale = pendingSource
                let draft = SourceDraft(kind: resolvedKind, displayName: trimmedDisplayName, secret: secret)
                Task { @MainActor in
                    defer { isSubmitting = false }
                    // `createdSource` wird genau dann geleert, wenn die alte Quelle bestätigt weg ist.
                    switch await funnel.replace(staleID: stale.id, credentialHint: stale.credentialRef, with: draft) {
                    case .replaced(let snapshot):
                        adoptAndImport(snapshot, container: container)
                    case .refused(let state):
                        if state == .missing { createdSource = nil }
                        outcome = .failure(message: ParentalSensitiveArea.lockedWriteMessage)
                    case .deleteFailed:
                        outcome = .failure(message: SourceCreateResult.failureText)
                    case .createFailed:
                        createdSource = nil
                        outcome = .failure(message: SourceCreateResult.failureText)
                    case .createFailedSecretLeftBehind:
                        createdSource = nil
                        outcome = .failure(message: SourceCreateResult.rollbackFailureText)
                    }
                }
            }
        } else {
            // Kein `createdSource` oder bereits importiert → frisch statt Überschreiben.
            createNewAndImport(displayName: trimmedDisplayName, kind: resolution.kind, secret: resolution.secret)
        }
    }

    /// Erster Versuch dieser Flow-Sitzung — exakt die Sequenz aus `SourceEditView+Actions.
    /// saveNewSource`, ausgeführt vom Schreibtrichter (B-906 PR A, Plan 9b: atomar, Freigabe im Tor).
    /// Nutzerentscheid 2026-08-21 (Blocker 1): tvOS-Secrets synchronisieren nie (Regel 4, B-517) —
    /// der Marker darf hier NICHT gesetzt werden (`epgOverrideExpected == nil`).
    private func createNewAndImport(displayName: String, kind: SourceKind, secret: Data) {
        isSubmitting = true
        let container = modelContext.container
        let funnel = SourceWriteJobs.funnel(parental: parentalControl, container: container)
        let draft = SourceDraft(kind: kind, displayName: displayName, secret: secret)
        Task {
            defer { isSubmitting = false }
            switch await funnel.create(draft) {
            case .created(let snapshot): adoptAndImport(snapshot, container: container)
            case .refused: outcome = .failure(message: ParentalSensitiveArea.lockedWriteMessage)
            case .failed: outcome = .failure(message: SourceCreateResult.failureText)
            case .failedSecretLeftBehind: outcome = .failure(message: SourceCreateResult.rollbackFailureText)
            }
        }
    }

    /// Übernimmt die frisch angelegte Quelle und startet ihren Import.
    private func adoptAndImport(_ snapshot: SourceSnapshot, container: ModelContainer) {
        createdSource = snapshot
        // Frische Quelle → Erfolgs-Siegel zurücksetzen.
        createdSourceImported = false
        awaitingImportOverlayDismiss = true
        importController.start(source: snapshot, container: container)
    }

    /// Erneuter Versuch NACH „Eingaben ändern" (Quelle existiert bereits) — Secret unter der
    /// bestehenden `credentialRef` schreiben, dann UNBEDINGT umbenennen, exakt wie
    /// `SourceEditView+Actions.saveEditedSource` (Secret zuerst, dann `rename` auf den AKTUELLEN
    /// `displayName`). Bewusst OHNE stale-State-Bedingung: `createdSource` ist ein `@State`-Snapshot,
    /// der nach einem Rename nie aktualisiert wird — `displayName != createdSource.displayName` würde
    /// bei mehrfachem Retry mit wechselnden Namen den Rename fälschlich überspringen (DB alt, 5c/Pane
    /// neu); ein Rename auf denselben Wert ist idempotent. Import über `retry()` (dieselbe Quelle,
    /// nicht erneut `start(...)`); `retry()` setzt `isPresented` nicht selbst (sein Bestandsaufrufer
    /// läuft bei offenem Overlay), hier ist es zwischenzeitlich geschlossen → explizit wieder `true`
    /// (reine Konsumption der öffentlichen `var isPresented`, keine `ImportFlowController`-Änderung).
    private func resubmitAfterEdit(createdSource: SourceSnapshot, displayName: String, secret: Data) {
        guard createdSource.credentialRef != nil else {
            outcome = .failure(message: String(localized: "Zugangsdaten konnten nicht aktualisiert werden."))
            return
        }
        // B-906 PR A (Plan 9b): Überschreiben und Umbenennen sind eine neue Nutzeraktion;
        // der Trichter liest Referenz und Freigabe im Tor, kein `.system`. Nutzerentscheid 2026-08-21
        // (Blocker 1): tvOS setzt den synchronisierten Marker nie.
        isSubmitting = true
        let funnel = SourceWriteJobs.funnel(parental: parentalControl, container: modelContext.container)
        let edit = SourceEditRequest(id: createdSource.id, displayName: displayName, secret: secret)
        Task {
            defer { isSubmitting = false }
            switch await funnel.update(edit) {
            case .updated:
                awaitingImportOverlayDismiss = true
                importController.isPresented = true
                importController.retry()
            case .refused:
                outcome = .failure(message: ParentalSensitiveArea.lockedWriteMessage)
            case .sourceMissing:
                self.createdSource = nil
                outcome = .failure(message: SourceCreateResult.failureText)
            case .failed:
                outcome = .failure(message: SourceCreateResult.failureText)
            case .rollbackFailed:
                outcome = .failure(message: SourceCreateResult.rollbackFailureText)
            }
        }
    }

    /// „Als aktive Quelle verwenden" auf 5c: eine Nutzeraktion. Die Berechtigung entsteht beim Klick
    /// frisch, und `commitAfterImport` verlangt sie an der Schreibstelle.
    private func activateImportedSource(_ sourceID: UUID) {
        guard let authorization = parentalControl.authorization(for: .sourceManagement) else { return }
        sourceSwitchCoordinator.commitAfterImport(authorization: authorization, sourceID: sourceID)
    }

    /// „Erneut versuchen" auf 5d: ohne bereits angelegte Quelle (Anlegen selbst schlug fehl) ist das
    /// ein voller Neuversuch über denselben Pfad wie die CTA; mit bereits angelegter Quelle (nur der
    /// Import scheiterte) reicht ein reiner Retry über die bestehende `credentialRef`.
    private func retryFromResultScreen() {
        // `!createdSourceImported`: scheitert ein Neuversuch nach erfolgreicher Quelle, zeigt
        // `createdSource` noch auf die importierte → via `submit()` frisch anlegen.
        if let createdSource, !createdSourceImported {
            guard let resolution = resolveCreatePayload() else {
                outcome = .failure(message: String(localized: "Ungültige Server-URL."))
                return
            }
            switch SourceFormLogic.provisionalResubmitPlan(
                existingKind: createdSource.kind, resolution: resolution
            ) {
            case .updateInPlace(let secret):
                resubmitAfterEdit(
                    createdSource: createdSource, displayName: trimmedDisplayName, secret: secret
                )
            case .replaceAfterDelete:
                submit()
            }
        } else {
            submit()
        }
    }

    /// Übersetzt die Overlay-`phase` beim Schließen in ein Ergebnis — `nil` bedeutet „kein
    /// Ergebnis-Screen, sauber zurück ins Quellen-Pane" (Abbruch durch die Nutzerin). Der Aufrufer
    /// (`onChange` oben) ruft in diesem Fall `onFinish()`.
    private static func deriveOutcome(
        from phase: ImportFlowController.Phase, displayName: String, sourceID: UUID
    ) -> AddSourceOutcome? {
        switch phase {
        case .finished(let summary):
            return .success(sourceID: sourceID, displayName: displayName, summary: summary)
        case .failed(let message):
            return .failure(message: message)
        case .running:
            // Nutzer-Abbruch: `ImportProgressScreen`s „Abbrechen" → `cancel()` schließt das Overlay
            // (`isPresented = false`), lässt `phase` aber auf `.running`. Kein Fehler → `nil`.
            return nil
        case .queueSummary:
            // Unerreichbar (dieser Screen startet nur `start(source:)`, nie eine Warteschlange);
            // defensiv als sauberer Abschluss statt eines irreführenden 5d.
            return nil
        }
    }
}

// MARK: - Formular-Zeile

/// Fokus-Ziele der Formularfelder — Datei-Scope statt in `TVAddSourceFormScreen` verschachtelt,
/// damit `FormFieldCard` (eigener Typ in derselben Datei) den Typ direkt benennen kann (`private`
/// innerhalb des Screen-Structs wäre für ein GESCHWISTER-Struct nicht sichtbar).
/// `submit` (Task 6, additiv): Fokus-Ziel der CTA — `applyDraft(...)` schiebt den Fokus dorthin,
/// sobald ein per iPhone empfangener Entwurf die Felder befüllt hat (Handoff: „Fokus springt auf
/// die CTA").
private enum FormFocusField: Hashable { case name, primaryURL, epgOverride, username, password, submit }

/// Eine Feld-Zeile als eigene Pane-Karte (Handoff 3b/4b): Label darüber, Feld darunter mit
/// Platzhalter „Erforderlich" in Tertiärfarbe (`secondaryText` — es gibt keinen eigenen
/// Tertiär-Token, identische Begründung wie die Fußnote in `TVSettingsTMDBPane`) und Amber-Caret
/// (`.tint`) im fokussierten Zustand. `.focused(...)` sitzt direkt am `TextField`/`SecureField`
/// (statt am äußeren Karten-Container), damit Fokus-Vorgabe/-Auslesen eindeutig das tatsächlich
/// fokussierbare Element trifft.
private struct FormFieldCard: View {
    let label: LocalizedStringKey
    let placeholder: LocalizedStringKey
    @Binding var text: String
    var isSecure = false
    let colorScheme: ColorScheme
    var focusedField: FocusState<FormFocusField?>.Binding
    let focusValue: FormFocusField

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s12) {
            Text(label)
                .font(TextRole.lineTitle.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            fieldView
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .tint(DesignTokens.accent(for: colorScheme))
                .focused(focusedField, equals: focusValue)
                .accessibilityLabel(Text(label))
        }
        .padding(.horizontal, Spacing.s32)
        .padding(.vertical, Spacing.s24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.elevatedBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: Radius.tv.surface))
    }

    @ViewBuilder
    private var fieldView: some View {
        let prompt = Text(placeholder).foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        if isSecure {
            SecureField(label, text: $text, prompt: prompt)
        } else {
            TextField(label, text: $text, prompt: prompt)
                .autocorrectionDisabled()
        }
    }
}

// Task 6 (iPhone-Draft-Übertragung): `SourceFormDraftFields`, `applyDraft(...)`, `sourceKind(for:)`
// und `draftFields(from:)` leben in `TVAddSourceFormScreen+Draft.swift` (eigene Datei,
// file_length-Aufteilung wie im App-Bestand).
