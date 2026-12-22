import Foundation
import IPTVSync
#if os(iOS)
import MetricKit
import CoreTransferable
import UniformTypeIdentifiers
#endif

#if os(iOS)
/// Sammelt Absturz- und Hänger-Diagnosen von MetricKit und legt sie lokal ab (B-769).
///
/// **Nur iOS.** Sowohl der klassische `MXMetricManagerSubscriber`-Weg als auch das neuere
/// `MetricManager` (async-Sequence-API) tragen im SDK `API_UNAVAILABLE(tvos, watchos)`
/// (`MXMetricManager.h`, geprüft am 2026-09-02 gegen das Xcode-Beta-SDK für iOS/tvOS 26) — tvOS
/// liefert grundsätzlich keine Diagnose-Payloads, unabhängig vom Projekt-Minimum. Die
/// Einstellungen-Zeile auf tvOS zeigt deshalb nur Anzahl/Datum einer immer leeren Ablage, nie
/// einen eigenen Sammelweg.
///
/// **Klasse statt Struct.** `MXMetricManagerSubscriber` erbt von `NSObjectProtocol`
/// (ObjC `<NSObject>`); nur eine `NSObject`-Unterklasse kann das erfüllen.
///
/// **`@unchecked Sendable`, nicht actor-isoliert.** MetricKit ruft `didReceive` laut Doku „on a
/// background queue" auf — welche, ist nicht zugesagt. Eine `@MainActor`-Annahme wäre unbelegt
/// und würde jeden Aufruf über einen Hop schleusen, den nichts braucht. `store` ist die einzige
/// gespeicherte Eigenschaft, `let` und selbst `Sendable`; die Unchecked-Zusage gilt nur, weil der
/// `NSObject`-Anteil dem Compiler seine (freie) Threadsicherheit nicht statisch beweisen kann.
final class MetricKitDiagnosticsSubscriber: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    private let store: any DiagnosticReportStoring

    init(store: any DiagnosticReportStoring) {
        self.store = store
        super.init()
    }

    /// Meldet sich beim geteilten Manager an. Erneutes Aufrufen ist laut Doku unschädlich; hier
    /// wird sie nur einmal aus `AppEntryView` ausgelöst.
    func start() {
        registerClassicSubscriber()
    }

    /// `MXMetricManager`/`addSubscriber` sind seit iOS 27 zugunsten von `MetricManager`
    /// (async-Sequence) veraltet — das aber `iOS 27.0+` voraussetzt (SDK-Stand 2026-09-02) und
    /// damit über dem Projekt-Minimum iOS 26 liegt. Bis das Minimum steigt, bleibt
    /// der klassische Weg der einzig nutzbare. Die Kapselung in dieser einen, selbst als veraltet
    /// markierten Funktion hält die Warnung von den Aufrufern fern, weil Swift „deprecated in
    /// deprecated" unterdrückt.
    ///
    /// **Die Versionszahl trägt die Absicht (B-776).** Sie stand zuerst auf `1.0` und war damit
    /// für jeden Build aktiv — die Warnung verschwand dadurch nicht, sie wanderte nur von hier in
    /// den Aufrufer `start()`. Mit `27.0` steht sie exakt dort, wo Apple auch abgekündigt hat:
    /// Solange das Projekt-Minimum unter iOS 27 liegt, ist sie nicht aktiv und niemand wird
    /// gewarnt; sobald das Minimum auf 27 steigt, meldet sich genau diese Zeile — und das ist der
    /// Moment, in dem der Wechsel zu `MetricManager` möglich und fällig wird. Die Warnung wird
    /// also nicht unterdrückt, sondern auf den Zeitpunkt gelegt, an dem sie etwas bedeutet.
    @available(iOS, deprecated: 27.0, message: "Bewusst weiter genutzt, siehe Kommentar an start() (B-769). Ab iOS 27 auf MetricManager wechseln.")
    private func registerClassicSubscriber() {
        MXMetricManager.shared.add(self)
    }

    /// Nur Diagnosen interessieren (B-769); `didReceiveMetricPayloads` bleibt undefiniert —
    /// das Protokoll erklärt beide Methoden `@optional`.
    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let now = Date()
        for payload in payloads {
            do {
                try store.store(payload.jsonRepresentation(), now: now)
            } catch {
                Log.metricKit.debug(
                    "Diagnosebericht nicht geschrieben: \(String(describing: type(of: error)), privacy: .public)"
                )
            }
        }
    }
}

/// Baut den Produktions-Subscriber, `nil` wenn Application Support nicht auflösbar ist —
/// dieselbe Ausweich-Haltung wie beim Reset-Marker: lieber gar keine Ablage als eine in einem
/// löschbaren Temp-Verzeichnis.
enum MetricKitDiagnosticsBootstrap {
    static let subscriber: MetricKitDiagnosticsSubscriber? = {
        guard let root = try? DiagnosticReportStore.productionDirectoryURL() else { return nil }
        return MetricKitDiagnosticsSubscriber(store: DiagnosticReportStore(root: root))
    }()

    static func start() {
        subscriber?.start()
    }
}

/// `ShareLink`-Ziel für „Diagnoseberichte teilen" (B-769, `SettingsAboutSection`).
///
/// **Ohne gespeicherten Zustand, absichtlich.** Das Zip entsteht erst in `exporting`, also erst,
/// wenn der Nutzer den Teilen-Dialog tatsächlich abschließt — nicht schon beim Rendern der Zeile.
/// Das hält zwei Dinge in Ordnung: Ein nie geteilter Bericht kostet nie eine Zip-Erstellung, und
/// zwischen Erscheinen der Zeile und dem tatsächlichen Teilen dazugekommene Berichte sind im
/// Export enthalten.
struct DiagnosticReportsArchive: Transferable {
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .zip) { _ in
            let root = try DiagnosticReportStore.productionDirectoryURL()
            let store = DiagnosticReportStore(root: root)
            let zipURL = try store.exportZipURL(destinationDirectory: FileManager.default.temporaryDirectory)
            return SentTransferredFile(zipURL)
        }
    }
}
#endif

/// Registriert den MetricKit-Diagnose-Sammler, sofern die Plattform ihn kennt (nur iOS, siehe
/// oben). Auf tvOS ein bewusstes No-Op statt eines zweiten, leeren Typs.
func startMetricKitDiagnostics() {
    #if os(iOS)
    MetricKitDiagnosticsBootstrap.start()
    #endif
}

/// Zusammenfassung der abgelegten Diagnoseberichte für die Einstellungen-Zeile (B-769) —
/// auf beiden Plattformen lesbar (`SettingsAboutSection` unter iOS, `TVSettingsAboutPane` unter
/// tvOS). Die Ablage selbst bleibt nur unter iOS befüllt (siehe Subscriber oben); unter tvOS ist
/// `productionDirectoryURL()` zwar auflösbar, das Verzeichnis existiert aber schlicht nie, und
/// `.current()` liefert dafür korrekt einen leeren Stand.
struct DiagnosticReportsSummary: Equatable {
    let count: Int
    let latestDate: Date?

    static let empty = DiagnosticReportsSummary(count: 0, latestDate: nil)

    static func current() -> DiagnosticReportsSummary {
        guard let root = try? DiagnosticReportStore.productionDirectoryURL() else { return .empty }
        let store = DiagnosticReportStore(root: root)
        return DiagnosticReportsSummary(count: store.count(), latestDate: store.latestReportDate())
    }
}
