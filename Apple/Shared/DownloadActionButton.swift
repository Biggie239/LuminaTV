import IPTVModels
import IPTVSync
import SwiftUI
import IPTVDownloads

/// **Der sichtbare Download-Fortschritt, wie ihn die Ansichten erreichen** (B-678).
///
/// Über die Umgebung und nicht über einen direkten Zugriff auf den Download-Dienst, weil dieser
/// Knopf in `Apple/Shared` liegt und **auch von tvOS übersetzt wird** — Downloads gibt es dort
/// nicht. Der Typ selbst kommt aus dem Paket und ist überall verfügbar; nur das Exemplar ist
/// iOS-eigen. Auf tvOS bleibt der Wert `nil`, und die Vorrangregel antwortet mit dem gespeicherten
/// Stand.
///
/// Die Alternative wären `#if os(iOS)`-Weichen an jeder Aufrufstelle — genau das, was die Doku von
/// `DownloadUIController` als Grund für dessen Existenz nennt. Der Eintrag wohnt hier statt in
/// einer eigenen Datei, weil eine neue Datei einen Projekt-Neuaufbau samt Pod-Integration
/// verlangte; dafür ist ein Umgebungsschlüssel zu wenig Anlass.
extension EnvironmentValues {
    @Entry var downloadLiveProgress: DownloadLiveProgress?
}

/// Was ein Tap auf den Download-Knopf bedeutet.
enum DownloadAction: Sendable, Equatable {
    case start
    case cancel
    case retry
    case remove
}

/// Der Download-Knopf an einer Detailseite (B-624, PR 5).
///
/// **Ein Knopf, dessen Bedeutung am Zustand hängt** — und genau ein VoiceOver-Element: Label,
/// Symbol und Fortschritt gehören zusammen. Drei getrennte Elemente ließen die Ansage in
/// Bruchstücke zerfallen („Pfeil nach unten", „42 Prozent", „Herunterladen"), aus denen niemand
/// den Zustand zusammensetzt.
///
/// Die Texte kommen aus `DownloadStatusPresentation` — dieselbe Quelle wie die Zeile in der
/// Downloads-Liste. Zwei getrennte Formulierungen derselben Sache liefen unweigerlich
/// auseinander.
struct DownloadActionButton: View {

    /// Darstellung — dem Muster von `DetailFavoriteToggle.Style` nachgebaut.
    ///
    /// `.bordered` ist die Pille in Inhaltsflächen. `.toolbarIcon` gehört in die Navigationsleiste
    /// und trägt dort **die Zustandsfarbe im Symbol** statt in einer Fläche: Neben dem
    /// Favoriten-Stern, der genau so arbeitet (gefüllt und gelb, wenn gemerkt), wäre eine
    /// umrandete Pille ein Fremdkörper.
    enum Style {
        case bordered
        case toolbarIcon
    }

    let snapshot: DownloadSnapshot?
    let networkClass: DownloadNetworkClass?
    var allowsNewAttempt = true
    var style: Style = .bordered
    let action: (DownloadAction) -> Void

    @State private var isConfirmingRemoval = false

    var body: some View {
        styledButton
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(spokenLabel))
            .accessibilityHint(Text(spokenHint))
            // Entfernen liegt bewusst im Kontextmenü, nicht als zweiter Knopf: Auf einer
            // Detailseite ist Herunterladen die Hauptsache; ein gleichwertiger Löschknopf daneben
            // lädt zum versehentlichen Tippen ein.
            .contextMenu {
                if snapshot != nil {
                    Button(role: .destructive) { isConfirmingRemoval = true } label: {
                        Label("Download entfernen", systemImage: "trash")
                    }
                }
            }
            .confirmationDialog(
                "Download entfernen?",
                isPresented: $isConfirmingRemoval,
                titleVisibility: .visible
            ) {
                Button("Entfernen", role: .destructive) { action(.remove) }
                Button("Abbrechen", role: .cancel) {}
            } message: {
                Text("Die Datei wird von diesem Gerät gelöscht. Zum Offline-Schauen musst du sie erneut laden.")
            }
    }

    @ViewBuilder
    private var styledButton: some View {
        switch style {
        case .bordered:
            baseButton
                .buttonStyle(.bordered)
                .tint(tint)
        case .toolbarIcon:
            // Farbe am Symbol, nicht an einer Fläche — und die Beschriftung entfällt, weil in der
            // Leiste kein Text steht. Die gesprochene Fassung trägt sie unverändert weiter.
            baseButton
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                // DES-0011: Ohne Download-Zustand neutral wie der Favorit daneben; Zustandsfarben
                // (läuft, fertig, wartet, Fehler) bleiben, weil sie einen Zustand tragen.
                .foregroundStyle(rowState?.tint ?? .primary)
        }
    }

    private var baseButton: some View {
        Button {
            // **Ein fertiger Download wird nie durch einen einzelnen Tap gelöscht**:
            // Der Knopf sieht dort wie eine Erfolgsmeldung aus — „Verfügbar
            // offline", grüner Haken. Ein Tap darauf würde die Datei entfernen, und die
            // Nutzerin müsste Gigabyte erneut laden. Alles andere ist ohne Rückfrage
            // umkehrbar: Ein abgebrochener oder gescheiterter Download kostet nur einen
            // neuen Anlauf.
            if primaryAction == .remove, snapshot?.status == .completed {
                isConfirmingRemoval = true
            } else {
                action(primaryAction)
            }
        } label: {
            Label {
                Text(label)
            } icon: {
                Image(systemName: systemImage)
            }
            .font(.subheadline.weight(.medium))
        }
    }

    // MARK: - Ableitungen aus dem Zustand

    private var status: DownloadStatus? { snapshot?.status }

    private var primaryAction: DownloadAction {
        switch DownloadPrimaryActionPlan.action(
            status: status,
            failureReason: snapshot?.failureReason,
            suspensionReason: snapshot?.suspensionReason,
            allowsNewAttempt: allowsNewAttempt
        ) {
        case .start: return .start
        case .cancel: return .cancel
        case .retry: return .retry
        case .remove: return .remove
        }
    }

    private var failure: DownloadStatusPresentation.FailureText {
        DownloadStatusPresentation.failureText(snapshot?.failureReason)
    }

    private var rowState: DownloadStatusPresentation.RowState? {
        guard let snapshot else { return nil }
        return DownloadStatusPresentation.rowState(
            status: snapshot.status,
            allowsCellular: snapshot.allowsCellular,
            cellularStalled: snapshot.cellularStalled,
            networkClass: networkClass,
            byteCount: displayedByteCount,
            suspensionReason: snapshot.suspensionReason,
            persistedByteCount: snapshot.byteCount
        )
    }

    /// **Die maßgebliche Byte-Zahl, einmal für diese Ansicht** (B-678, B-719).
    ///
    /// Sie stand bisher nur im gesprochenen Etikett. Seit der Zustandstext davon abhängt, ob schon
    /// ein Byte da ist, braucht sie auch `rowState` — und zwei Ableitungen derselben Regel wären
    /// genau die Drift, gegen die diese Datei als gemeinsame Quelle gebaut ist. `0` ohne Zeile:
    /// Dann gibt es keinen Zustand, den sie färben könnte.
    private var displayedByteCount: Int64 {
        guard let snapshot else { return 0 }
        return DownloadProgressDisplay.bytes(
            live: liveProgress,
            currentAttemptID: snapshot.currentAttemptID,
            persisted: snapshot.byteCount
        )
    }

    private var label: LocalizedStringKey {
        if status == .cancelled, primaryAction == .retry { return "Herunterladen" }
        switch primaryAction {
        case .start: return "Herunterladen"
        case .cancel: return rowState?.title ?? "Abbrechen"
        case .retry: return status == .suspended ? "Jetzt fortsetzen" : "Erneut versuchen"
        case .remove: return status == .completed ? "Verfügbar offline" : "Entfernen"
        }
    }

    private var systemImage: String {
        if status == .cancelled, primaryAction == .retry { return "arrow.down.circle" }
        switch primaryAction {
        case .start: return "arrow.down.circle"
        case .cancel:
            // **B-650: Ein laufender Transfer darf nicht aussehen wie ein Startknopf.** Der
            // Zustandsbogen für `downloading` ist derselbe Pfeil wie die Startaktion; in der
            // Folgenliste steht der Knopf als `.labelStyle(.iconOnly)` und trägt damit **nur**
            // dieses Symbol — dort war nach dem Tippen keinerlei Veränderung zu sehen, obwohl der
            // Download lief. Auf den Detailseiten fiel es nicht auf, weil dort der Text mitläuft.
            //
            // Für die aktiven Zustände zeigt der Knopf deshalb seine **Aktion** statt des Zustands.
            // Die wartenden Zustände behalten ihr Zustandssymbol (Uhr, durchgestrichenes WLAN):
            // Dort ist „wartet worauf" die nützlichere Auskunft, und von einem Startknopf
            // unterscheiden sie sich ohnehin.
            switch status {
            case .preparing, .downloading, .finishing: return "stop.circle"
            default: return rowState?.systemImage ?? "stop.circle"
            }
        case .retry: return status == .suspended ? "play.circle" : "arrow.clockwise"
        case .remove: return status == .completed ? "checkmark.circle.fill" : "trash"
        }
    }

    private var tint: Color { rowState?.tint ?? .accentColor }

    @Environment(\.downloadLiveProgress) private var liveProgress

    /// Die gesprochene Fassung fasst zusammen, was die Anzeige aus Symbol, Text und Fortschritt
    /// zusammensetzt — sonst fehlt VoiceOver genau der Teil, der in der Farbe steckt.
    private var spokenLabel: String {
        guard let snapshot, let rowState else { return String(localized: "Herunterladen") }
        // B-678: derselbe Vorrang wie im sichtbaren Balken. Ohne ihn spräche VoiceOver eine Zahl
        // aus, die bis zu fünfzig Megabyte alt ist — die Sehenden bekämen den flüssigen Balken,
        // die Hörenden den groben Datenbankstand.
        let progress = DownloadStatusPresentation.progressText(
            byteCount: displayedByteCount,
            expectedByteCount: snapshot.expectedByteCount
        )
        switch primaryAction {
        case .cancel:
            return [rowState.spokenTitle, progress].compactMap { $0 }.joined(separator: ", ")
        case .retry where snapshot.status == .failed || snapshot.status == .interrupted:
            return [rowState.spokenTitle, failure.spokenSubtitle].joined(separator: ", ")
        case .remove where snapshot.status == .failed || snapshot.status == .interrupted:
            return [rowState.spokenTitle, failure.spokenSubtitle].joined(separator: ", ")
        default:
            return rowState.spokenTitle
        }
    }

    private var spokenHint: String {
        switch primaryAction {
        case .start: return String(localized: "Lädt den Titel auf dieses Gerät.")
        case .cancel: return String(localized: "Bricht den Download ab.")
        case .retry:
            return status == .suspended
                ? String(localized: "Setzt den Download fort.")
                : String(localized: "Versucht den Download erneut.")
        case .remove:
            return snapshot?.status == .completed
                ? String(localized: "Fragt nach, bevor die Datei gelöscht wird.")
                : String(localized: "Entfernt die Datei von diesem Gerät.")
        }
    }
}
