import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// **Unterseite „Gesperrte Sender“ auf dem Apple TV** (B-906 PR E, Gegenstück zu `LockedChannelsScreen`): die einzeln
/// gesperrten Sender der aktiven Quelle, je 50 Zeilen, mit „Entsperren“. Nur in offener Sitzung.
///
/// Die Unterseite hält **keine Namen vor der PIN**: Ohne offene Sitzung zeigt sie synchron nur die neutrale Fläche
/// (die Frage geht unmittelbar an das Modell), und der Namenslader wird verworfen. Namen gelten nur für den
/// Katalogstand, unter dem sie gelesen wurden (`LockedChannelNameLoader`). Die Menü-Taste kehrt zurück; ein Fokusziel
/// steht immer da („Zurück“, wenn die Liste leer oder neutral ist), damit die Unterseite kein Endpunkt wird (B-553).
struct TVLockedChannelsScreen: View {
    let sourceID: UUID

    @Environment(ParentalControlModel.self) private var parentalControl
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismiss) private var dismiss
    @Environment(SourceSwitchCoordinator.self) private var sourceSwitchCoordinator
    @AppStorage(ActiveSourceStore.defaultsKey) private var activeSourceIDRaw = ""
    @State private var loader = LockedChannelNameLoader()
    @State private var shownLimit = LockedChannelNameLoader.pageSize
    /// Die Sitzung (`sessionEpoch`), in der „Entsperren“ scheiterte; die Meldung gilt nur dort.
    @State private var failedInSession: Int?
    @FocusState private var backFocused: Bool

    /// Die wirksame Quelle jetzt: Wechselt sie bei offener Unterseite, zeigt diese nichts mehr und schließt.
    private var effectiveSourceID: UUID? {
        sourceSwitchCoordinator.effectiveSourceID(committedSourceID: UUID(uuidString: activeSourceIDRaw))
    }

    private var isSourceCurrent: Bool {
        ContentOverviewLockedChannels.isCurrent(screenSource: sourceID, effectiveSource: effectiveSourceID)
    }

    /// Offene Sitzung **und** die Quelle, mit der die Unterseite geöffnet wurde.
    private var isOpen: Bool { parentalControl.session == .unlocked && isSourceCurrent }

    private var keys: [LockedChannelKey] {
        ContentOverviewLockedChannels.keys(
            parentalControl.lockList, screenSource: sourceID, effectiveSource: effectiveSourceID
        )
    }

    private var visibleKeys: [LockedChannelKey] { Array(keys.prefix(shownLimit)) }

    private var context: LockedChannelNameLoader.Context {
        .init(keys: visibleKeys, catalogEpoch: parentalControl.catalogEpoch)
    }

    private struct LoadKey: Equatable {
        let isOpen: Bool
        let context: LockedChannelNameLoader.Context
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s24) {
                Text("Gesperrte Sender")
                    .font(TextRole.pageTitle.font(isTV: true))
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .lineLimit(1)
                    .minimumScaleFactor(TextRole.displayMinimumScaleFactor)
                    .accessibilityAddTraits(.isHeader)
                content
            }
            .padding(.horizontal, Spacing.s80)
            .padding(.top, Spacing.s40)
            .padding(.bottom, Spacing.s24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { DesignTokens.background(for: colorScheme).ignoresSafeArea() }
        .onExitCommand { dismiss() }
        // Die Quelle wechselte unter der offenen Unterseite: schließen (die Anzeige ist schon im selben Durchlauf neutral).
        .onChange(of: isSourceCurrent) { _, isCurrent in
            if !isCurrent { dismiss() }
        }
        .restartingTask(id: LoadKey(isOpen: isOpen, context: context)) {
            if isOpen {
                await loader.load(container: modelContext.container, context: context)
            } else {
                loader.reset()
            }
        }
        .alert("Sperre nicht gespeichert", isPresented: failurePresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Die Sperre konnte nicht gespeichert werden. Versuche es noch einmal.")
        }
    }

    @ViewBuilder
    private var content: some View {
        if !isSourceCurrent {
            // Anderer Quellkontext: nichts zeigen, nur den Rückweg (die Unterseite schließt von selbst).
            backButton
        } else if !isOpen {
            // Synchron neutral: keine Namen, keine Zahl.
            note("Gib deine Jugendschutz-PIN ein, um diese Liste zu sehen.")
            backButton
        } else if keys.isEmpty {
            note("Keine gesperrten Sender")
            note("Einzelne Live-Sender sperrst du im Kontextmenü eines Senders.")
            backButton
        } else {
            LazyVStack(alignment: .leading, spacing: Spacing.s16) {
                ForEach(visibleKeys, id: \.self) { key in
                    row(for: key)
                }
            }
            if keys.count > shownLimit {
                Button { shownLimit += LockedChannelNameLoader.pageSize } label: {
                    TVActionRowLabel(title: "Weitere anzeigen")
                }
                .tvActionRowButtonStyle()
            }
        }
    }

    /// Ein Fokusziel für leere und neutrale Zustände, vorfokussiert.
    private var backButton: some View {
        Button { dismiss() } label: { TVActionRowLabel(title: "Zurück") }
            .tvActionRowButtonStyle()
            .focused($backFocused)
            .defaultFocus($backFocused, true)
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(TextRole.description.font(isTV: true))
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Die Meldung gilt nur in der Sitzung, aus der sie stammt (kein Füllstand nach dem Wieder-Sperren).
    private var failurePresented: Binding<Bool> {
        Binding(
            get: { failedInSession == parentalControl.sessionEpoch && isOpen },
            set: { if !$0 { failedInSession = nil } }
        )
    }

    /// Entsperrt im Task, mit der Quelle **von jetzt** (nicht der beim Tippen).
    private func unlockChannel(_ key: LockedChannelKey, startedInSession session: Int) async {
        let result = await ContentOverviewLockedChannels.unlock(
            key, screenSource: sourceID, effectiveSource: { sourceSwitchCoordinator.liveEffectiveSourceID() },
            model: parentalControl, startedInSession: session
        )
        if result == .failed { failedInSession = session }
    }

    private func row(for key: LockedChannelKey) -> some View {
        let title = loader.name(for: key, in: context) ?? String(localized: "Sender \(String(key.streamID))")
        let canEdit = parentalControl.canEditLockList
        return HStack(spacing: Spacing.s24) {
            Text(verbatim: title)
                .font(TextRole.lineTitle.font(isTV: true))
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Entsperren") {
                let session = parentalControl.sessionEpoch
                // Quelle, Sitzung und Eintrag werden im Task unmittelbar vor dem Modellaufruf geprüft.
                Task { await unlockChannel(key, startedInSession: session) }
            }
            .buttonStyle(.leinwandChip(isSelected: false))
            .opacity(canEdit ? 1 : DesignTokens.disabledCardOpacity)
            .accessibilityLabel(Text("Sender entsperren"))
            .accessibilityHint(canEdit ? Text(verbatim: title) : Text("Nicht verfügbar"))
        }
        .padding(.horizontal, Spacing.s32)
        .padding(.vertical, Spacing.s16)
        .frame(maxWidth: .infinity, minHeight: ControlMetrics.tv.minTarget.height, alignment: .leading)
        .background(DesignTokens.elevatedBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: Radius.tv.card))
    }
}
