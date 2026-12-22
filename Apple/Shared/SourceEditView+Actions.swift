import SwiftUI
import SwiftData
import IPTVModels
import IPTVSync

/// Validierung, Verbindungstest-Auslösung, Edit-Prefill und Speichern-Logik für `SourceEditView` —
/// ausgelagert aus `SourceEditView.swift`, damit weder Datei noch Struct-Body zu groß werden
/// (T-006). Rein strukturelle Aufteilung, keine Verhaltensänderung.
extension SourceEditView {
    /// Setzt das Testergebnis zurück UND rotiert die Lauf-Kennung — noch laufende alte Tests
    /// erkennen daran, dass ihr Ergebnis nicht mehr gilt.
    func invalidateTestResult() {
        testState = .idle
        testRunID = UUID()
    }

    func testConnection() {
        guard isFormValid, let resolution = persistResolution() else {
            testState = .done(.invalidInput)
            return
        }
        let runID = UUID()
        testRunID = runID
        testState = .testing
        let currentKind = resolution.kind
        let secret = resolution.secret
        Task {
            let outcome = await ConnectionTester(transport: .live).test(kind: currentKind, secret: secret)
            if testRunID == runID {
                testState = .done(outcome)
            }
        }
    }

    // B-525 Task 5: Validierung/Gating an `SourceFormLogic` ausgelagert (geteilt mit dem neuen
    // tvOS-Add-Source-Flow, `Apple/Shared/SourceFormLogic.swift`) — reine Delegation, Verhalten
    // unverändert (byte-identisches Ergebnis zu vorher, s. dortige Doku).
    var isFormValid: Bool {
        SourceFormLogic.isFormValid(
            kind: kind, displayName: displayName, playlistURL: playlistURL,
            serverURL: serverURL, username: username, password: password,
            epgOverrideURL: epgOverrideURL
        )
    }

    func isValidHTTPURL(_ raw: String) -> Bool {
        SourceFormLogic.isValidHTTPURL(raw)
    }

    #if os(tvOS)
    /// B-520: lädt den Zugangsdaten-Zustand neu, sobald der tvOS-Übertragungs-Screen
    /// (`CredentialPairingReceiveView`) sich schließt — egal ob durch Erfolg, Ablehnung, Timeout oder
    /// Zurück-Navigation. `.task { await prefillIfNeeded() }` auf diesem Formular läuft nur beim
    /// ERSTEN Erscheinen: SwiftUI entfernt `SourceEditView` beim Pushen des Empfangs-Screens NICHT
    /// aus der Hierarchie, sondern hält es nur „gedeckt" im `NavigationStack` — der `.task` bleibt
    /// deshalb über die gesamte Übertragung hinweg derselbe, unveränderte Task und startet beim
    /// Zurücknavigieren nicht neu. Ohne diesen expliziten Trigger blieb der „Zugangsdaten
    /// eingeben"-Hinweis + Übertragungs-Link nach erfolgreichem Empfang sichtbar, obwohl das Secret
    /// jetzt lokal vorhanden ist. Der Aufruf ist ein einzelner, gezielter Reload beim Schließen des
    /// Empfangs-Screens — kein zusätzlicher Load bei der normalen Erst-Anzeige, also kein Flackern
    /// und kein doppelter Load.
    ///
    /// B-520: lädt NUR den Zugangsdaten-Zustand über `loadCredentialState(for:)` —
    /// NICHT mehr das ganze Formular via `prefillIfNeeded()`. Sonst würden ungespeicherte
    /// Bearbeitungen an `kind`/`displayName`, die die Nutzerin VOR dem Öffnen des Übertragungs-
    /// Screens gemacht hat, beim Zurückkehren aus dem Original-Snapshot überschrieben.
    func reloadCredentialStateAfterPairing() {
        guard case .edit(let snapshot) = mode else { return }
        Task { await loadCredentialState(for: snapshot) }
    }
    #endif

    /// Lädt Anzeigename/Zugangsdaten der zu bearbeitenden Quelle vor. No-op im Add-Modus. Beim
    /// ERSTEN Erscheinen ist das Formular frisch — `kind`/`displayName` aus dem Snapshot zu setzen
    /// ist hier korrekt (anders als beim tvOS-Pairing-Reload, s. `reloadCredentialStateAfterPairing`).
    func prefillIfNeeded() async {
        guard case .edit(let snapshot) = mode else { return }
        kind = snapshot.kind
        displayName = snapshot.displayName
        await loadCredentialState(for: snapshot)
    }

    /// Trennt Anlegen von Bearbeiten fuer die Herkunftszeile. Beim Anlegen
    /// existiert die Quelle noch nicht — es gibt weder Marker noch gespeicherte Herkunft, und die
    /// Zeile koennte nur „Kein Programm verfuegbar" behaupten, was nach dem ersten Import in aller
    /// Regel falsch ist.
    var isEditingExistingSource: Bool {
        if case .edit = mode { return true }
        return false
    }

    var epgOriginStatus: EPGOriginStatus {
        let hasOverride: Bool
        let expected: Bool
        if case .edit(let snapshot) = mode {
            // B-733 PR 5: VOR dem Laden ist `epgOverrideURL` noch leer, während der
            // Marker aus dem eingefrorenen Snapshot oft schon gesetzt ist — ein Status auf dieser
            // Mischgrundlage behauptete kurzzeitig fälschlich `.customAddressMissingOnDevice` und
            // kippte nach dem Keychain-Load auf „Eigene Adresse". Dieselbe Falschaussage entstand,
            // wenn jemand das Feld leerte, ohne zu speichern: `hasOverride` folgte sofort dem
            // Tippen, `expected` blieb der alte Marker-Snapshot. Grundlage ist deshalb jetzt die
            // GELADENE Nutzlast (`loadedHasLocalOverride`, gesetzt in `loadCredentialState(for:)`),
            // nicht der rohe Feldinhalt — und solange nicht geladen wurde, `.unavailable` statt
            // einer geratenen Aussage (identisches Warten wie tvOS' `zugang != .loading`).
            guard hasLoadedCredentialState else { return .unavailable }
            hasOverride = loadedHasLocalOverride
            expected = snapshot.epgOverrideSetAt != nil
        } else {
            // Add-Modus: keine Keychain zu laden, der Status folgt bewusst weiter live der Eingabe.
            hasOverride = !epgOverrideURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            expected = false
        }
        return EPGOriginStatus.resolve(
            hasLocalOverride: hasOverride,
            overrideExpected: expected,
            // LIVE über `sourceMetadata` (die `@Query` an `SourceEditView`, Punkt 7) statt eines
            // beim Öffnen eingefrorenen Werts. Die Auswahl der Zeile passiert seit B-742 in
            // Swift statt per `#Predicate` — Begründung an der `@Query`.
            originRaw: currentProgrammeMetadata?.epgOriginRaw
        )
    }

    /// Lädt NUR den Zugangsdaten-Zustand (Secret → Hinweis + Formular-Zugangsfelder) für den Edit-
    /// Snapshot; rührt `kind`/`displayName` bewusst NICHT an. Gemeinsam genutzt von `prefillIfNeeded`
    /// (Erst-Anzeige) und dem tvOS-Pairing-Reload (`reloadCredentialStateAfterPairing`), damit
    /// Letzterer ungespeicherte Namens-/Typ-Änderungen nicht verwirft.
    private func loadCredentialState(for snapshot: SourceSnapshot) async {
        // Läuft auf JEDEM Ausgang (Erfolg, jeder `catch`-Zweig, auch der frühe Guard unten) —
        // `epgOriginStatus` wartet auf dieses Flag, bevor es der geladenen Nutzlast vertraut.
        defer { hasLoadedCredentialState = true }
        loadedHasLocalOverride = false
        guard let credentialRef = snapshot.credentialRef else { return }

        do {
            let service = AddSourceService(
                repository: SourceRepository.make(modelContainer: modelContext.container),
                store: SourceCredentialStore.live()
            )
            let secret = try service.loadSecret(credentialRef: credentialRef)
            // B-520: ein erfolgreicher Load bedeutet, dass jetzt ein lokales Secret
            // existiert — ein evtl. von einem früheren Aufruf gesetzter tvOS-Hinweis („Zugangsdaten
            // eingeben" + Übertragungs-Link, siehe Catch-Zweig unten) ist damit veraltet und muss
            // verschwinden. Vorher blieb `credentialHintMessage` auch nach erfolgreichem Empfang über
            // `CredentialPairingReceiveView` gesetzt, weil dieser Erfolgspfad ihn nie zurücksetzte.
            credentialHintMessage = nil
            originalSecretData = secret
            switch snapshot.kind {
            case .m3uURL:
                // B-733: Die vorgefundene Uebersteuerung wandert ins Formularfeld, damit sie
                // sichtbar ist UND beim Speichern erhalten bleibt (PR 1, Arbeitsliste Punkt 1 —
                // ohne das ersetzte ein Save die v2-Nutzlast still durch v1-Bytes).
                if let payload = try? ProviderAccess.m3uPayload(secret: secret) {
                    playlistURL = payload.playlistURL
                    // B-905 PR 6d: Offen gibt es das Altfeld nicht; die Altadresse bleibt dann außerhalb
                    // des Formulars und fließt nie in einen Auftrag zurück.
                    epgOverrideURL = SourceFormLogic.loadsLegacyEPGAddressIntoForm(epgSourcesOffered: epgSourcesOffered)
                        ? (payload.epgOverrideURL ?? "") : ""
                    loadedHasLocalOverride = payload.epgOverrideURL?.isEmpty == false
                } else {
                    // Scheitert die strukturierte Aufloesung (etwa
                    // eine kaputte v1-Adresse ohne Schema), war die gespeicherte Zeile frueher
                    // trotzdem im Feld sichtbar und damit reparierbar. Der Rohstring kommt deshalb
                    // weiter ins Playlist-Feld zurueck — ausser er ist erkennbar JSON (beginnt nach
                    // dem Trimmen mit `{`), das darf nie im Playlist-Feld landen.
                    let raw = String(data: secret, encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    playlistURL = (raw?.hasPrefix("{") == true) ? "" : (raw ?? "")
                    epgOverrideURL = ""
                }
            case .xtream:
                if let payload = try? XtreamCredentialPayload.decoded(from: secret) {
                    let scheme = payload.https ? "https" : "http"
                    serverURL = "\(scheme)://\(payload.host):\(payload.port)"
                    username = payload.username
                    password = payload.password
                }
            case .stalker:
                break
            }
        } catch {
            // B-517: auf tvOS ist ein fehlendes lokales Secret (`.notFound`) der ERWARTETE Normalfall
            // — Apple TV kann per iCloud-Keychain gesyncte Secrets grundsätzlich nie empfangen
            // (Apple-Grenze, B-517), das ist kein
            // Fehler. Ein neutraler Hinweis statt der roten Fehlermeldung; echte Fehler (verwaiste Ref
            // auf iOS/iPadOS, Decode-/Save-Fehler auf jeder Plattform) bleiben unverändert rot.
            #if os(tvOS)
            if case KeychainCredentialStoreError.notFound = error {
                credentialHintMessage = String(localized: "Zugangsdaten auf diesem Apple TV eingeben.")
                return
            }
            #endif
            // B-301-Wartefall (Keychain-Sync noch nicht angekommen, iOS/iPadOS) oder verwaiste Ref —
            // kein roher Fehler in der Anzeige (ADR 0002), Formularfelder bleiben leer, Nutzer kann
            // neu eingeben.
            errorMessage = String(localized: "Zugangsdaten konnten nicht geladen werden — bitte erneut eingeben.")
        }
    }

    /// Arbeitsliste PR 4, Punkt 5/T6: die XMLTV-Speicherprüfung hängt seit diesem Fix NICHT mehr
    /// am Speichern (`epgProbeOutcome` lief hier bisher als unstrukturierter `Task` nebenher, der
    /// im Anlegen-Fall meist erst ankam, nachdem `dismiss()` das Formular schon geschlossen hatte)
    /// — sie hängt jetzt an der EINGABE selbst, über `.task(id: epgOverrideURL)` am Formular
    /// (`SourceEditView.body`). Dieser Funktion bleibt dadurch nur noch die eigentliche
    /// Speicherung; sie liest `epgProbeOutcome` nicht und wartet nie darauf — Produktregel 5/T6
    /// bleiben damit strukturell erfüllt, nicht nur zufällig durch Timing.
    func save() {
        errorMessage = nil
        guard isFormValid else { return }
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let resolution = persistResolution() else {
            errorMessage = String(localized: "Ungültige Server-URL.")
            return
        }

        switch mode {
        case .add:
            saveNewSource(displayName: trimmedName, kind: resolution.kind, secret: resolution.secret)
        case .edit(let snapshot):
            saveEditedSource(snapshot, displayName: trimmedName, secret: resolution.secret)
        }
    }

    /// Anlegen: stille Xtream-Hebung aus `get.php` (B-805). Bearbeiten: Typ bleibt unveränderlich.
    func persistResolution() -> SourceFormLogic.CreateResolution? {
        switch mode {
        case .add:
            return SourceFormLogic.resolveForCreate(
                kind: kind, playlistURL: playlistURL, serverURL: serverURL,
                username: username, password: password, epgOverrideURL: epgOverrideURL
            )
        case .edit:
            guard let secret = encodeSecret() else { return nil }
            return SourceFormLogic.CreateResolution(kind: kind, secret: secret)
        }
    }

    func saveNewSource(displayName: String, kind: SourceKind, secret: Data) {
        isSaving = true
        let container = modelContext.container
        let funnel = SourceWriteJobs.funnel(parental: parentalControl, container: container)
        // Zum Marker (B-733): `epgOverrideExpected` kommt aus den ECHTEN Secret-Bytes; offen setzt das
        // Anlegen nie einen Marker (B-905 PR 6d, `SourceFormLogic.createDraft`).
        let draft = SourceFormLogic.createDraft(
            kind: kind, displayName: displayName, secret: secret, epgSourcesOffered: epgSourcesOffered
        )
        Task {
            defer { isSaving = false }
            // B-906 PR A (Plan 9b): Zeile, Secret und Marker schreibt allein der Trichter (atomar,
            // Freigabe im Tor, Rollback bei Fehler). Import und Schließen folgen nach Erfolg.
            switch await funnel.create(draft) {
            case .created(let snapshot):
                // Der frische, autoritative Snapshot kommt aus dem Trichter.
                importController.start(source: snapshot, container: container)
                dismiss()
            case .refused:
                errorMessage = ParentalSensitiveArea.lockedWriteMessage
            case .failed:
                errorMessage = SourceCreateResult.failureText
            case .failedSecretLeftBehind:
                errorMessage = SourceCreateResult.rollbackFailureText
            }
        }
    }

    func saveEditedSource(_ snapshot: SourceSnapshot, displayName: String, secret: Data) {
        isSaving = true
        let funnel = SourceWriteJobs.funnel(parental: parentalControl, container: modelContext.container)
        // B-905 PR 6d: Den Auftrag bildet `SourceFormLogic.editRequest` — geschlossen wie bisher, offen
        // ohne Altfeld (Nutzlast nur bei geänderter Playlist-Adresse, Altadresse frisch im Tor, Marker nie).
        let request = SourceFormLogic.editRequest(
            id: snapshot.id, displayName: displayName, kind: snapshot.kind, secret: secret,
            loadedSecret: originalSecretData, epgSourcesOffered: epgSourcesOffered
        )
        Task {
            defer { isSaving = false }
            // B-906 PR A (Plan 9b): Secret zuerst, dann Zeile; scheitert die Zeile, stellt der Trichter
            // das alte Secret wieder her.
            let result = await funnel.update(request)
            if case .updated = result {
                savedSourceID = snapshot.id
                isOfferingRefresh = true
            } else {
                // Feste Meldungen je Ausgang (B-905 PR 6d, M-09/M-10): gesperrt, nicht lesbar oder
                // fehlgeschlagen, Rücknahme fehlgeschlagen — nie ein roher Fehler.
                errorMessage = result.failureMessage
            }
        }
    }

    /// „Aktualisieren" im Refresh-Dialog: lädt den frischen Snapshot (Anzeigename/Secret können sich
    /// gerade geändert haben) und übergibt ihn an den Import-Flow, dann schließt die View.
    func startRefreshAndDismiss() {
        guard let savedSourceID else {
            dismiss()
            return
        }
        Task {
            let repository = SourceRepository.make(modelContainer: modelContext.container)
            if let snapshot = try? await repository.source(id: savedSourceID) {
                importController.start(source: snapshot, container: modelContext.container)
            }
            dismiss()
        }
    }

    /// Kodiert das Secret je Quelltyp — Delegation an `SourceFormLogic` (B-525 Task 5, s.o.).
    /// `epgOverrideURL` traegt seit B-733 PR 4 das echte Formularfeld; beim Bearbeiten ist es aus
    /// der vorhandenen Nutzlast vorbefuellt, damit ein Save eine gesetzte Uebersteuerung nicht
    /// still durch v1-Bytes ersetzt (Arbeitsliste PR 1, Punkt 1).
    func encodeSecret() -> Data? {
        SourceFormLogic.encodeSecret(
            kind: kind, playlistURL: playlistURL, serverURL: serverURL,
            username: username, password: password, epgOverrideURL: epgOverrideURL
        )
    }

    func errorDescription(for error: Error) -> String {
        SourceFormLogic.errorDescription(for: error)
    }
}
