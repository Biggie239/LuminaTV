import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// **„XMLTV-Adresse hinzufügen“ auf Apple TV** (B-905 PR 7c, Plan §25.7 E-01 bis E-04, E-06, AT-5):
/// Push an der Shell (`TVSettingsRoute.tvProgrammeAdd`, B-412). Name wahlweise (leer → lokalisierter
/// Vorgabename), Adresse per Fernbedienung (Text gilt erst mit „Fertig“, E-02), „Adresse prüfen“
/// und „Sichern“. Bei fünf aktiven Quellen ist „Sichern“ gesperrt mit Hinweis (E-04).
///
/// **AT-5 / T6:** Nach dem Sichern meldet das Formular die neue Quellenkennung an die Shell;
/// der Fokus springt erst auf die neue Karte, wenn `@Query` sie bestätigt.
struct TVEPGSourceAddScreen: View {
    let write: EPGSourceWriteModel
    let onCreated: (UUID) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Query private var sources: [Source]
    @Query private var changes: [EPGSourceChange]
    @Query private var metas: [CachedSourceMeta]

    @State private var draft = EPGAddressDraft()
    @State private var name = ""
    @State private var session = EPGFormSession()
    @State private var hasDismissed = false

    var body: some View {
        let state = EPGSourceListState.build(sources: sources, changes: changes, metas: metas, addresses: nil)
        let ownCount = state.ownRows.filter { $0.kind == .own }.count
        let activeCount = EPGSourceFormLogic.activeCount(state)
        let canSave = EPGSourceFormLogic.canSaveNew(address: draft.text, activeCount: activeCount, isBusy: write.isBusy)
        let isLocked = EPGSourceFormLogic.fieldsAreLocked(isBusy: write.isBusy)

        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s20) {
                Text(EPGSourcesText.addSource)
                    .font(TextRole.pageTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, Spacing.s8)

                if let notice = write.formNotice(for: session) {
                    TVEPGNoticeCard(message: notice.message)
                }

                nameField(ownCount: ownCount, isLocked: isLocked)
                TVEPGAddressFieldsBlock(draft: draft, isLocked: isLocked, showsAddressNotShown: false)

                if activeCount >= EPGSourceFormLogic.maxActive {
                    limitHintCard
                }

                saveButton(canSave: canSave) {
                    save(ownCount: ownCount, activeCount: activeCount)
                }
                .padding(.top, Spacing.s12)
            }
            .padding(.horizontal, Spacing.s80)
            .padding(.vertical, Spacing.s48)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .leinwandScreenBackground(colorScheme)
        .onAppear {
            let visit = EPGFormSession()
            session = visit
            write.formDidAppear(visit)
        }
        .onDisappear {
            write.formDidDisappear(session)
            // E-06 / F-20: Entwurfsadresse verlässt den Speicher; ein laufendes Sichern läuft weiter.
            draft.clear()
        }
        .onChange(of: write.notice) { _, notice in
            if let notice, notice.scope == .form(session) {
                AccessibilityNotification.Announcement(notice.message.string).post()
            }
        }
    }

    private func nameField(ownCount: Int, isLocked: Bool) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s8) {
            Text("Name")
                .font(TextRole.small.font)
                .tracking(TextRole.smallTracking)
                .textCase(.uppercase)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            TextField(
                text: $name,
                prompt: Text(EPGSourcesText.defaultName(ownCount + 1))
            ) {
                Text("Name")
            }
            .font(TextRole.body.font)
            .disabled(isLocked)
            .opacity(isLocked ? DesignTokens.disabledCardOpacity : 1)
        }
    }

    private var limitHintCard: some View {
        HStack(spacing: Spacing.s16) {
            Image(systemName: "pause.circle")
                .font(TextRole.lineTitle.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .accessibilityHidden(true)
            Text(EPGSourcesText.limitReached)
                .font(TextRole.body.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        }
        .padding(.horizontal, Spacing.s32)
        .padding(.vertical, Spacing.s24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            DesignTokens.elevatedBackground(for: colorScheme),
            in: RoundedRectangle(cornerRadius: Radius.tv.surface)
        )
        .accessibilityElement(children: .combine)
    }

    private func saveButton(canSave: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            TVActionRowLabel(title: "Sichern", symbol: "checkmark.circle")
        }
        .tvActionRowButtonStyle()
        .disabled(!canSave)
    }

    private func save(ownCount: Int, activeCount: Int) {
        guard EPGSourceFormLogic.canSaveNew(address: draft.text, activeCount: activeCount, isBusy: write.isBusy) else {
            return
        }
        let finalName = EPGSourceFormLogic.newSourceName(entered: name, position: ownCount + 1)
        let draft = draft
        write.createReturningID(name: finalName, address: draft.text, session: session) { createdID in
            draft.clear()
            guard !hasDismissed else { return }
            hasDismissed = true
            onCreated(createdID)
            dismiss()
        }
    }
}

/// **„Adresse eingeben“ / „Adresse ändern“ auf Apple TV** (B-905 PR 7c, Plan §25.7 E-05, E-06, AT-8):
/// Eigene Seite mit stets **leerem** Eingabefeld — die gespeicherte Adresse wird nie gelesen oder
/// angezeigt (N-5). Schreibt gerätelokal unter die geltende Fassung (PR 7a, T1).
struct TVEPGSourceAddressScreen: View {
    let rowID: UUID
    let model: EPGSourcesModel
    let write: EPGSourceWriteModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Query private var sources: [Source]
    @Query private var changes: [EPGSourceChange]
    @Query private var metas: [CachedSourceMeta]

    @State private var draft = EPGAddressDraft()
    @State private var session = EPGFormSession()
    @State private var hasDismissed = false

    var body: some View {
        let state = EPGSourceListState.build(
            sources: sources, changes: changes, metas: metas, addresses: model.addresses
        )
        let row = state.ownRows.first { $0.id == rowID && $0.kind == .own }
        ZStack {
            if let row { addressForm(for: row) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .leinwandScreenBackground(colorScheme)
        .onAppear {
            guard row != nil, !hasDismissed else { return }
            let visit = EPGFormSession()
            session = visit
            write.formDidAppear(visit)
        }
        .onDisappear {
            write.formDidDisappear(session)
            draft.clear()
        }
        .onChange(of: row != nil, initial: true) { _, exists in
            if !exists { dismissOnce() }
        }
        .onChange(of: write.notice) { _, notice in
            if !hasDismissed, let notice, notice.scope == .form(session) {
                AccessibilityNotification.Announcement(notice.message.string).post()
            }
        }
    }

    private func addressForm(for row: EPGSourceRow) -> some View {
        let isLocked = EPGSourceFormLogic.fieldsAreLocked(isBusy: write.isBusy)
        let canSave = EPGSourceFormLogic.canSaveAddress(address: draft.text, isBusy: write.isBusy)

        return ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s20) {
                Text(row.address == .missing ? EPGSourcesText.enterAddress : EPGSourcesText.changeAddress)
                    .font(TextRole.pageTitle.font)
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, Spacing.s8)

                if let notice = write.formNotice(for: session) {
                    TVEPGNoticeCard(message: notice.message)
                }

                TVEPGAddressFieldsBlock(draft: draft, isLocked: isLocked, showsAddressNotShown: true)

                Button {
                    save(row: row)
                } label: {
                    TVActionRowLabel(title: "Sichern", symbol: "checkmark.circle")
                }
                .tvActionRowButtonStyle()
                .disabled(!canSave)
                .padding(.top, Spacing.s12)
            }
            .padding(.horizontal, Spacing.s80)
            .padding(.vertical, Spacing.s48)
        }
    }

    private func dismissOnce() {
        guard !hasDismissed else { return }
        hasDismissed = true
        write.formDidDisappear(session)
        draft.clear()
        dismiss()
    }

    private func save(row: EPGSourceRow) {
        guard EPGSourceFormLogic.canSaveAddress(address: draft.text, isBusy: write.isBusy) else { return }
        write.setAddress(row: row, address: draft.text, session: session, onSuccess: dismissOnce)
    }
}

/// **Gemeinsamer Adress-Block für „Hinzufügen“ und „Adresse eingeben/ändern“ auf Apple TV:**
/// Eingabefeld, Klartext-Hinweis, „Adresse prüfen“, Proben-Ergebnis, Hinweis T-1 (AT-8) und E10-Satz.
private struct TVEPGAddressFieldsBlock: View {
    let draft: EPGAddressDraft
    let isLocked: Bool
    let showsAddressNotShown: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s16) {
            Text(EPGSourcesText.addressFieldLabel)
                .font(TextRole.small.font)
                .tracking(TextRole.smallTracking)
                .textCase(.uppercase)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))

            TextField(
                text: Binding(get: { draft.text }, set: { draft.edit($0) }),
                prompt: Text(verbatim: "https://…")
            ) {
                Text(EPGSourcesText.addressFieldLabel)
            }
            .font(TextRole.body.font)
            .keyboardType(.URL)
            .textContentType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .disabled(isLocked)
            .opacity(isLocked ? DesignTokens.disabledCardOpacity : 1)
            .accessibilityLabel(Text(EPGSourcesText.addressFieldLabel))
            .accessibilityIdentifier("tv-epg-address-field")

            if EPGSourceFormLogic.isPlainHTTP(draft.text) {
                Label {
                    Text("Unverschlüsselte Verbindung. Zugangsdaten werden im Klartext übertragen.")
                } icon: {
                    Image(systemName: "lock.open")
                }
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }

            probeButton
            probeStatusView

            if showsAddressNotShown {
                Text(EPGSourcesText.addressNotShown)
                    .font(TextRole.meta.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
            // T-1 (AT-8) und E10 wörtlich.
            Text(EPGSourcesText.appleTVAddressOnly)
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            Text(EPGSourcesText.addressDisclosure)
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        }
        .onChange(of: draft.probeState) { _, state in
            if case .done(let outcome) = state, let text = Self.probeString(outcome) {
                AccessibilityNotification.Announcement(text).post()
            }
        }
    }

    private var probeButton: some View {
        let disabled = isLocked || draft.probeState == .running
            || draft.text.trimmingCharacters(in: .whitespaces).isEmpty
        return Button {
            draft.startProbe()
        } label: {
            TVActionRowLabel(title: EPGSourcesText.checkAddress, symbol: "network")
        }
        .tvActionRowButtonStyle()
        .disabled(disabled)
    }

    @ViewBuilder
    private var probeStatusView: some View {
        switch draft.probeState {
        case .idle:
            EmptyView()
        case .running:
            HStack(spacing: Spacing.s12) {
                ProgressView()
                Text(EPGSourcesText.probing)
            }
            .font(TextRole.meta.font)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .accessibilityElement(children: .combine)
        case .done(let outcome):
            if let symbol = Self.symbol(outcome) {
                Label { Self.probeText(outcome) } icon: { Image(systemName: symbol) }
                    .font(TextRole.meta.font)
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            }
        }
    }

    private static func symbol(_ outcome: EPGAddressProbeOutcome) -> String? {
        switch outcome {
        case .skipped: nil
        case .reachable: "checkmark.circle"
        case .unreachable: "exclamationmark.circle"
        case .invalidInput: "xmark.circle"
        case .insecureRedirect: "lock.open"
        }
    }

    private static func probeText(_ outcome: EPGAddressProbeOutcome) -> Text {
        switch outcome {
        case .skipped: Text(verbatim: "")
        case .reachable: Text(EPGSourcesText.probeReachable)
        case .unreachable: Text(EPGSourcesText.probeUnreachable)
        case .invalidInput: Text(EPGSourcesText.probeInvalid)
        case .insecureRedirect: Text(EPGSourcesText.probeInsecureRedirect)
        }
    }

    private static func probeString(_ outcome: EPGAddressProbeOutcome) -> String? {
        switch outcome {
        case .skipped: nil
        case .reachable: String(localized: "Die Adresse ist erreichbar.")
        case .unreachable: String(localized: "Die Adresse ist derzeit nicht erreichbar. Sichern ist trotzdem möglich.")
        case .invalidInput: String(localized: "Die Adresse ist ungültig.")
        case .insecureRedirect:
            String(localized: "Die Adresse leitet auf eine unverschlüsselte Verbindung um und wird nicht geladen.")
        }
    }
}
