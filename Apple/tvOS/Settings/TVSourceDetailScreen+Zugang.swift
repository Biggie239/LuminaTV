import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync
import IPTVPairing

/// ZUGANG-Anzeige (read-only), B-517-Übertragungsweg, Aktualisieren und Löschen für
/// `TVSourceDetailScreen` (5a, rechte Spalte) — ausgelagert aus `TVSourceDetailScreen.swift`
/// (file_length-Aufteilung, Muster `SourceEditView`/`SourceEditView+Actions.swift`), damit weder
/// Datei noch Struct-Body den SwiftLint-`type_body_length`/`file_length`-Cap sprengen. Reine
/// strukturelle Aufteilung, keine Verhaltensänderung. `rightColumn`, `loadZugang`, `delete` und
/// `deletionErrorBinding` sind non-`private` (SE-0169), weil `TVSourceDetailScreen.swift` sie in
/// `detail(for:)`s `.task`/`.alert`-Verdrahtung aufruft — alle übrigen Helfer bleiben `private`
/// (nur innerhalb DIESER Datei genutzt).
extension TVSourceDetailScreen {
    // MARK: - Rechte Spalte: ZUGANG + Aktualisieren + Löschen

    func rightColumn(for source: Source) -> some View {
        VStack(alignment: .leading, spacing: Self.columnSpacing) {
            HStack(spacing: Spacing.s16) {
                zugangCaption
                // B-892: Etikett „Testzugang" laut Anbieter, nur Xtream.
                if SubscriptionMetaLookup.showsTrial(kind: source.kind, metas: sourceMetadata) {
                    trialBadge
                }
            }
            zugangCard(for: source)
            if case .missingLocalSecret = zugang {
                credentialHintCard(for: source)
            } else if zugang != .loading, epgOriginStatus(for: source) == .customAddressMissingOnDevice {
                // Startzustand ist `.loading` mit
                // `hasLocalEPGOverride == false` — sitzt der Marker, liefert `resolve` sofort
                // `.customAddressMissingOnDevice`, bevor `loadZugang` weiß, ob das Gerät die
                // Übersteuerung lokal hat. Der `zugang != .loading`-Wächter schließt das aus; den
                // `.missingLocalSecret`-Fall fängt bereits der Zweig oberhalb ab, bevor dieser
                // `else if` überhaupt geprüft wird. Ohne den Wächter blinkte der Hinweis kurz auf
                // und verschwand wieder, sobald geladen war — dasselbe Falschbild, das auf iOS
                // bereits über `hasLoadedCredentialState` behoben ist
                // (`SourceEditView+Actions.swift`).
                Text(String(localized: String.LocalizationValue(EPGMissingOnDeviceHint.tvOS)))
                    .font(TextRole.meta.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(Text(String(localized: String.LocalizationValue(EPGMissingOnDeviceHint.tvOS))))
            } else if case .unavailable = zugang {
                // Fehler: rotes Zeichen, der Text bleibt neutral (Statusregel, E8 V5).
                TVStatusLabel(
                    text: Text("Zugangsdaten konnten nicht geladen werden."),
                    symbol: "exclamationmark.triangle", isError: true
                )
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
            refreshButton(for: source)
            deleteButton
        }
    }

    private var trialBadge: some View {
        Text(SubscriptionExpiryText.trialLabel)
            .font(TextRole.meta.font)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .padding(.horizontal, Spacing.s16)
            .padding(.vertical, Spacing.s8)
            .background(Capsule().fill(DesignTokens.chipFill(for: colorScheme)))
    }

    /// „Gültig bis" bzw. „Abgelaufen am" mit dem Datum laut Anbieter (B-892). Minütlich neu, damit
    /// der Wechsel auf „abgelaufen" ohne Neuaufbau erscheint.
    private func subscriptionRow(_ status: SubscriptionStatus) -> some View {
        TimelineView(.everyMinute) { context in
            if status.expiresAt <= context.date {
                zugangRow(
                    label: "Laut Anbieter abgelaufen am",
                    value: status.expiresAt.formatted(date: .long, time: .omitted)
                )
            } else {
                zugangRow(
                    label: "Laut Anbieter gültig bis",
                    value: status.lastValidMoment.formatted(date: .long, time: .omitted)
                )
            }
        }
    }

    private var zugangCaption: some View {
        Text("Zugang")
            .font(TextRole.small.font)
            .tracking(TextRole.smallTracking)
            .textCase(.uppercase)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
    }

    /// Read-only Zeilen (kein Button, keine Fokus-/Tap-Ziel-Semantik — die fehlende Interaktivität
    /// markiert sie bereits strukturell als „nur lesen", im Kontrast zu den tappbaren
    /// STARTSEITE-Zeilen links). Server/Benutzername (Xtream) bzw. Playlist-Host (M3U, Brief) —
    /// das Passwort wird NIE angezeigt.
    @ViewBuilder
    private func zugangCard(for source: Source) -> some View {
        VStack(spacing: 0) {
            switch zugang {
            case .loading:
                zugangRow(label: "Server", value: String(localized: "Wird geladen …"))
            case let .xtream(server, username):
                zugangRow(label: "Server", value: server)
                Divider().background(DesignTokens.separator(for: colorScheme))
                zugangRow(label: "Benutzername", value: username)
            case let .m3u(playlistHost):
                // `nil` → redigierter Platzhalter, nie der Rohstring (s. `loadZugang`/Enum-Doku).
                zugangRow(label: "Playlist-Host", value: playlistHost ?? String(localized: "Unbekannt"))
            case .missingLocalSecret, .unavailable:
                EmptyView()
            }
            if zugang != .loading {
                // Trenner nur, wenn oberhalb tatsächlich eine Zugangs-Zeile steht — im
                // `.missingLocalSecret`/`.unavailable`-Fall liefert der Switch `EmptyView`, dann
                // schwebte ein Strich am oberen Kartenrand (B-525).
                if zugang.hasAccessRow {
                    Divider().background(DesignTokens.separator(for: colorScheme))
                }
                zugangRow(label: "Zuletzt aktualisiert", value: lastRefreshedText)
                // B-892: Laufzeit laut Anbieter — nicht fokussierbar wie die übrigen Lesezeilen.
                if let subscription = SubscriptionMetaLookup.status(kind: source.kind, metas: sourceMetadata) {
                    Divider().background(DesignTokens.separator(for: colorScheme))
                    subscriptionRow(subscription)
                }
                if source.kind == .m3uURL {
                    Divider().background(DesignTokens.separator(for: colorScheme))
                    programmfuehrerRow(for: source)
                }
            }
        }
        .background(DesignTokens.elevatedBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: Radius.tv.surface))
        .clipShape(RoundedRectangle(cornerRadius: Radius.tv.surface))
    }

    /// B-733 PR 6: einzige tappbare Zeile in der sonst rein lesenden ZUGANG-Karte — führt auf die
    /// neue Programmführer-Unterseite (`TVSourceEPGScreen`), wo sich eine eigene XMLTV-Adresse AUF
    /// DER APPLE TV eintragen lässt (Nutzerentscheid 2026-08-22). Nur `zugang != .loading` erreicht
    /// diesen Aufruf (Bedingung im umgebenden `zugangCard`-Switch) — dieselbe „keine Aussage ohne
    /// Grundlage"-Wächter wie beim B-517-Hinweis oben.
    private func programmfuehrerRow(for source: Source) -> some View {
        let value = epgOriginStatusWord(for: source)
        let target = EPGSourceTVRules.legacyEntryDestination(
            epgSourcesOffered: epgSourcesOffered,
            hasLocalEPGOverride: hasLocalEPGOverride,
            hasMarker: source.epgOverrideSetAt != nil
        )
        return Button {
            switch target {
            case .oldPage:
                navigate(.sourceEPG(source.id))
            case .tvProgrammeArea:
                onOpenTVProgramme?()
            }
        } label: {
            HStack {
                Text("Programmführer")
                    .font(TextRole.lineTitle.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                Spacer(minLength: 12)
                Text(value)
                    .font(TextRole.body.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("›")
                    .font(TextRole.lineTitle.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, Spacing.s40)
            .padding(.vertical, Spacing.s24)
            .frame(maxWidth: .infinity)
        }
        .tvActionRowButtonStyle()
        .accessibilityLabel(Text("Programmführer"))
        .accessibilityValue(Text(value))
        .accessibilityHint(Text("Öffnet die Programmführer-Einstellungen dieser Quelle."))
    }

    private func zugangRow(label: LocalizedStringKey, value: String) -> some View {
        HStack {
            Text(label)
                .font(TextRole.lineTitle.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            Spacer(minLength: 12)
            Text(value)
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, Spacing.s40)
        .padding(.vertical, Spacing.s24)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    /// Identischer Aufbau zu `TVSettingsSourceCard.lastRefreshedText`, hier ohne den Satz-Präfix
    /// (der Zeilen-Titel „Zuletzt aktualisiert" links trägt ihn bereits).
    func epgOriginStatus(for source: Source) -> EPGOriginStatus {
        EPGOriginStatus.resolve(
            hasLocalOverride: hasLocalEPGOverride,
            overrideExpected: source.epgOverrideSetAt != nil,
            originRaw: SourceMetaSelection.selectMetaRow(for: .programme, among: sourceMetadata)?.epgOriginRaw
        )
    }

    func epgOriginStatusWord(for source: Source) -> String {
        String(localized: String.LocalizationValue(epgOriginStatus(for: source).statusWord))
    }

    private var lastRefreshedText: String {
        guard let lastRefreshedAt else {
            let hasLocalChannels = liveCount + vodCount + seriesCount > 0
            return hasLocalChannels
                ? String(localized: "unbekannt")
                : String(localized: "Noch nie aktualisiert")
        }
        return lastRefreshedAt.formatted(.relative(presentation: .named))
    }

    /// B-517-Fall (Brief): kein lokales Secret auf diesem Apple TV — neutraler Hinweis (identischer
    /// Wortlaut zu `SourceEditView`s tvOS-Zweig) + Übertragungsweg über die Task-6-Karte. Ein
    /// erfolgreicher Empfang schreibt das Secret unter der BESTEHENDEN `credentialRef` fest
    /// (`AddSourceService.updateSecret`, keine neue Ref) und lädt die ZUGANG-Anzeige neu. Schlägt
    /// das Schreiben fehl, wirft `receiveCredential` — die Karte zeigt dann
    /// selbst den Fehler statt fälschlich „Übertragen", der B-517-Hinweis bleibt unverändert stehen.
    private func credentialHintCard(for source: Source) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s16) {
            Label {
                Text("Zugangsdaten auf diesem Apple TV eingeben")
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            } icon: {
                Image(systemName: "key")
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
            .font(TextRole.lineTitle.font)
            TVPairingEntryCard(mode: .sourceKind(source.kind)) { payload in
                try await receiveCredential(payload, for: source)
            }
        }
    }

    /// `throws` statt stillem „Best effort" — vorher zeigte die Karte bei
    /// einem Keychain-Schreibfehler trotzdem unbedingt „Übertragen" (stiller Erfolgs-Fehlschluss).
    /// Nur bei tatsächlichem Erfolg (Secret geschrieben) wird die ZUGANG-Anzeige neu geladen; bei
    /// Fehler wirft diese Funktion eine `PairingApplyFailure` mit sanitierter Meldung, die
    /// `TVPairingEntryCard` als Fehler-Endzustand zeigt. Nach Erfolg zusätzlich `credentialRevision`
    /// erhöht (B-525 Task 7): geht der Nutzer danach OHNE Import zurück ins Quellen-Pane,
    /// frischt die dortige Karte ihren gecachten „Zugangsdaten eingeben"-Hinweis darüber auf.
    private func receiveCredential(_ payload: PairingDraftPayload, for source: Source) async throws {
        guard source.credentialRef != nil else { return }
        do {
            // B-765 / B-905 PR 8 (AT-1): Zieltypisierte Prüfung aus `source.kind` und
            // AT-1-Bereinigung VOR dem Trichter.
            let secretToStore = try PairingSecretValidation.preparedExistingSourceSecret(
                payload, sourceKind: source.kind, epgSourcesOffered: epgSourcesOffered
            )
            // B-906 PR A (Q8, Plan 9b): Das Secret schreibt allein der Trichter (Freigabe und Referenz im
            // Tor); war die Sitzung gesperrt oder die Quelle weg, bleibt alles unverändert.
            let funnel = SourceWriteJobs.funnel(parental: parentalControl, container: modelContext.container)
            switch await funnel.update(.init(id: source.id, displayName: nil, secret: secretToStore)) {
            case .updated: break
            case .refused: throw PairingApplyFailure(message: ParentalSensitiveArea.lockedWriteMessage)
            case .sourceMissing, .failed: throw PairingApplyFailure(message: SourceCreateResult.failureText)
            case .rollbackFailed: throw PairingApplyFailure(message: SourceCreateResult.rollbackFailureText)
            }
        } catch let failure as PairingApplyFailure {
            throw failure
        } catch {
            throw PairingApplyFailure(message: SourceFormLogic.errorDescription(for: error))
        }
        await loadZugang(for: source)
        credentialRevision += 1
    }

    /// Aufgerufen aus `TVSourceDetailScreen.detail(for:)`s `.task(id: source.id)` — deshalb non-
    /// `private` (SE-0169, s. Datei-Doku).
    func loadZugang(for source: Source) async {
        guard let credentialRef = source.credentialRef else {
            zugang = .unavailable
            hasLocalEPGOverride = false
            return
        }
        let service = AddSourceService(
            repository: SourceRepository.make(modelContainer: modelContext.container),
            store: SourceCredentialStore.live()
        )
        do {
            let secret = try service.loadSecret(credentialRef: credentialRef)
            switch source.kind {
            case .m3uURL:
                // Brief: „M3U: Playlist-Host statt Server" — NUR der Host, NIE die rohe Secret-
                // Zeile. Panel-Playlists wie `…/get.php?username=…&password=…` tragen das
                // Klartext-Passwort in der Query; `URL.host`/`URLComponents.host` liefern dagegen
                // IMMER nur den Host-Anteil (nie Userinfo/Query), sind also unkritisch. Der
                // schreibende Validator (`SourceFormLogic.isValidHTTPURL`) nutzt den lenienteren
                // `URL(string:)` — deshalb hier als Zweitparser, falls der strikte
                // `URLComponents`-Parse für eine trotzdem validierte URL ausfällt. Fällt AUCH der
                // aus, bleibt bewusst KEIN Rohstring-Fallback (sonst würde das
                // Secret im Klartext sichtbar) → `nil` → redigierter Platzhalter im View.
                let payload = try? ProviderAccess.m3uPayload(secret: secret)
                let urlString = payload?.playlistURL ?? ""
                let host = URLComponents(string: urlString)?.host ?? URL(string: urlString)?.host
                hasLocalEPGOverride = payload?.epgOverrideURL?.isEmpty == false
                zugang = .m3u(playlistHost: host)
            case .xtream:
                hasLocalEPGOverride = false
                guard let payload = try? XtreamCredentialPayload.decoded(from: secret) else {
                    zugang = .unavailable
                    return
                }
                let scheme = payload.https ? "https" : "http"
                zugang = .xtream(server: "\(scheme)://\(payload.host):\(payload.port)", username: payload.username)
            case .stalker:
                hasLocalEPGOverride = false
                zugang = .unavailable // Unerreichbar — kein Formular bietet `.stalker` an.
            }
        } catch {
            // B-517: auf tvOS ist ein fehlendes lokales Secret (`.notFound`) der ERWARTETE
            // Normalfall (Apple TV kann per iCloud-Keychain gesyncte Secrets nie empfangen,
            // Apple-Grenze) — kein Fehler. Identische Unterscheidung zu `SourceEditView`s
            // tvOS-Zweig (dort zusätzlich hinter `#if os(tvOS)`, hier unnötig — diese Datei ist
            // ohnehin nur der tvOS-Build).
            if case KeychainCredentialStoreError.notFound = error {
                hasLocalEPGOverride = false
                zugang = .missingLocalSecret
                return
            }
            hasLocalEPGOverride = false
            zugang = .unavailable
        }
    }

    private func refreshButton(for source: Source) -> some View {
        Button {
            importController.start(source: SourceSnapshot(copying: source), container: modelContext.container)
        } label: {
            TVActionRowLabel(title: "Aktualisieren", symbol: "arrow.clockwise")
        }
        .tvActionRowButtonStyle()
        .padding(.top, Spacing.s8)
        .accessibilityHint(Text("Lädt Kanäle und Kategorien dieser Quelle neu."))
    }

    /// Handoff: „Quelle löschen (rot, zentriert, mit Abstand abgesetzt)". Nie vorfokussiert (Handoff
    /// „Interaktionen": destruktive Aktionen nie vorfokussiert), immer hinter dem Bestätigungs-Alert.
    private var deleteButton: some View {
        Button(role: .destructive) {
            isPresentingDeleteConfirmation = true
        } label: {
            TVActionRowLabel(title: "Quelle löschen", symbol: "trash", role: .destructive)
        }
        .tvActionRowButtonStyle()
        .padding(.top, Spacing.s32)
    }

    /// Identische Lösch-Sequenz zu `TVSettingsSourcesPane.deleteSource` — derselbe
    /// Schreibtrichter (`SourceMutationFunnel.delete`). Erfolg poppt direkt zurück ins Quellen-Pane. Aufgerufen aus
    /// dem Bestätigungs-Alert in `TVSourceDetailScreen.detail(for:)` — deshalb non-`private`.
    func delete(_ source: Source) {
        let id = source.id
        let credentialRef = source.credentialRef
        let funnel = SourceWriteJobs.funnel(parental: parentalControl, container: modelContext.container)
        Task {
            switch await funnel.delete(sourceID: id, credentialHint: credentialRef) {
            case .removed, .alreadyMissing:
                dismiss()
            case .refused, .failed:
                deletionErrorMessage = String(localized: "Die Quelle konnte nicht gelöscht werden. Bitte versuche es erneut.")
            }
        }
    }

    /// Für den zweiten Alert in `TVSourceDetailScreen.detail(for:)` — deshalb non-`private`.
    var deletionErrorBinding: Binding<Bool> {
        Binding(get: { deletionErrorMessage != nil }, set: { if !$0 { deletionErrorMessage = nil } })
    }
}

/// ZUGANG-Anzeigezustand (read-only) — getrennt vom `Data`-Secret: dieser Typ hält NIE das
/// Passwort, nur die unkritischen, anzeigbaren Felder. Non-`private`: `TVSourceDetailScreen`s
/// `@State var zugang` (andere Datei) referenziert den Typ.
enum ZugangDisplay: Equatable {
    case loading
    case xtream(server: String, username: String)
    /// `playlistHost == nil`: kein Host aus der Secret-Zeile ableitbar — der View zeigt dann einen
    /// redigierten Platzhalter, NIE den Rohstring (B-525).
    case m3u(playlistHost: String?)
    /// B-517: kein lokales Secret auf diesem Apple TV (erwarteter Normalfall, kein Fehler).
    case missingLocalSecret
    /// Verwaiste/fehlerhafte Ref oder Decode-Fehler — echter Fehlerfall.
    case unavailable

    /// True, wenn oberhalb der „Zuletzt aktualisiert"-Zeile eine echte Zugangs-Zeile gerendert wird
    /// (Xtream Server/Benutzername oder M3U Playlist-Host). Steuert den Trenner: im
    /// `.missingLocalSecret`/`.unavailable`-Fall liefert der Switch `EmptyView`, dann darf kein
    /// freischwebender Divider gezeichnet werden.
    var hasAccessRow: Bool {
        switch self {
        case .xtream, .m3u: true
        case .loading, .missingLocalSecret, .unavailable: false
        }
    }
}
