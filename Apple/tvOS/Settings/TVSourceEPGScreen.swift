import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// Programmführer-Unterseite (B-733 PR 6): Push aus der
/// „Programmführer"-Zeile in `TVSourceDetailScreen+Zugang.swift` (nur `kind == .m3uURL`). Der
/// bislang einzige Ort, an dem sich eine eigene XMLTV-Adresse AUF DER APPLE TV selbst eintragen
/// lässt (Nutzerentscheid 2026-08-22) — die Detailseite selbst bleibt reine Übersicht, der
/// Fokusweg der ZUGANG-Karte bleibt flach.
///
/// **Speicherpfad** (Nutzerentscheid 2026-08-21, Blocker 1 — identisch zur Begründung in
/// `TVAddSourceFormScreen`s „Gilt nur für dieses Apple TV"-Hinweis): Secret über die BESTEHENDE
/// `credentialRef` laden, mit `ProviderAccess.m3uPayload` dekodieren, neue Bytes über
/// `M3UCredentialPayload.secretData(playlistURL:epgOverrideURL:)` bauen (Playlist-Adresse bleibt
/// dabei unverändert — nur die Übersteuerung ändert sich), mit `AddSourceService.updateSecret`
/// unter DERSELBEN `credentialRef` schreiben. Kein zweiter Speicherort.
///
/// **Kein Marker:** Diese Seite ruft NIE `SourceRepository.updateDetails` — das würde den
/// synchronisierten `epgOverrideSetAt`-Marker setzen bzw. löschen. Die Apple TV kann Secrets nie
/// über iCloud Keychain synchronisieren (B-517, Architekturregel 4); eine hier eingetragene
/// Adresse ist deshalb bewusst gerätelokal, genau wie das Secret selbst. Ein erfolgreiches
/// Schreiben erhöht stattdessen `sourceCredentialRevision` (dieselbe `AppStorage`-Fläche wie
/// `TVSourceDetailScreen+Zugang.receiveCredential`) — das lässt die Detailseite ihre ZUGANG-
/// Anzeige beim Zurücknavigieren frisch laden, statt einen veralteten Status stehen zu lassen.
///
/// **Keine Aussage ohne Grundlage:** Solange der Zugang lädt, zeigt diese Seite weder Feld noch
/// Statuszeile — dasselbe Warten wie `zugang != .loading` auf der Detailseite bzw.
/// `hasLoadedCredentialState` auf iOS (`SourceEditView+Actions.swift`).
struct TVSourceEPGScreen: View {
    let sourceID: UUID
    /// B-905 PR 7c (E-08, AT-1): Bei offenem Schalter darf hier keine neue lokale Altadresse angelegt werden.
    var epgSourcesOffered: Bool = EPGSourcesReleaseGate.isOfferedInThisBuild

    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(ParentalControlModel.self) private var parentalControl
    @Query(sort: [SortDescriptor(\Source.createdAt)]) private var sources: [Source]
    @Query private var sourceMetadata: [CachedSourceMeta]
    @AppStorage("sourceCredentialRevision") private var credentialRevision = 0

    @State private var loadState = FieldLoadState.loading
    @State private var loadedHasLocalOverride = false
    @State private var epgOverrideURL = ""
    @State private var isSaving = false
    @State private var saveErrorMessage: String?

    @FocusState private var isFieldFocused: Bool

    /// Lesebreite der Eingabespalte.
    private static let columnMaxWidth: CGFloat = 720 // raster-ausnahme: Lesebreite, kein Abstand

    init(sourceID: UUID, epgSourcesOffered: Bool = EPGSourcesReleaseGate.isOfferedInThisBuild) {
        self.sourceID = sourceID
        self.epgSourcesOffered = epgSourcesOffered
        _sourceMetadata = Query(
            filter: #Predicate<CachedSourceMeta> { $0.sourceID == sourceID },
            sort: [SortDescriptor(\CachedSourceMeta.lastRefreshedAt, order: .reverse)]
        )
    }

    private var source: Source? { sources.first(where: { $0.id == sourceID }) }

    private enum FieldLoadState: Equatable {
        case loading
        case ready
        /// B-517 (erwarteter Normalfall): kein lokales Secret auf diesem Apple TV.
        case missingLocalSecret
        /// Verwaiste/fehlerhafte Ref oder Decode-Fehler — echter Fehlerfall.
        case unavailable
    }

    private var isValid: Bool {
        let trimmed = epgOverrideURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || SourceFormLogic.isValidHTTPURL(trimmed)
    }

    private var epgOriginStatus: EPGOriginStatus? {
        guard loadState == .ready, let source else { return nil }
        return EPGOriginStatus.resolve(
            hasLocalOverride: loadedHasLocalOverride,
            overrideExpected: source.epgOverrideSetAt != nil,
            originRaw: SourceMetaSelection.selectMetaRow(for: .programme, among: sourceMetadata)?.epgOriginRaw
        )
    }

    /// EINE Quelle fuer den sichtbaren Satz und den VoiceOver-Hinweis am
    /// Speichern-Knopf. Als reiner Sekundaertext war der Satz ueberspringbar — auf tvOS landet
    /// VoiceOver auf Feld und Knopf, die Fusszeile dazwischen nicht zwingend.
    static let emptyingKeepsAutomaticOffHint = "Die Automatik kommt erst zurück, wenn die Adresse auch auf dem iPhone entfernt wird. Bis dahin bleibt der Programmführer auf diesem Gerät auf seinem aktuellen Stand." // swiftlint:disable:this line_length

    /// Nutzerentscheid 2026-08-22 (Weg 2): Speichern bleibt erlaubt, der
    /// Marker wird NICHT angefasst und `M3UEPGAddressResolution` wird NICHT geändert — die Seite
    /// sagt stattdessen VORHER, was Leeren in genau diesem Fall bedeutet. Sichtbar nur, wenn ein
    /// ANDERES Gerät (iPhone/iPad) die Übersteuerung gesetzt hat UND das Feld hier leer ist bzw.
    /// gerade geleert wird — sonst wäre der Hinweis irreführend (z. B. bei einer lokal
    /// eingetragenen Adresse, die gar nicht den Marker-Fall betrifft).
    private func showsEmptyingKeepsAutomaticOffHint(for source: Source) -> Bool {
        source.epgOverrideSetAt != nil
            && epgOverrideURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Group {
            if let source {
                content(for: source)
            } else {
                Color.clear
            }
        }
        // Verteidigungslinie wie `TVSourceDetailScreen` — die Quelle könnte anderweitig
        // verschwinden (z. B. CloudKit-Löschung von einem anderen Gerät), während diese
        // Unterseite offen ist.
        .task { if source == nil { dismiss() } }
        .onChange(of: sources.map(\.id)) { _, ids in
            if !ids.contains(sourceID) { dismiss() }
        }
    }

    @ViewBuilder
    private func content(for source: Source) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s32) {
                header
                switch loadState {
                case .loading:
                    ProgressView("Wird geladen …")
                        .tint(DesignTokens.primaryText(for: colorScheme))
                case .ready:
                    // Der Anker sitzt HIER und nicht am Container. Beim Pushen
                    // ist `loadState == .loading`, das Textfeld existiert also noch gar nicht — ein
                    // `defaultFocus` am Container lief deshalb ins Leere, und nach dem Laden konnte
                    // der Fokus doch auf „Speichern" fallen. Genau das sollte der vorige Anlauf
                    // verhindern.
                    fieldColumn(for: source)
                        .defaultFocus($isFieldFocused, true)
                case .missingLocalSecret:
                    missingSecretCard
                case .unavailable:
                    // Fehler: rotes Zeichen, der Text bleibt neutral (Statusregel, E8 V5).
                    TVStatusLabel(
                        text: Text("Zugangsdaten konnten nicht geladen werden."), symbol: "exclamationmark.triangle", isError: true
                    )
                    .font(TextRole.body.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                }
            }
            .padding(.horizontal, Spacing.s80)
            .padding(.vertical, Spacing.s48)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .leinwandScreenBackground(colorScheme)
        .task(id: source.id) { await load(for: source) }
        .alert("Speichern fehlgeschlagen", isPresented: saveErrorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(saveErrorMessage ?? "")
        }
    }

    // MARK: - Kopf

    private var header: some View {
        Text("Programmführer")
            .font(TextRole.pageTitle.font)
            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: - Feld + Status + Speichern

    private func fieldColumn(for source: Source) -> some View {
        let allowsEdit = EPGSourceTVRules.oldEPGPageAllowsEdit(
            epgSourcesOffered: epgSourcesOffered,
            hasLocalOverride: loadedHasLocalOverride,
            hasMarker: source.epgOverrideSetAt != nil
        )
        return VStack(alignment: .leading, spacing: Spacing.s20) {
            if let epgOriginStatus {
                statusCard(for: epgOriginStatus)
            }

            if allowsEdit {
                fieldCard

                if showsEmptyingKeepsAutomaticOffHint(for: source) {
                    // Nutzerentscheid 2026-08-22 (Weg 2): kein Blockieren, kein
                    // Marker-Zugriff — nur ehrliche Vorab-Information.
                    Text(LocalizedStringKey(Self.emptyingKeepsAutomaticOffHint))
                        .font(TextRole.meta.font)
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                }

                // Nutzerentscheid 2026-08-21 (Blocker 1) — identischer Wortlaut zu
                // `TVAddSourceFormScreen`s Hinweis unter demselben Feld.
                Text("Gilt nur für dieses Apple TV und wird nicht mit anderen Geräten geteilt.")
                    .font(TextRole.meta.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))

                saveButton(for: source)

                // Speichern selbst löst keinen Import aus (kein Plan-Soll) — ein Satz
                // verhindert, dass ein frisches Statuswort ohne neuen Feed wie ein sofortiger
                // Refresh wirkt.
                Text("Die Adresse wirkt erst mit dem nächsten Aktualisieren des Programmführers.")
                    .font(TextRole.meta.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            } else {
                Text(EPGSourcesText.emptyOwnSources)
                    .font(TextRole.meta.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
        }
        .frame(maxWidth: Self.columnMaxWidth, alignment: .leading)
    }

    private func statusCard(for status: EPGOriginStatus) -> some View {
        HStack {
            Text("Status")
                .font(TextRole.lineTitle.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            Spacer(minLength: 12)
            Text(String(localized: String.LocalizationValue(status.statusWord)))
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
        }
        .padding(.horizontal, Spacing.s40)
        .padding(.vertical, Spacing.s24)
        .frame(maxWidth: .infinity)
        .background(DesignTokens.elevatedBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: Radius.tv.surface))
        .accessibilityElement(children: .combine)
    }

    private var fieldCard: some View {
        VStack(alignment: .leading, spacing: Spacing.s12) {
            Text("Eigene XMLTV-Adresse")
                .font(TextRole.lineTitle.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            TextField(
                "Eigene XMLTV-Adresse", text: $epgOverrideURL,
                prompt: Text("Optional").foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            )
            .font(TextRole.body.font)
            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            .tint(DesignTokens.accent(for: colorScheme))
            .autocorrectionDisabled()
            .focused($isFieldFocused)
            .accessibilityLabel(Text("Eigene XMLTV-Adresse"))
        }
        .padding(.horizontal, Spacing.s32)
        .padding(.vertical, Spacing.s24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.elevatedBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: Radius.tv.surface))
    }

    private func saveButton(for source: Source) -> some View {
        Button { save(for: source) } label: {
            TVActionRowLabel(title: "Speichern", symbol: "checkmark.circle", isWorking: isSaving)
        }
        .tvActionRowButtonStyle()
        .disabled(!isValid || isSaving)
        .accessibilityLabel(Text("Speichern"))
        .accessibilityHint(
            showsEmptyingKeepsAutomaticOffHint(for: source)
                ? Text(LocalizedStringKey(Self.emptyingKeepsAutomaticOffHint))
                : Text("")
        )
        .padding(.top, Spacing.s8)
    }

    /// B-517-Fall (erwarteter Normalfall auf tvOS): kein lokales Secret — ohne die Playlist-
    /// Adresse aus dem Secret lässt sich keine neue Nutzlast bauen, deshalb hier bewusst KEIN
    /// Feld und KEIN Speichern-Pfad, nur ein Verweis zurück auf die Detailseite (Übertragungsweg
    /// dort, `TVSourceDetailScreen+Zugang.receiveCredential`).
    private var missingSecretCard: some View {
        VStack(alignment: .leading, spacing: Spacing.s12) {
            Text("Zugangsdaten fehlen auf diesem Gerät")
                .font(TextRole.lineTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            Text("Übertrage sie zuerst über die Detailseite, um hier eine eigene Adresse einzutragen.")
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        }
        .padding(.horizontal, Spacing.s32)
        .padding(.vertical, Spacing.s24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.elevatedBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: Radius.tv.surface))
    }

    // MARK: - Laden/Speichern

    private func load(for source: Source) async {
        guard let credentialRef = source.credentialRef else {
            loadState = .unavailable
            return
        }
        let service = AddSourceService(
            repository: SourceRepository.make(modelContainer: modelContext.container),
            store: SourceCredentialStore.live()
        )
        do {
            let secret = try service.loadSecret(credentialRef: credentialRef)
            let payload = try ProviderAccess.m3uPayload(secret: secret)
            loadedHasLocalOverride = payload.epgOverrideURL?.isEmpty == false
            epgOverrideURL = payload.epgOverrideURL ?? ""
            loadState = .ready
        } catch {
            // Identische Unterscheidung zu `TVSourceDetailScreen+Zugang.loadZugang`: ein
            // fehlendes lokales Secret (`.notFound`) ist auf tvOS der ERWARTETE Normalfall
            // (B-517), kein Fehler.
            if case KeychainCredentialStoreError.notFound = error {
                loadState = .missingLocalSecret
                return
            }
            loadState = .unavailable
        }
    }

    private func save(for source: Source) {
        guard EPGSourceTVRules.oldEPGPageAllowsEdit(
            epgSourcesOffered: epgSourcesOffered,
            hasLocalOverride: loadedHasLocalOverride,
            hasMarker: source.epgOverrideSetAt != nil
        ) else { return }
        guard isValid, !isSaving, source.credentialRef != nil else { return }
        let trimmedOverride = epgOverrideURL.trimmingCharacters(in: .whitespacesAndNewlines)
        isSaving = true
        let funnel = SourceWriteJobs.funnel(parental: parentalControl, container: modelContext.container)
        let sourceID = source.id
        let offered = epgSourcesOffered
        Task {
            defer { isSaving = false }
            // B-906 PR A / B-905 PR 7c: Der Trichter liest Zeile und Secret im Tor neu,
            // prüft Freigabe und Altfall-Grenze am aktuellen Stand und bewahrt die aktuelle Playlist-Adresse.
            let result = await funnel.updateLegacyEPGOverride(
                id: sourceID, newOverrideURL: trimmedOverride, epgSourcesOffered: offered
            )
            if case .updated = result {
                credentialRevision += 1
                dismiss()
            } else {
                saveErrorMessage = result.failureMessage
            }
        }
    }

    private var saveErrorBinding: Binding<Bool> {
        Binding(get: { saveErrorMessage != nil }, set: { if !$0 { saveErrorMessage = nil } })
    }
}
