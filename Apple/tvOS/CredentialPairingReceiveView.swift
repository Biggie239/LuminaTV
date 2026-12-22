import SwiftUI
import SwiftData
import CoreImage.CIFilterBuiltins
import IPTVDesignSystem
import IPTVModels
import IPTVSync
import IPTVPairing

/// tvOS-Empfangs-Screen (B-520). `.task(id: generation)`: „Neu anzeigen" (W3) erhöht `generation` und
/// erzeugt dabei ALLES frisch (neues Schlüsselpaar, neue Session, neuer Bonjour-Name) — eine alte
/// Sitzung darf nie mit einem inzwischen ungültigen QR weiterlaufen. Verlässt der Screen die
/// Bildschirmbühne (oder wechselt `generation`), bricht SwiftUI den `.task` automatisch ab — die
/// Cancellation propagiert strukturiert bis in `ReceiverCoordinator`/`NetworkPairingAdvertiser`
/// hinein (deren `onTermination`/`withTaskCancellationHandler` bauen Listener/Verbindung sofort ab,
/// siehe dortige Dokumentation), ohne dass dieser Screen selbst noch aufräumen müsste.
struct CredentialPairingReceiveView: View {
    /// M7-Fix: eine eigene, PAYLOAD-FREIE Sicht auf das Sitzungsergebnis für `@State` — das
    /// Klartext-Secret aus `.succeeded(PairingPayload)` gehört NIE in SwiftUI-`@State` (dort länger
    /// lebendig als nötig, z. B. sichtbar in Instruments-Memory-Dumps). `runSession()` verarbeitet
    /// die Payload rein LOKAL (extrahiert `let payload` aus dem Coordinator-Ergebnis, speichert sie
    /// sofort über `CredentialPairingStore`) und legt nur DIESEN Zustand ohne Payload ab.
    ///
    /// B-520, strukturell: dieser View rendert nur noch den fertigen
    /// `PairingReport` — `.notFullyStored` trägt dessen vier Zählwerte direkt (nicht den ganzen
    /// Report, der bleibt intern), damit hier nichts mehr selbst addiert/klassifiziert wird.
    private enum ReceiveOutcome: Equatable {
        case declined
        case timedOut
        /// F4: eigener Endzustand für Verbindungsfehler (Timeout, Netzwerkfehler etc.) statt eines
        /// separaten `failureMessage`-Kanals NEBEN dem laufenden „Scanne diesen Code…" + QR-Code —
        /// vorher konnten beide gleichzeitig sichtbar sein.
        case connectionFailed
        /// F2: diese Sitzung hat von vornherein nichts zu koppeln — unterscheidet bestätigte
        /// Präsenz von inzwischen gelöschtem oder unlesbarem Ziel.
        case nothingToPair(PairingReceivePlan.EmptyReason)
        case succeeded
        /// B-905 PR 8 (A30): alle Ziele erledigt, mindestens eine EPG-Adresse war während der
        /// offenen Sitzung lokal bereits vorhanden und wurde bewusst nicht überschrieben.
        case alreadyPresent(storedCount: Int, alreadyPresentCount: Int)
        /// Nicht vollständig gespeichert — deckt sowohl „Teilerfolg" als auch „alles fehlgeschlagen"
        /// ab (beide Fälle brauchen laut F1 dieselbe ehrliche Aufschlüsselung, nicht nur den einen
        /// zusammengefassten „alles fehlgeschlagen"-Text von vorher). Die Zählwerte kommen
        /// direkt aus `PairingReport` — ihre Summe ist immer die Gesamtzahl der von dieser Sitzung
        /// benötigten Quellen (`PairingReport`s Invariante).
        case notFullyStored(
            storedCount: Int, alreadyPresentCount: Int,
            storeFailedCount: Int, undeliverableCount: Int, notSentCount: Int
        )
    }

    /// Seitenlänge des QR-Codes im Vollbild.
    private static let qrSide: CGFloat = 360 // raster-ausnahme: QR-Seitenlänge, die Ruhezone ist Teil des Bildes

    var scope: PairingReceiveScope = .all
    var epgSourcesOffered: Bool = EPGSourcesReleaseGate.isOfferedInThisBuild

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.modelContext) private var modelContext
    @Environment(ImportFlowController.self) private var importController
    @Environment(ParentalControlModel.self) private var parentalControl
    @Environment(\.dismiss) private var dismiss
    @Query(sort: [SortDescriptor(\Source.createdAt)]) private var sources: [Source]

    @State private var generation = 0
    @State private var qrImage: Image?
    @State private var outcome: ReceiveOutcome?
    /// B-526-Fix („Avoid popping while presenting the import overlay"): `true` GENAU
    /// zwischen „`.allStored` ist eingetreten" und „das globale Import-Overlay ist wieder
    /// geschlossen". Vorher poppte `apply(_:)` diesen Screen im `.allStored`-Fall per `dismiss()`
    /// SOFORT — im selben Update-Zyklus, in dem `handleSucceededPayload` das Overlay startet
    /// (`importController.start(sources:)`).
    ///
    /// Ursache (am Gerät zweimal bestätigt): Das eigentliche
    /// Problem war NICHT das gleichzeitige Wegnavigieren an sich, sondern dass `apply(_:)` im
    /// selben Zug den einzigen fokussierbaren View dieses Screens löscht (den „Neu anzeigen"-
    /// Button in `statusView`s `case nil`) — die tvOS-Fokus-Engine fährt darauf ein sofortiges
    /// Notfall-Update, findet aber kein Ziel (TabView `.disabled`, dieser Screen jetzt leer, das
    /// Overlay noch bei Alpha ≈ 0 wegen `.transition(.opacity)`/`.animation` in `AppRootView`) und
    /// bleibt dauerhaft fokuslos. Dieser `awaitingImportOverlayDismiss`-Fix bleibt trotzdem
    /// orthogonal richtig (ein ruhigerer Ablauf ohne Pop unter laufender Overlay-Animation) — er
    /// nimmt nur nicht die eigentliche Ursache (Fokus-Anker-Löschung + Alpha-Race). Die behebt
    /// stattdessen `ImportProgressScreen` selbst (siehe dortige `focusedButton`/
    /// `assertFocusUntilBound()`-Doku). Dieser Screen bleibt hier (unsichtbar unter dem Overlay)
    /// stehen und poppt sich erst über `.onChange(of: importController.isPresented)` unten,
    /// NACHDEM die Nutzerin im Overlay „Fertig" gedrückt hat.
    @State private var awaitingImportOverlayDismiss = false

    private var descriptors: [PairingSourceDescriptor] {
        sources.map {
            PairingSourceDescriptor(
                sourceID: $0.id,
                credentialRef: $0.credentialRef,
                kind: PairingSecretValidation.targetKind(for: $0.kind)
            )
        }
    }

    var body: some View {
        VStack(spacing: Spacing.s32) {
            Text("Vom iPhone übertragen")
                .font(TextRole.pageTitle.font)
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
            // F5: der QR-Code darf NUR erscheinen, solange die Sitzung tatsächlich läuft — in
            // jedem Endzustand (`outcome != nil`, egal ob Erfolg, Teilerfolg oder Fehler) ist er ein
            // bereits toter Code, den niemand mehr scannen soll.
            if outcome == nil, let qrImage {
                qrImage
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: Self.qrSide, height: Self.qrSide)
                    .accessibilityLabel(Text("QR-Code zum Koppeln"))
            }
            statusView
        }
        .padding(Spacing.s48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .leinwandScreenBackground(colorScheme)
        .task(id: generation) { await runSession(generation: generation) }
        // B-526-Fix: der EINZIGE Ort, der diesen Screen nach `.allStored` noch poppt — reagiert
        // NUR auf den true→false-Übergang (Overlay hat sich geschlossen), UND nur, während
        // `awaitingImportOverlayDismiss` das aktiv erwartet (kein spurious Dismiss durch ein
        // Overlay, das aus einem völlig anderen Grund kurz auf/zu geht — s. Typ-Doku oben).
        .onChange(of: importController.isPresented) { wasPresented, isPresented in
            guard awaitingImportOverlayDismiss, wasPresented, !isPresented else { return }
            awaitingImportOverlayDismiss = false
            dismiss()
        }
    }

    private func regenerate() {
        outcome = nil
        qrImage = nil
        generation += 1
    }

    /// K3-Fix: `generation` wird als Parameter mitgegeben (vom `.task(id:)`-Aufruf zum Zeitpunkt
    /// des (Neu-)Starts eingefangen) — vorher schrieben `outcome` OHNE Generations-Guard. Nach
    /// „Neu anzeigen" (erhöht `generation`, startet `.task(id:)` neu, der ALTE Task läuft aber
    /// kooperativ noch nach) konnte so ein verspäteter Fehler der ALTEN Sitzung auf dem bereits
    /// FRISCHEN QR-Code landen. Jeder State-Write prüft jetzt `generation == self.generation` UND
    /// `!Task.isCancelled`, bevor er greift (Ausnahme: F8, s. Kommentar dort).
    private func runSession(generation: Int) async {
        let store = CredentialPairingStore(
            container: modelContext.container,
            parental: parentalControl,
            epgSourcesOffered: epgSourcesOffered
        )
        let plan = await store.prepareSession(descriptors: descriptors, scope: scope)
        // F2: nichts zu koppeln — kein QR wird advertised/gezeigt, sofort der ruhige Endzustand.
        // Reiner View-Guard VOR Sitzungsstart, kein Protokoll-Rückkanal nötig (es gibt schlicht
        // keine Sitzung, über die etwas kommuniziert werden müsste).
        guard !plan.isEmpty else {
            guard generation == self.generation, !Task.isCancelled else { return }
            outcome = .nothingToPair(plan.emptyReason)
            return
        }

        let keyPair = PairingCrypto.makeKeyPair()
        let sessionID = UUID()
        let serviceName = "LuminaTV-\(UUID().uuidString.prefix(8))"
        let info = QRHandshakeInfo(version: PairingProtocol.version, receiverPublicKey: keyPair.publicKeyRaw,
                                   serviceName: serviceName, sessionID: sessionID)
        qrImage = Self.renderQRCode(for: info)

        do {
            let channels = try await NetworkPairingAdvertiser().advertise(serviceName: serviceName)
            let result = try await ReceiverCoordinator.run(
                neededSourceIDs: plan.neededSourceIDs, receiver: keyPair, sessionID: sessionID,
                channels: channels,
                deadline: Date().addingTimeInterval(PairingProtocol.sessionDuration) // W3, s. dort
            )
            switch result {
            case .succeeded(let payload):
                // M7: `payload` bleibt eine lokale Variable — verarbeitet und verworfen, NIE in
                // `@State` abgelegt. Siehe `handleSucceededPayload` für den COMMIT-Punkt/F8-Fix.
                await handleSucceededPayload(payload, store: store, plan: plan, generation: generation)
            case .declined:
                guard generation == self.generation, !Task.isCancelled else { return }
                outcome = .declined
            case .timedOut:
                guard generation == self.generation, !Task.isCancelled else { return }
                outcome = .timedOut
            }
        } catch is CancellationError {
            // K3: „Neu anzeigen"/View verlassen brechen den `.task` absichtlich ab — kein
            // Fehlertext für eine selbst ausgelöste Cancellation (vorher schluckte der Catch-all
            // das unehrlich als „Verbindung fehlgeschlagen").
            return
        } catch {
            // F4: eigener Endzustand statt eines separaten `failureMessage`-Kanals — siehe
            // `ReceiveOutcome.connectionFailed`.
            guard generation == self.generation, !Task.isCancelled else { return }
            outcome = .connectionFailed
        }
    }

    /// #5-Fix: Persistieren ist der eigentliche COMMIT-PUNKT der Übertragung — sobald
    /// `ReceiverCoordinator` hier `.succeeded` liefert, hat die Entschlüsselung bereits
    /// stattgefunden und das iPhone meldet der Nutzerin „übertragen".
    ///
    /// F8 (B-520, bewusste kleine Verhaltensänderung): der Import-Start
    /// hängt an `ImportFlowController`, GLOBALEM App-Zustand — nicht an dieser View-Generation. Er
    /// läuft deshalb VOR dem generation-/Cancel-Guard: drückt die Nutzerin exakt in diesem Moment
    /// „Neu anzeigen", darf das bereits erfolgreich gespeicherte Secret trotzdem importiert werden,
    /// statt kommentarlos zu verschwinden (vorher stand dieser Aufruf HINTER dem Guard und wurde in
    /// diesem Fall übersprungen — ein stiller Verlust bereits gespeicherter Secrets). Nur
    /// `outcome`-Setzen und `dismiss()` (in `apply(_:)`) bleiben an die (ggf. inzwischen
    /// überholte) `generation` gebunden, weil sie sichtbare UI DIESER Sitzung sind.
    private func handleSucceededPayload(
        _ payload: PairingPayload, store: CredentialPairingStore, plan: PairingReceivePlan, generation: Int
    ) async {
        // B-906 PR A (Q8, Plan 9b): Die Secrets schreibt der Quellen-Schreibtrichter (Freigabe im Tor).
        // B-905 PR 8: Nur gespeicherte Playlist-Quellen starten den Importer; EPG-Quellen stoßen
        // ihren eigenen Abruf über `EPGSourceActions` an.
        let result = await store.store(payload: payload, descriptors: descriptors, plan: plan)
        if !result.storedPlaylistSourceIDs.isEmpty {
            let container = modelContext.container
            importController.start(sources: snapshots(for: result.storedPlaylistSourceIDs), container: container)
        }
        guard generation == self.generation, !Task.isCancelled else { return }
        apply(result.report)
    }

    /// B-520, strukturell: übersetzt den fertigen `PairingReport` aus
    /// `CredentialPairingStore.store` 1:1 in den sichtbaren Screen-Zustand — reines Rendering, keine
    /// eigene Klassifikation/Arithmetik mehr. Der Import-Start ist NICHT mehr hier (s.
    /// `handleSucceededPayload`), dieser Screen entscheidet nur noch über `outcome` und
    /// `dismiss()`.
    private func apply(_ report: PairingReport) {
        switch report.category {
        case .nothingNeeded:
            outcome = .nothingToPair(.allActive)
        case .allStored:
            if report.alreadyPresentCount > 0 {
                // A30: ruhig „Bereits vorhanden“ ausweisen statt still zu schließen.
                outcome = .alreadyPresent(
                    storedCount: report.storedCount, alreadyPresentCount: report.alreadyPresentCount
                )
            } else {
                outcome = .succeeded
                if importController.isPresented {
                    awaitingImportOverlayDismiss = true
                } else {
                    dismiss()
                }
            }
        case .partial, .allFailed:
            outcome = .notFullyStored(
                storedCount: report.storedCount, alreadyPresentCount: report.alreadyPresentCount,
                storeFailedCount: report.storeFailedCount, undeliverableCount: report.undeliverableCount,
                notSentCount: report.notSentCount
            )
        }
    }

    /// Reduziert den `@Query`-Treffer `sources` auf die per `sourceID` erfolgreich gespeicherten
    /// Einträge und wandelt sie in payload-freie `SourceSnapshot`s für den Importer um.
    ///
    /// B-520 (dieselbe Fundklasse wie `PairingInventory.
    /// authoritativeRefs`): `sources` kann laut Architecture-Regel 5 (kein `@Attribute(.unique)`,
    /// additive CloudKit-Schemas) strukturell Duplikat-`id`s enthalten — ohne Dedupe würde ein
    /// Duplikat-Deskriptor hier ZWEI Snapshots derselben Quelle liefern und potenziell doppelt in den
    /// Katalog importiert werden. Erster-gewinnt, konsistent zur `createdAt`-Sortierung von `sources`.
    private func snapshots(for sourceIDs: [UUID]) -> [SourceSnapshot] {
        var seenIDs = Set<UUID>()
        return sources
            .filter { sourceIDs.contains($0.id) && seenIDs.insert($0.id).inserted }
            .map { SourceSnapshot(copying: $0) }
    }

    /// CoreImage-QR mit Fehlerkorrektur-Level „M" (O6: robust gegen leichte Verdeckung/Winkel bei
    /// gutem Kontrast, ohne den Code wie Level „H" unnötig dicht zu machen).
    private static func renderQRCode(for info: QRHandshakeInfo) -> Image? {
        guard let text = try? info.encodedString(), let payload = text.data(using: .utf8) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = payload
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return Image(decorative: cgImage, scale: 1)
    }
}

// Statuszeilen in einer Erweiterung (SwiftLint zählt `type_body_length` je Erweiterung).
extension CredentialPairingReceiveView {
    /// Statuszeile: Zeichen und Text, neutral; nur ein echter Fehler färbt das Zeichen in Statusrot.
    private func statusTitle(_ text: Text, symbol: String, isError: Bool = false) -> some View {
        TVStatusLabel(text: text, symbol: symbol, isError: isError)
            .font(TextRole.rowTitle.font)
            .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
    }

    /// Erklärtext unter der Statuszeile.
    private func statusDetail(_ text: Text) -> some View {
        text
            .font(TextRole.body.font)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
    }

    /// „Neu anzeigen“ als neutraler Dialogknopf (E8, S4): Er bleibt in jedem Zustand ohne Ergebnis auf der Seite
    /// und ist damit der Fokus-Anker nach `regenerate()`.
    private var regenerateButton: some View {
        DialogButtonStack {
            Button(action: regenerate) {
                DialogButtonLabel(title: "Neu anzeigen")
            }
            .dialogButtonStyle()
        }
    }

    private var doneButton: some View {
        DialogButtonStack {
            Button { dismiss() } label: {
                DialogButtonLabel(title: "Fertig")
            }
            .dialogButtonStyle()
        }
    }

    @ViewBuilder
    private var statusView: some View {
        switch outcome {
        case nil:
            // B-520, W3 „Neu anzeigen während verbunden": „Neu anzeigen" MUSS auch
            // bei laufender Sitzung erreichbar sein. Sonst gibt es, solange ein iPhone verbunden ist
            // oder im Bestätigungsdialog wartet (`outcome` noch `nil`), keinen Weg, den advertisen
            // Bonjour-Dienst / das Schlüsselpaar / die Session zu invalidieren, bevor der Peer
            // ablehnt oder die Deadline (`PairingProtocol.sessionDuration`) abläuft. `regenerate()`
            // erhöht `generation` → der laufende `.task` wird abgebrochen (Advertiser/Session bauen
            // strukturiert ab) und ein frischer Code/Schlüssel/Session-Name entsteht.
            VStack(spacing: Spacing.s12) {
                statusDetail(Text("Scanne diesen Code mit LuminaTV auf deinem iPhone."))
                regenerateButton
            }
        case .nothingToPair(let reason):
            // F2: kein QR wurde je angezeigt — zutreffender Grund statt pauschaler „bereits vorhanden“-Meldung.
            VStack(spacing: Spacing.s12) {
                switch reason {
                case .epgAlreadyPresent:
                    statusTitle(Text("Die Adresse ist bereits vorhanden."), symbol: "checkmark.circle")
                case .epgGone:
                    statusTitle(Text("Diese Quelle gibt es nicht mehr."), symbol: "info.circle")
                case .epgUnreadable:
                    statusTitle(
                        Text("Der Schlüsselbund ist gerade nicht lesbar."), symbol: "exclamationmark.triangle",
                        isError: true
                    )
                case .allActive, .none:
                    statusTitle(Text("Alle Quellen sind bereits aktiviert."), symbol: "checkmark.circle")
                }
                doneButton
            }
        case .declined:
            // W5: sauberes Ende statt Timeout-Warten nach Ablehnung am iPhone.
            VStack(spacing: Spacing.s12) {
                statusTitle(Text("Am iPhone abgebrochen"), symbol: "xmark.circle")
                regenerateButton
            }
        case .timedOut:
            VStack(spacing: Spacing.s12) {
                statusTitle(Text("Code abgelaufen"), symbol: "clock")
                regenerateButton
            }
        case .connectionFailed:
            // F4: eigener Endzustand statt eines separaten `failureMessage`-Textkanals NEBEN dem
            // (jetzt durch F5 ohnehin ausgeblendeten) laufenden QR-Zustand.
            VStack(spacing: Spacing.s12) {
                statusTitle(Text("Verbindung fehlgeschlagen"), symbol: "wifi.exclamationmark", isError: true)
                statusDetail(Text("Bitte im selben WLAN erneut versuchen."))
                regenerateButton
            }
        case .succeeded:
            statusTitle(Text("Quellen aktiviert"), symbol: "checkmark.circle")
        case .alreadyPresent(let storedCount, let alreadyPresentCount):
            VStack(spacing: Spacing.s12) {
                statusTitle(
                    Text(storedCount > 0 ? "Quellen aktiviert" : "Bereits vorhanden"),
                    symbol: storedCount > 0 ? "checkmark.circle" : "info.circle"
                )
                if storedCount > 0 {
                    statusDetail(Text("Die übrigen Adressen waren auf diesem Apple TV bereits vorhanden."))
                } else if alreadyPresentCount > 1 {
                    statusDetail(Text("Alle Adressen waren auf diesem Apple TV bereits vorhanden."))
                } else {
                    statusDetail(Text("Die Adresse war auf diesem Apple TV bereits vorhanden."))
                }
                doneButton
            }
        case .notFullyStored(
            let storedCount, let alreadyPresentCount,
            let storeFailedCount, let undeliverableCount, let notSentCount
        ):
            let total = storedCount + alreadyPresentCount + storeFailedCount + undeliverableCount + notSentCount
            let resolvedCount = storedCount + alreadyPresentCount
            let unstorable = storeFailedCount + undeliverableCount
            VStack(spacing: Spacing.s12) {
                statusTitle(
                    Text(resolvedCount > 0 ? "Teilweise übertragen" : "Nichts übertragen"),
                    symbol: resolvedCount > 0 ? "exclamationmark.circle" : "xmark.circle",
                    isError: resolvedCount == 0
                )
                statusDetail(Text("\(storedCount.formatted()) von \(String(CountedText.sources(total))) aktiviert."))
                if alreadyPresentCount > 0 {
                    statusDetail(Text("Bereits vorhanden: \(alreadyPresentCount.formatted())"))
                }
                if unstorable > 0, notSentCount > 0 {
                    statusDetail(Text("""
                        Ein Teil konnte auf diesem Apple TV nicht gespeichert werden, ein anderer \
                        Teil wurde vom iPhone nicht gesendet. Auf dem iPhone hinzufügen und erneut \
                        koppeln.
                        """))
                } else if unstorable > 0 {
                    statusDetail(Text("Die übrigen konnten auf diesem Apple TV nicht gespeichert werden."))
                } else {
                    statusDetail(Text(
                        "Für die übrigen fehlen die Zugangsdaten noch. Auf dem iPhone hinzufügen und erneut koppeln."
                    ))
                }
                if resolvedCount > 0 {
                    doneButton
                } else {
                    regenerateButton
                }
            }
        }
    }
}
