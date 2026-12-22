import SwiftUI
import SwiftData
import UIKit
import IPTVDesignSystem
import IPTVModels
import IPTVSync
import IPTVPairing

/// iOS-Sender-Seite der lokalen QR-Kopplung (B-520, Task 8): scannt den auf der Apple TV gezeigten
/// QR-Code, verbindet sich lokal, zeigt zur Bestätigung, welche Quellen übertragen würden, und
/// sendet die Zugangsdaten erst nach Zustimmung verschlüsselt. Reine Zuordnungs-/Protokolllogik ist
/// bereits über `PairingInventory`/`SenderCoordinator` (Tasks 4/5) unit-getestet — dieser Screen ist
/// bewusst dünnes Glue zwischen `@Query`, VisionKit und `IPTVPairing`.
struct CredentialPairingScanView: View {
    /// K1-Fix: vorher lose `@State`-Flags (`scannedInfo`/`resultMessage`/`errorMessage`), die sich
    /// widersprüchlich überlagern konnten — `scannedInfo` wurde nach Erfolg nie zurückgesetzt, ein
    /// dauerhafter „Verbinde…"-Spinner blieb NEBEN dem Erfolgstext stehen. Ein Phasen-Enum macht
    /// den Bildschirm-Zustand exklusiv und exhaustiv.
    enum Phase: Equatable {
        case scanning
        case connecting(serviceName: String)
        case confirming(sourceIDs: [UUID])
        /// Nicht-präsentierender Übergang nach jeder Bestätigungs-Auflösung.
        case sending
        case done(count: Int)
        case declined
        case failed(String)
    }

    var epgSourcesOffered: Bool = EPGSourcesReleaseGate.isOfferedInThisBuild

    @Environment(\.modelContext) private var modelContext
    /// B-953: Gesendet wird nur, solange das Tor „Quellen“ beim Bestätigen offen ist (`PairingSendPermission`).
    @Environment(ParentalControlModel.self) private var parentalControl
    @Environment(\.openURL) var openURL
    @Environment(\.scenePhase) private var scenePhase
    /// B-571: Schließt die gesamte Übertragungsstrecke nach Erfolg (siehe Draft-Destination unten).
    @Environment(\.dismiss) private var dismiss
    /// B-570: CINÉ-Farbwelt in Hell und Dunkel.
    @Environment(\.colorScheme) var colorScheme
    @Query(sort: [SortDescriptor(\Source.createdAt)]) private var sources: [Source]

    @State var phase: Phase = .scanning
    /// Stabile Identität für `.task(id:)` GENAU EINES Pairing-Versuchs — bewusst getrennt von
    /// `phase` (das sich WÄHREND desselben Versuchs mehrfach ändert: `.connecting` → `.confirming`
    /// → `.done`/`.declined`/`.failed`; ein `.task(id: phase)` würde den laufenden Versuch bei
    /// jeder dieser Übergänge fälschlich abbrechen und neu starten).
    @State private var scannedInfo: QRHandshakeInfo?
    /// B-525 Task 6 (additiv): gescannter Draft-QR (v2) — separat von `scannedInfo` (v1), damit
    /// beide Pfade sich nie gegenseitig auslösen. Treibt die lokale Push-Destination unten.
    @State private var draftInfo: QRHandshakeInfo?
    /// W5-Fix: hält den cancellation-sicheren Halter der laufenden Nutzer-Bestätigung. Ein Button-
    /// Tap oder ein System-Dismiss des Dialogs laufen über `resolveConfirmation(_:)`; eine
    /// Task-Cancellation läuft direkt über `ConfirmationCancellation.cancel()` (s. dort). Der
    /// Nil-Check in `resolveConfirmation` verhindert einen zweiten Aufruf auf demselben Halter —
    /// `ConfirmationCancellation` selbst ist zusätzlich intern gegen ein doppeltes `resume` auf der
    /// Continuation abgesichert.
    @State private var pendingConfirmation: ConfirmationCancellation?
    /// W1-a-Fix: `nil` = Kamera-Berechtigung wird gerade geprüft/angefragt (zeigt einen
    /// Ladezustand statt einer Sackgasse). Muss in `@State` liegen — vorher wurde
    /// `QRScannerRepresentable.currentAvailability` synchron und OHNE State-Abhängigkeit direkt im
    /// `body` gelesen; beantwortete die Nutzerin den System-Prompt mit „Nicht erlauben", rendete
    /// nichts neu (schwarzer Sucher, kein Hinweis), weil SwiftUI von dieser Änderung nichts wusste.
    @State var cameraAvailability: QRScannerRepresentable.Availability?
    /// Nutzlastfreie Namen des laufenden Sendestands (M7: keine Secrets in `@State`; ein Stand für Dialog & Send).
    @State private var senderDisplayEntries: [EPGPairingSenderDisplayEntry] = []

    var body: some View {
        // B-570 (Geräteabnahme 2026-07-23): CINÉ-Fläche statt System-Hintergrund — der Screen wirkte
        // vorher wie ein ungestalteter Zwischenbildschirm. Bausteine in
        // `CredentialPairingScanView+Design.swift`; das Live-Kamerabild bleibt unverfälscht.
        ZStack {
            DesignTokens.background(for: colorScheme)
                .ignoresSafeArea()

            // Bei großen Dynamic-Type-Stufen kann der quadratische Sucher samt
            // mehrzeiligem Titel und Anleitung — oder eine Status-Karte mit langem Fehlertext plus
            // Aktion — höher werden als der sichtbare Bereich. Ohne Scroll-Container wurde der
            // Überhang oben und unten abgeschnitten, im schlimmsten Fall bis zur Unerreichbarkeit
            // von „Erneut scannen"/„Einstellungen öffnen".
            //
            // `minHeight: proxy.size.height` erhält die vertikale Zentrierung, solange der Inhalt
            // passt, und lässt ihn erst darüber hinaus scrollen; der Hintergrund bleibt fest hinter
            // dem Scroll-Bereich.
            GeometryReader { proxy in
                ScrollView {
                    content
                        .padding(.vertical, Spacing.s20)
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height, alignment: .center)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Auf Apple TV übertragen")
        .inlineNavigationTitle()
        .confirmationDialog(
            "Zugangsdaten senden?",
            isPresented: Binding(
                get: {
                    if case .confirming = phase { return true }
                    return false
                },
                set: { isPresented in
                    // System-Dismiss (Tippen außerhalb/Swipe) OHNE expliziten Button-Tap zählt als
                    // Ablehnung — `resolveConfirmation` ist bewusst der EINZIGE Ort, der die
                    // Continuation bedient (Button-Taps unten rufen dieselbe Methode).
                    guard !isPresented else { return }
                    resolveConfirmation(false)
                }
            )
        ) {
            Button("Senden") { resolveConfirmation(true) }
            Button("Abbrechen", role: .cancel) { resolveConfirmation(false) }
        } message: {
            Text(confirmationSourceNames)
        }
        // W5-Fix: `.task(id:)` statt eines unstrukturierten `Task { }` — SwiftUI bricht diesen Task
        // automatisch ab, sobald die View verschwindet ODER `scannedInfo` sich ändert (neuer Scan).
        // `confirmTransfer(sourceIDs:)` reagiert auf genau diese Cancellation und schließt eine noch
        // offene Bestätigungs-Continuation sauber mit `false` ab, statt sie für immer hängen zu
        // lassen ("leaked its continuation").
        .task(id: scannedInfo) {
            guard let scannedInfo else { return }
            await pair(with: scannedInfo)
        }
        // W1-a-Fix: läuft genau einmal je View-Erscheinen (kein `id:` nötig — die Kamera-
        // Berechtigung ändert sich nicht durch einen erneuten Scan-Versuch) und fragt bei
        // `.notDetermined` aktiv den System-Prompt an, statt sich auf `startScanning()` zu
        // verlassen.
        .task {
            cameraAvailability = await QRScannerRepresentable.resolveAvailability()
        }
        // Das bloße Erteilen der Kamera-Berechtigung in den
        // Einstellungen (`permissionDeniedView`s „Einstellungen öffnen") aktualisiert diese bereits
        // gemountete View NICHT von selbst — `cameraAvailability` wurde nur EINMALIG oben aufgelöst.
        // `.task(id: scenePhase)` (strukturiert, kein loser `Task { }`) läuft bei jeder
        // Szenen-Phasen-Änderung neu an; der Guard beschränkt die Neuauswertung auf „zurück im
        // Vordergrund NACH vorher verweigerter Berechtigung" — sonst No-op, also kein doppelter Prompt.
        .task(id: scenePhase) {
            guard scenePhase == .active, cameraAvailability == .permissionDenied else { return }
            cameraAvailability = await QRScannerRepresentable.resolveAvailability()
        }
        // B-525 Task 6 (additiv): eigene, lokale Push-Destination für Draft-QRs (v2) — separat vom
        // v1-`.task(id: scannedInfo)` oben, KEIN gemeinsamer Zustand zwischen beiden Pfaden.
        // `isPresented`-Form statt `.navigationDestination(item:)`, weil `QRHandshakeInfo`
        // (Package) bewusst nicht extra für diese eine UI-Stelle `Hashable`/`Identifiable` gemacht
        // wird. Beim Zurücknavigieren (Pop) setzt der `set`-Zweig `phase` zurück auf `.scanning` —
        // die Kamera nimmt den Sucher wieder auf, bereit für einen erneuten Scan.
        .navigationDestination(isPresented: Binding(
            get: { draftInfo != nil },
            set: { isPresented in
                guard !isPresented else { return }
                draftInfo = nil
                phase = .scanning
            }
        )) {
            if let draftInfo, draftInfo.version == PairingProtocol.keyVersion {
                // B-909 PR 4: Schlüssel-Sitzung (QR-Fassung 3) — der MDBList-Schlüssel statt einer Quelle.
                CredentialPairingSendKeyView(info: draftInfo) { dismiss() }
            } else if let draftInfo {
                // B-571: Nach erfolgreicher Übertragung schließt sich DIESER Screen — der gepushte
                // Sendescreen verschwindet dadurch mit, die Kamerasitzung wird abgebaut
                // (`QRScannerRepresentable.dismantleUIViewController` stoppt sie explizit) und die
                // Nutzerin landet direkt wieder in den Einstellungen. Vorher poppte nur der
                // Sendescreen und gab den Blick auf den weiterhin aktiven Sucher frei, sodass
                // versehentlich erneut gescannt werden konnte.
                CredentialPairingSendDraftView(info: draftInfo) { dismiss() }
            }
        }
    }

    /// B-570: Jede Nicht-Scan-Phase läuft über dieselbe `ScannerStatusCard` — einheitlicher
    /// Rhythmus aus Symbol, Titel, Erklärung und Aktion statt der früheren nackten
    /// `ProgressView`/`Text`-Stapel. Ablauf und Zustände selbst sind unverändert.
    @ViewBuilder
    private var content: some View {
        switch phase {
        case .scanning:
            scanningContent
        case .connecting(let serviceName):
            ScannerStatusCard(
                symbol: "antenna.radiowaves.left.and.right",
                showsSpinner: true,
                title: "Verbinde mit Apple TV",
                message: serviceName
            ) { EmptyView() }
        case .confirming:
            ScannerStatusCard(
                symbol: "hourglass",
                showsSpinner: true,
                title: "Warte auf Bestätigung"
            ) {
                // B-531-Fix: sichtbare Abbrechen-Aktion NEBEN dem `.confirmationDialog` unten
                // (derselbe `resolveConfirmation(false)`-Pfad) — sonst kein Weg, gezielt abzulehnen.
                Button(role: .cancel) { resolveConfirmation(false) } label: {
                    DialogButtonLabel(title: "Abbrechen")
                }
                .dialogButtonStyle(onCard: true)
            }
        case .sending:
            ScannerStatusCard(symbol: "paperplane.fill", showsSpinner: true, title: "Wird übertragen") {
                EmptyView()
            }
        case .done(let count) where count == 0:
            // #6-Fix: „Nichts zu übertragen." war bisher eine Sackgasse ohne Weg
            // zurück — anders als bei `.declined`/`.failed` gab es keinen Button, obwohl die
            // Nutzerin z. B. mit dem falschen iPhone-Gerät ausgewählt haben könnte.
            ScannerStatusCard(
                symbol: "tray",
                title: "Nichts zu übertragen",
                message: Self.doneMessage(count: count)
            ) {
                rescanButton
            }
        case .done(let count):
            ScannerStatusCard(
                symbol: "checkmark",
                symbolColor: DesignTokens.primaryText(for: colorScheme),
                title: "Übertragen",
                message: Self.doneMessage(count: count)
            ) { EmptyView() }
        case .declined:
            ScannerStatusCard(symbol: "xmark", title: "Übertragung abgebrochen") {
                rescanButton
            }
        case .failed(let message):
            ScannerStatusCard(
                symbol: "exclamationmark.triangle.fill",
                symbolColor: DesignTokens.statusRed(for: colorScheme),
                title: "Übertragung fehlgeschlagen",
                message: message
            ) {
                rescanButton
            }
        }
    }

    private var rescanButton: some View {
        Button(action: resetToScanning) { DialogButtonLabel(title: "Erneut scannen") }
            .dialogButtonStyle(onCard: true)
    }

    /// W1-a-Fix: `QRScannerRepresentable.resolveAvailability()` trennt Hardware-Unterstützung von
    /// Berechtigung UND fragt bei `.notDetermined` aktiv den System-Prompt an (s. `@State`-Doku
    /// oben) — solange das Ergebnis noch aussteht (`nil`, allererster Aufruf/Prompt offen), zeigt
    /// dieser Screen einen Ladezustand statt einer Sackgasse.
    private var confirmationSourceNames: String {
        guard case .confirming(let ids) = phase else { return "" }
        let names = EPGPairingSenderInventory.confirmationNames(for: ids, from: senderDisplayEntries)
        return names.formatted(.list(type: .and))
    }

    func handleScan(_ payload: String) {
        // M4-Fix: Re-Entry-Guard — VisionKits `didAdd` kann für denselben (oder einen neu
        // erkannten) Barcode mehrfach FEUERN, bevor die View auf eine andere Phase wechselt. Ohne
        // diesen Guard startete jeder zusätzliche Aufruf einen weiteren, parallelen `pair`-Versuch
        // mit eigener Verbindung.
        guard case .scanning = phase else { return }
        do {
            // B-525 Task 6 (additiv): akzeptiert zusätzlich Draft-QRs (v2) — der v1-Aufruf
            // (`PairingProtocol.version` als einziges Element) bleibt für den klassischen Pfad
            // unten unverändert das, was ein alter Client ohnehin täte (Default-Parameter).
            // B-909 PR 4: zusätzlich Fassung 3 (Schlüssel-Sitzung). Ein iPhone der Vorgängerfassung kennt sie nicht
            // und zeigt dafür unten den Hinweis „LuminaTV auf beiden Geräten aktualisieren“.
            let info = try QRHandshakeInfo.decoded(
                from: payload, acceptedVersions: PairingProtocol.scannableVersions
            )
            phase = .connecting(serviceName: info.serviceName)
            if info.version == PairingProtocol.draftVersion || info.version == PairingProtocol.keyVersion {
                // Verzweigt in die neue Sendeseite — der v1-Pfad (`scannedInfo`/`.task(id:)`/
                // `pair(with:)`) bleibt für `PairingProtocol.version` komplett unangetastet.
                draftInfo = info
            } else {
                scannedInfo = info // Löst `.task(id:)` aus.
            }
        } catch PairingDecodingError.unsupportedVersion {
            // O5: Versions-Mismatch zwischen den Geräten — kein technischer Fehlertext.
            phase = .failed(String(localized: "LuminaTV auf beiden Geräten aktualisieren."))
        } catch {
            phase = .failed(String(localized: "Ungültiger Code — bitte erneut scannen."))
        }
    }

    private func resetToScanning() {
        phase = .scanning
        scannedInfo = nil
        draftInfo = nil
        senderDisplayEntries = []
    }

    /// Bedient den aktuellen `ConfirmationCancellation`-Halter (Button-Tap, Dialog-System-Dismiss).
    /// Der Nil-Check verhindert einen zweiten Aufruf auf demselben Halter (ein Button-Tap löst
    /// zusätzlich den `isPresented`-Dismiss der Dialog-Binding aus) — `resume(_:)` selbst ist
    /// zusätzlich Lock-geschützt gegen ein doppeltes `resume` auf der Continuation.
    private func resolveConfirmation(_ confirmed: Bool) {
        guard let pendingConfirmation else { return }
        self.pendingConfirmation = nil
        pendingConfirmation.resume(confirmed)
    }

    /// W5-Fix: wartet auf die Nutzer-Bestätigung, reagiert aber auch auf eine Cancellation des
    /// umgebenden `.task(id:)` — sonst bliebe die Continuation unbedient ("leaked continuation").
    /// B-520/B-531: übersetzt `ConfirmationResolution.cancelled` in einen GEWORFENEN
    /// `CancellationError` statt in `.declined` (volle Begründung: `ConfirmationCancellation`-Doku,
    /// `IPTVPairing`) — `pair(with:)`s Catch-Zweig behandelt das bereits silent.
    private func confirmTransfer(sourceIDs: [UUID]) async throws -> Bool {
        let cancellation = ConfirmationCancellation()
        let resolution = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<ConfirmationResolution, Never>) in
                phase = .confirming(sourceIDs: sourceIDs)
                pendingConfirmation = cancellation
                cancellation.register(continuation)
            }
        } onCancel: {
            // `onCancel` kann potenziell NICHT-isoliert und vor/nach der Registrierung feuern —
            // `cancellation` ist deshalb ein eigener `@unchecked Sendable`-Halter mit eigenem Lock
            // statt eines direkten Zugriffs auf MainActor-isoliertes `@State`.
            cancellation.cancel()
        }
        // `.confirming` HIER SOFORT verlassen — sonst könnte der Dialog (dessen
        // `isPresented` allein auf `phase == .confirming` beruht) während des folgenden Netz-Schritts
        // mit `pendingConfirmation == nil` erneut erscheinen (No-op-Buttons). `pair(with:)`s Endphasen
        // überschreiben `.sending` gleich danach; bei `cancelled` bleibt es dabei.
        phase = .sending
        switch resolution {
        case .confirmed:
            // B-953: Sperrte das Tor zwischen Dialog und Bestätigung (Hintergrund), wird nichts gesendet; still wie ein Abbruch.
            guard PairingSendPermission.permitsSend(parentalControl.gate(for: .sourceManagement)) else {
                throw CancellationError()
            }
            return true
        case .declined: return false
        case .cancelled: throw CancellationError()
        }
    }

    private func pair(with info: QRHandshakeInfo) async {
        let addSourceService = AddSourceService(
            repository: SourceRepository.make(modelContainer: modelContext.container),
            store: SourceCredentialStore.live()
        )
        let snapshot = EPGPairingSenderInventory.buildSnapshot(
            sources: sources,
            loadPlaylistSecret: { try? addSourceService.loadSecret(credentialRef: $0) },
            epgSourcesOffered: epgSourcesOffered,
            fetchEPGChanges: { (try? modelContext.fetch(FetchDescriptor<EPGSourceChange>())) ?? [] }
        )
        senderDisplayEntries = snapshot.displayEntries
        defer { senderDisplayEntries = [] }
        let available = snapshot.availableSecrets
        do {
            // `connect(to:)` kennt selbst keinen Timeout (ohne `PairingTimeout` hier bliebe
            // „Verbinde…" ewig stehen) — `SenderCoordinator.run` bringt symmetrisch sein eigenes
            // `handshakeTimeout` für die erste `.need`-Nachricht mit (s. dort). Die anschließende
            // Nutzer-Bestätigung wartet danach bewusst NICHT mehr auf ein kurzes Zeitlimit, sondern
            // nur noch bis zur TV-Gesamt-Deadline bzw. bis der Kanal endet (`.expired`-Fall unten,
            // volle Race-Begründung: `SenderCoordinator.run`-Doku).
            let channel = try await PairingTimeout.run(seconds: 20) {
                try await NetworkPairingTransport().connect(to: info)
            }
            let outcome = try await SenderCoordinator.run(
                info: info, availableSecrets: available, channel: channel,
                handoffGate: PairingSendPermission.handoffGate(parentalControl)
            ) { sourceIDs in
                // `try` weitergereicht — `confirmTransfer` wirft statt `.declined` vorzutäuschen.
                try await confirmTransfer(sourceIDs: sourceIDs)
            }
            // K2: die drei Ausgänge sind jetzt unterscheidbar — vorher meldete auch ein bewusstes
            // „Abbrechen" fälschlich „Nichts zu übertragen."
            switch outcome {
            case .sent(let ids):
                phase = .done(count: ids.count)
            case .declined:
                phase = .declined
            case .nothingToSend:
                phase = .done(count: 0)
            case .expired:
                // B-520, STRUKTURELL: TV-Verbindung während der Bestätigung beendet — s.
                // `SenderOutcome.expired`-Doku. Kein neuer `Phase`-Fall nötig (Dialog schließt sich
                // bereits selbst); Textstil analog zu `.sessionMismatch` unten.
                phase = .failed(String(localized:
                    "Code abgelaufen — auf der Apple TV neu anzeigen und erneut scannen."
                ))
                scannedInfo = nil // erneutes Scannen erlauben
            }
        } catch {
            // Die Fehler→Text-Zuordnung lebt jetzt in `failureMessage(for:)`
            // (analog zu `doneMessage(count:)` unten) — die einzelnen Fälle wuchsen hier bis über
            // SwiftLints `function_body_length`-Grenze; die Auslagerung bündelt sie zudem an einer
            // Stelle statt sie über eine wachsende Catch-Kette zu verteilen. `nil` bedeutet: Task
            // wurde absichtlich abgebrochen (Cancellation, W5) — kein Fehlertext, View existiert zu
            // diesem Zeitpunkt ggf. nicht mehr sichtbar.
            guard let message = Self.failureMessage(for: error) else { return }
            phase = .failed(message)
            scannedInfo = nil // erneutes Scannen erlauben
        }
    }
}

// Fehler-/Erfolgstexte (`failureMessage(for:)`/`doneMessage(count:)`) leben in
// `CredentialPairingScanView+Messages.swift` (eigene Datei, file_length-Aufteilung — B-525 Task 6
// hat diese Datei über die Grenze gebracht, reine strukturelle Verschiebung).

/// B-953: Die Übertragung von Zugangsdaten und Schlüssel liegt im Bereich „Quellen“. Gesendet wird nur, wenn
/// dessen Tor **an der Sendestelle** offen ist, nicht nur beim Öffnen des Scanners: Sperrt die Sitzung dazwischen
/// (Hintergrund), räumt der Mehr-Tab die Strecke zwar ab, eine schon gegebene Bestätigung darf aber nicht mehr senden.
enum PairingSendPermission {
    static func permitsSend(_ gate: ParentalSettingsGate) -> Bool { gate == .open }

    /// Die Freigabe für `SenderCoordinator` (`handoffGate`): liest den Torzustand auf dem Hauptakteur **im selben
    /// Schritt** wie die Einreichung des versiegelten Frames beim Transport.
    static func handoffGate(_ model: ParentalControlModel) -> PairingHandoffGate {
        PairingHandoffGate { permitsSend(model.gate(for: .sourceManagement)) }
    }
}
