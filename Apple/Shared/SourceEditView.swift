import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// Vereinheitlichtes Formular „Quelle hinzufügen"/„Quelle bearbeiten" (Phase 4.4, B-403): der
/// `.add`-Modus ist ein 1:1-Port der bisherigen `AddSourceView`-Logik, der `.edit`-Modus lädt eine
/// bestehende Quelle vor (`AddSourceService.loadSecret` + Decode) und schreibt Änderungen zurück
/// (`SourceRepository.rename` + bei geändertem Secret `AddSourceService.updateSecret` unter der
/// BESTEHENDEN `credentialRef` — nie eine neue). Wird GEPUSHT (`navigationDestination` am Aufrufer
/// `SourceManagementSection`), nie als Sheet — B-403 ist der Kern des Quellen-Pakets: tvOS-Sheets
/// sind für dieses Formular strukturell kaputt (falsche Dimensionen, verdeckte Controls).
///
/// Das Secret verlässt diese View nie als Klartext-Feld im SwiftData-Model — es geht ausschließlich
/// über `AddSourceService`/`KeychainCredentialStore` in die Keychain, dem Add-Flow-Bestand.
///
/// T-006: Screen/Zustand hier, Feld-Sektionen in `SourceEditForm+Fields.swift`, Validierung/Test/
/// Speichern in `SourceEditView+Actions.swift` — reine strukturelle Aufteilung (file_length-Cap),
/// keine Verhaltensänderung. Die `@State`/`@Environment`-Member unten sind deshalb (nur innerhalb
/// des Moduls) nicht `private`, damit die beiden ausgelagerten `extension SourceEditView`-Dateien
/// (dieselbe App-Zielumgebung) darauf zugreifen können — siehe SE-0169-Hinweis dort.
struct SourceEditView: View {
    enum Mode: Equatable {
        case add
        case edit(SourceSnapshot)
    }

    let mode: Mode
    /// B-905 PR 6d: Ob dieser Build die Liste eigener EPG-Quellen anbietet (`EPGSourcesReleaseGate`).
    /// Offen entfallen Altfeld „XMLTV-Adresse“, dessen Probe und die Zeile „Programmführer“ (sie gehören
    /// dann zur Liste unter „TV-Programm“), und Sichern nimmt die Altadresse nie mehr aus dem Formular
    /// (`SourceFormLogic.editRequest`). Geschlossen ist alles wie vor PR 6d. Muster
    /// `SettingsView.epgSourcesOffered`; wie `mode` ein gewöhnlicher Parameter, kein eigener `init` (B-742).
    var epgSourcesOffered: Bool = EPGSourcesReleaseGate.isOfferedInThisBuild
    /// Herkunfts-Cache LIVE statt Einmal-Fetch (B-733 PR 5, Punkt 7): identisches Muster zu
    /// `TVSourceDetailScreen`s `sourceMetadata`-`@Query`. Vorher lud `loadEPGOrigin(for:)` genau
    /// einmal in `prefillIfNeeded()` — ein danach abgeschlossener Import (auf einem anderen Gerät
    /// per CloudKit oder, seltener, während dieses Formular noch offen ist) blieb unsichtbar, bis
    /// die Ansicht neu geöffnet wurde. Die `@Query` hält den angezeigten Herkunftsstatus während
    /// der GESAMTEN Sitzung aktuell.
    ///
    /// **Diese Abfrage trägt bewusst KEIN `#Predicate` und diese View bewusst keinen eigenen
    /// `init` (B-742).** Der Vorgängerstand baute die `Query` im Konstruktor mit einem
    /// `#Predicate` auf die bearbeitete Quelle. SwiftUI erzeugt die View-Struktur bei jeder
    /// Aktualisierung der Elternansicht neu und ruft damit auch den Konstruktor erneut auf —
    /// jedes Mal mit einem frisch gebauten Predicate. Als gepusstes Ziel aus dem
    /// Einstellungs-`Form` erzwang das einen Renderdurchgang, der sich selbst nachbestellte: Die
    /// App fror auf iPhone und iPad dauerhaft bei 100 % CPU ein, sobald „Quelle hinzufügen"
    /// getippt wurde. Im Bisect belegt — `Query` mit Predicate: Hänger, `Query` ohne Predicate:
    /// kein Hänger, bei sonst identischem Stand.
    ///
    /// Die Tabelle hält eine Zeile je Quelle (Duplikate werden konsolidiert), ist also winzig;
    /// die Auswahl der richtigen Zeile passiert deshalb gefahrlos in Swift, siehe
    /// `currentSourceMetadata`.
    @Query var sourceMetadata: [CachedSourceMeta]

    @Environment(\.modelContext) var modelContext
    @Environment(\.dismiss) var dismiss
    /// CINÉ-Redesign (B-460 Phase 7): warme Form-/Karten-Farben — nicht `private`, dieselbe
    /// SE-0169-Begründung wie die übrigen `@State`/`@Environment`-Member oben (die ausgelagerten
    /// Sections in `SourceEditForm+Fields.swift` brauchen ihn für ihre eigenen `.listRowBackground`).
    @Environment(\.colorScheme) var colorScheme
    /// Muster `AppRouter` (`AppRootView`): geräteweiter Zustand kommt via Environment, injiziert
    /// per `.environment(...)` am Wurzel-View (`AppRootView`, Task 7) — ein Controller pro
    /// `AppRootView`-Lebenszyklus, geteilt mit `SourceManagementSection` und dem
    /// `ImportProgressScreen`-Overlay.
    @Environment(ImportFlowController.self) var importController
    /// B-906 PR A: Quelle anlegen und bearbeiten gehören zum sensiblen Bereich „Quellen"; die
    /// Prüfung sitzt in `SourceEditView+Actions` unmittelbar vor der ersten Änderung.
    @Environment(ParentalControlModel.self) var parentalControl

    @State var kind: SourceKind = .m3uURL
    @State var displayName = ""

    // M3U
    @State var playlistURL = ""
    @State var epgOverrideURL = ""
    @State var epgProbeOutcome: EPGAddressProbeOutcome?
    /// B-733 PR 5: Grundlage für `epgOriginStatus` im Edit-Modus — die tatsächlich aus der
    /// Keychain GELADENE Übersteuerung, nicht der rohe, live editierbare `epgOverrideURL`-
    /// Feldinhalt. Gesetzt in `loadCredentialState(for:)`, identisches Muster zu tvOS'
    /// `TVSourceDetailScreen`s `hasLocalEPGOverride`. Bleibt `false` im Add-Modus (kein Laden).
    @State var loadedHasLocalOverride = false
    /// B-733 PR 5: `true`, sobald `loadCredentialState(for:)` einmal durchgelaufen ist (Erfolg
    /// ODER Fehler — beide liefern eine definitive Antwort auf „liegt lokal eine Übersteuerung
    /// vor?"). VOR diesem Zeitpunkt ist `epgOverrideURL` noch der leere Init-`@State`, nicht der
    /// echte Feldinhalt — `epgOriginStatus` würde sonst kurzzeitig fälschlich
    /// `.customAddressMissingOnDevice` behaupten („iOS zeigt ‚Adresse fehlt‘, solange
    /// das Formular noch leer ist"). tvOS wartet für denselben Zweck bereits auf
    /// `zugang != .loading` (`TVSourceDetailScreen+Zugang.swift`) — dieselbe Wartepflicht, hier
    /// nachgezogen. Bleibt `false` im Add-Modus (dort ungenutzt, `epgOriginStatus` prüft `mode`
    /// zuerst).
    @State var hasLoadedCredentialState = false

    // Xtream
    @State var serverURL = ""
    @State var username = ""
    @State var password = ""

    @State var isSaving = false
    @State var errorMessage: String?
    /// B-517: neutraler Hinweis fürs erwartete tvOS-Prefill-„Fehlschlagen" (kein lokales Secret,
    /// weil Apple TV nie ein per iCloud-Keychain gesynctes Secret bekommen KANN — Apple-Grenze,
    /// nicht Bug). Bewusst getrennt von `errorMessage` (rot/Fehler-Semantik) statt eines
    /// Sonderfalls darin, damit VoiceOver/Farbe den Unterschied „erwartet" vs. „Fehler" tragen.
    @State var credentialHintMessage: String?
    @State var testState: ConnectionTestState = .idle
    /// Kennung des aktuell laufenden Testlaufs — Race-Schutz 1:1 aus `AddSourceView` übernommen
    /// (ein langsamer alter Testlauf darf das Ergebnis eines später gestarteten nicht überschreiben).
    @State var testRunID = UUID()

    /// Ursprüngliches Secret im Edit-Modus (für die Änderungs-Erkennung vor `updateSecret`) — bleibt
    /// `nil` im Add-Modus oder wenn das Secret (noch) nicht geladen werden konnte (B-301-Wartefall).
    @State var originalSecretData: Data?
    /// Steuert den „Jetzt aktualisieren?"-Dialog nach einem erfolgreichen Edit-Save.
    @State var isOfferingRefresh = false
    /// Für den Refresh-Dialog gehalten — die id der frisch gespeicherten Quelle.
    @State var savedSourceID: UUID?

    /// Zustand des optionalen Verbindungstests — unabhängig vom Speichern (B-112).
    enum ConnectionTestState: Equatable {
        case idle
        case testing
        case done(ConnectionTestOutcome)
    }

    /// Nur diese beiden Typen sind in diesem Increment wählbar — `.stalker` folgt später (Backlog).
    private let availableKinds: [SourceKind] = [.m3uURL, .xtream]

    /// Die Metadaten-Zeile der gerade bearbeiteten Quelle — im Anlege-Modus `nil`, weil es dort
    /// noch keine Quelle gibt. Bei mehreren Zeilen derselben Quelle gewinnt die zuletzt
    /// aktualisierte; das ist dieselbe Regel, die vorher die absteigende Sortierung der Abfrage
    /// getroffen hat (`CachedSourceMeta.neverRefreshed` ist der älteste denkbare Wert).
    var currentSourceMetadata: CachedSourceMeta? {
        Self.metadata(from: sourceMetadata, for: mode)
    }

    /// Die Zeile, die der Programm-Leser wählt (`SourceMetaSelection`, B-939) — Herkunft und
    /// Programm-Stand gehören zu ihr, nicht zur jüngsten Zeile.
    var currentProgrammeMetadata: CachedSourceMeta? {
        Self.programmeMetadata(from: sourceMetadata, for: mode)
    }

    /// Reine Auswahlregel für die EPG-Herkunft, damit sie ohne SwiftUI prüfbar ist.
    static func programmeMetadata(from rows: [CachedSourceMeta], for mode: Mode) -> CachedSourceMeta? {
        guard case .edit(let snapshot) = mode else { return nil }
        return SourceMetaSelection.selectMetaRow(
            for: .programme, among: rows.filter { $0.sourceID == snapshot.id }
        )
    }

    /// Reine Auswahlregel, damit sie ohne SwiftUI prüfbar ist.
    static func metadata(from rows: [CachedSourceMeta], for mode: Mode) -> CachedSourceMeta? {
        guard case .edit(let snapshot) = mode else { return nil }
        return rows
            .filter { $0.sourceID == snapshot.id }
            .max { $0.lastRefreshedAt < $1.lastRefreshedAt }
    }

    /// B-892: Etikett „Testzugang" und Laufzeit laut Anbieter — nur im Bearbeiten-Modus einer
    /// Xtream-Quelle, sonst nichts. Kein Verlängern-Link (Nutzerentscheid 2026-11-15).
    @ViewBuilder
    private var subscriptionDetails: some View {
        let metas = currentSourceMetadata.map { [$0] } ?? []
        if SubscriptionMetaLookup.showsTrial(kind: kind, metas: metas) {
            HStack {
                Text("Kontoart")
                Spacer()
                SubscriptionTrialBadge()
            }
            .accessibilityElement(children: .combine)
        }
        if let subscription = SubscriptionMetaLookup.status(kind: kind, metas: metas) {
            SubscriptionExpiryLine(status: subscription, font: .subheadline)
        }
    }

    var body: some View {
        sourceForm {
            Section {
                if isKindEditable {
                    Picker("Quelltyp", selection: $kind) {
                        ForEach(availableKinds, id: \.self) { kind in
                            Text(kind.pickerLabel).tag(kind)
                        }
                    }
                    .accessibilityLabel(Text("Quelltyp auswählen"))
                    // B-416/B-418: tvOS 26.7/27 pusht für den Default-Picker-Stil eine LEERE
                    // Auswahlseite (Sim 27.0 reproduziert; 26.5 gesund) — der Nutzer kann den
                    // Quelltyp nie wechseln und damit auch kein Xtream-Konto anlegen. Inline
                    // zeigt die Optionen als fokussierbare Zeilen direkt im Formular, ganz
                    // ohne Push — bei zwei Typen ohnehin die direktere Bedienung.
                    #if os(tvOS)
                    .pickerStyle(.inline)
                    #endif
                } else {
                    // Kind ist nach dem Anlegen unveränderlich — `SourceRepository` hat keine
                    // Methode, um `Source.kind` nachträglich umzuschreiben. Ein editierbarer
                    // Picker hier würde Formularfelder für den NEUEN Typ zeigen, aber beim Speichern
                    // still den ALTEN Typ (und damit ein falsch geformtes Secret) schreiben.
                    HStack {
                        Text("Quelltyp")
                        Spacer()
                        Text(kind.pickerLabel)
                            .foregroundStyle(.secondary)
                    }
                    subscriptionDetails
                }

                TextField("Anzeigename", text: $displayName)
                    .accessibilityLabel(Text("Anzeigename der Quelle"))
                    #if os(iOS)
                    .textInputAutocapitalization(.words)
                    #endif
            }
            .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))

            switch kind {
            case .m3uURL:
                m3uSection
            case .xtream:
                xtreamSection
            case .stalker:
                EmptyView()
            }

            connectionTestSection

            if let errorMessage {
                Section {
                    saveErrorRow(errorMessage)
                        .accessibilityLabel(Text("Fehler: \(String(errorMessage))"))
                }
                .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
            } else if let credentialHintMessage {
                // B-517: neutraler Hinweis statt roter Fehlermeldung — kein Fehler, sondern der
                // erwartete tvOS-Normalfall (siehe `prefillIfNeeded`).
                Section {
                    Text(credentialHintMessage)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(Text(credentialHintMessage))
                }
                .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
            }

            // B-520 (W7 — B-412-sicher): ein normaler `NavigationLink` mit Inline-Destination ist
            // vom `.navigationDestination`-Bug (B-412, siehe `SourceManagementSection`-Dokumentation)
            // NICHT betroffen — er trägt selbst keinen `.navigationDestination`-Modifier, sondern
            // registriert sein Ziel direkt an der Zeile. Nur sichtbar, solange diese tvOS wirklich
            // ein lokales Secret braucht (derselbe Zustand wie der Hinweis oben).
            #if os(tvOS)
            if credentialHintMessage != nil {
                Section {
                    NavigationLink {
                        // B-520: `.onDisappear` feuert zuverlässig beim Verlassen
                        // dieses gepushten Ziels — egal ob per Erfolg (`dismiss()` im Empfangs-
                        // Screen selbst), Zurück-Taste oder Fernbedienungs-Menütaste. Lädt danach den
                        // Zugangsdaten-Zustand dieses Formulars neu, damit ein inzwischen
                        // gespeichertes Secret den Hinweis + diesen Link sofort verschwinden lässt
                        // (siehe `reloadCredentialStateAfterPairing`-Dokumentation).
                        CredentialPairingReceiveView()
                            .onDisappear(perform: reloadCredentialStateAfterPairing)
                    } label: {
                        Label("Vom iPhone übertragen", systemImage: "qrcode")
                    }
                }
                .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
            }
            #endif
        }
        // Jede Eingabe-Änderung invalidiert ein vorhandenes Testergebnis — es gilt nicht mehr.
        .onChange(of: kind) { invalidateTestResult() }
        .onChange(of: displayName) { invalidateTestResult() }
        .onChange(of: playlistURL) { invalidateTestResult() }
        .onChange(of: epgOverrideURL) { invalidateTestResult() }
        .onChange(of: serverURL) { invalidateTestResult() }
        .onChange(of: username) { invalidateTestResult() }
        .onChange(of: password) { invalidateTestResult() }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if isSaving {
                    ProgressView()
                } else {
                    Button("Sichern", action: save)
                        .disabled(!isFormValid)
                }
            }
            #if os(iOS)
            .duoVisibilityPriority(.high)
            #endif
        }
        .task { await prefillIfNeeded() }
        // Arbeitsliste PR 4, Punkt 5/T6: die Prüfung hängt an der EINGABE, nicht am Speichern —
        // `.task(id:)` bricht automatisch ab, sobald sich `epgOverrideURL` erneut ändert (Muster
        // `SearchScreen`s Debounce), räumt sich beim Verlassen der View selbst auf und lässt nie
        // ein Ergebnis über eine bereits geschlossene Ansicht laufen (der bisherige unstrukturierte
        // `Task` in `save()` tat genau das im Anlegen-Fall). `epgProbeOutcome` wird bei JEDER
        // Änderung sofort geleert, bevor die 600-ms-Ruhepause beginnt — ein alter Treffer bleibt
        // nie für eine inzwischen geänderte Adresse stehen.
        //
        // PR 5 (ein Mechanismus für zwei Fehlerwege): `.task(id:)` bricht den VORHERGEHENDEN
        // Lauf zwar an, aber kooperativ — der alte Lauf kann nach dem Abbruch noch bis zu dieser
        // Zeile weiterlaufen und `epgProbeOutcome` überschreiben, während der neue Lauf längst
        // wieder bei `nil` steht. Verschärft durch `EPGAddressProbe.probe`, das eine
        // abgebrochene Prüfung selbst als `.unreachable` zurückgibt statt als Abbruch zu markieren
        // — der veraltete Lauf schriebe also eine falsche „unerreichbar"-Behauptung.
        // EIN Guard nach dem Await löst beides: War DIESER Lauf zum Zeitpunkt des Ergebnisses schon
        // abgebrochen, gilt sein Ergebnis nicht — analog `testRunID` in `SourceEditView+Actions`.
        //
        // B-905 PR 6d (E14): Mit dem Freigabeschalter gibt es das Feld nicht mehr; dann läuft keine Probe,
        // das Formular ruft nie eine Adresse ab (`SourceFormLogic.probesLegacyEPGField`).
        .task(id: EPGProbeTaskKey(url: epgOverrideURL, kind: kind)) {
            epgProbeOutcome = nil
            guard SourceFormLogic.probesLegacyEPGField(kind: kind, epgSourcesOffered: epgSourcesOffered) else { return }
            guard (try? await Task.sleep(for: .milliseconds(600))) != nil else { return }
            let outcome = await EPGAddressProbe.live.probe(epgOverrideURL)
            // `nil` heisst ausdruecklich "abgebrochen, kein Befund" — dann
            // bleibt `epgProbeOutcome` auf dem oben geleerten Stand, statt eine Aussage ueber die
            // Erreichbarkeit zu zeigen, die niemand getroffen hat. Der `isCancelled`-Guard bleibt
            // als zweite Absicherung fuer den Fall, dass der Abbruch erst NACH dem Befund kam.
            guard !Task.isCancelled, let outcome else { return }
            epgProbeOutcome = outcome
        }
        .confirmationDialog(
            "Jetzt aktualisieren?",
            isPresented: $isOfferingRefresh,
            titleVisibility: .visible
        ) {
            Button("Jetzt", action: startRefreshAndDismiss)
            Button("Später", role: .cancel) { dismiss() }
        }
    }

    private func sourceForm<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        #if os(tvOS)
        Form(content: content)
            .leinwandFormBackground(colorScheme)
            .settingsContentWidth()
            .navigationTitle(titleText)
            .inlineNavigationTitle()
        #else
        SettingsPageScaffold(title: titleText, content: content)
        #endif
    }

    private func saveErrorRow(_ message: String) -> some View {
        #if os(tvOS)
        Text(message)
            .foregroundStyle(.red)
        #else
        Label {
            Text(message)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
        } icon: {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(DesignTokens.statusRed(for: colorScheme))
        }
        #endif
    }

    private var isKindEditable: Bool {
        if case .add = mode { return true }
        return false
    }

    private var titleText: LocalizedStringKey {
        switch mode {
        case .add: "Quelle hinzufügen"
        case .edit: "Quelle bearbeiten"
        }
    }
}

/// Schlüssel für `.task(id:)` der Speicherprüfung (Punkt 5/T6) — löst zusätzlich zur Adresse auch
/// beim Quelltyp-Wechsel aus (Muster `SearchScreen.SearchTaskKey`), damit ein Wechsel zurück zu
/// `.m3uURL` bei bereits gefüllter Adresse erneut prüft statt beim letzten `nil`-Stand zu bleiben.
private struct EPGProbeTaskKey: Equatable {
    let url: String
    let kind: SourceKind
}

private extension SourceKind {
    var pickerLabel: LocalizedStringKey {
        switch self {
        case .m3uURL: "M3U-Playlist"
        case .xtream: "Xtream"
        case .stalker: "Stalker"
        }
    }
}
