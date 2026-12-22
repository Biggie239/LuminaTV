import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// **Unterseite „Gesperrte Sender“** der Seite „Inhalt“ (B-906 PR D, Plan 5.2): die einzeln gesperrten Sender
/// der aktiven Quelle, je 50 Zeilen, mit „Entsperren“. Nur in offener Sitzung.
///
/// Die Unterseite hält **keine Namen vor der PIN**: Ohne offene Sitzung zeigt sie synchron nur die neutrale
/// Fläche (die Frage geht unmittelbar an das Modell, nicht an einen Zwischenstand), und der Namenslader wird
/// verworfen. Ein verspätetes Ergebnis einer ersetzten Anfrage schreibt nie (`LockedChannelNameLoader`).
struct LockedChannelsScreen: View {
    let sourceID: UUID

    @Environment(ParentalControlModel.self) private var parentalControl
    @Environment(\.modelContext) private var modelContext
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.dismiss) private var dismiss
    @Environment(SourceSwitchCoordinator.self) private var sourceSwitchCoordinator
    @AppStorage(ActiveSourceStore.defaultsKey) private var activeSourceIDRaw = ""
    @State private var loader = LockedChannelNameLoader()
    @State private var shownLimit = LockedChannelNameLoader.pageSize
    /// Die Sitzung (`sessionEpoch`), in der „Entsperren“ scheiterte; die Meldung gilt nur dort.
    @State private var failedInSession: Int?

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
        SettingsPageScaffold(title: "Gesperrte Sender") {
            if !isSourceCurrent {
                // Andere Quelle als beim Öffnen: nichts zeigen, die Unterseite schließt von selbst.
                EmptyView()
            } else if !isOpen {
                // Synchron neutral: keine Namen, keine Zahl.
                Section {
                    Text("Gib deine Jugendschutz-PIN ein, um diese Liste zu sehen.")
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                }
                .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
            } else if keys.isEmpty {
                Section {
                    Text("Keine gesperrten Sender")
                        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                        .frame(minHeight: ControlMetrics.phone.minTarget.height)
                } footer: {
                    Text("Einzelne Live-Sender sperrst du im Kontextmenü eines Senders.").font(.footnote)
                }
                .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
            } else {
                Section {
                    ForEach(visibleKeys, id: \.self) { key in
                        row(for: key)
                    }
                    if keys.count > shownLimit {
                        Button {
                            shownLimit += LockedChannelNameLoader.pageSize
                        } label: {
                            SettingsActionRowLabel(title: "Weitere anzeigen")
                        }
                        .leinwandFocusableButtonStyle()
                        .settingsActionRowInsets()
                    }
                }
                .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
            }
        }
        .restartingTask(id: LoadKey(isOpen: isOpen, context: context)) {
            if isOpen {
                await loader.load(container: modelContext.container, context: context)
            } else {
                loader.reset()
            }
        }
        .onChange(of: isSourceCurrent) { _, isCurrent in
            if !isCurrent { dismiss() }
        }
        .alert("Sperre nicht gespeichert", isPresented: failurePresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Die Sperre konnte nicht gespeichert werden. Versuche es noch einmal.")
        }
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
        let button = Button("Entsperren") {
            let session = parentalControl.sessionEpoch
            // Quelle, Sitzung und Eintrag werden im Task unmittelbar vor dem Modellaufruf geprüft.
            Task { await unlockChannel(key, startedInSession: session) }
        }
        .buttonStyle(.leinwandChip(isSelected: false))
        .disabled(!parentalControl.canEditLockList)
        .accessibilityLabel(Text("Sender entsperren"))
        .accessibilityHint(Text(verbatim: title))
        let label = Text(verbatim: title)
            .font(TextRole.body.font)
            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            .frame(maxWidth: .infinity, alignment: .leading)
        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: Spacing.s8) { label; button }
            } else {
                HStack(spacing: Spacing.s12) { label; button }
            }
        }
        .frame(minHeight: ControlMetrics.phone.minTarget.height)
    }
}
