import IPTVDesignSystem
import SwiftUI
#if DEBUG && os(iOS) && targetEnvironment(simulator)
import UIKit
#endif

// Hot Reload (nur DEBUG, nur iOS-Simulator).
//
// Die App linkt nichts dafür. Ein eigenes Entwicklerwerkzeug (nicht Teil dieses Quelltexts) lädt beim
// Start eine eigene Bibliothek (InjectionLite plus Shim) per `DYLD_INSERT_LIBRARIES` in den Prozess.
// Diese Datei hört nur auf zwei Mitteilungen der Bibliothek und zeichnet danach neu:
// `INJECTION_BUNDLE_NOTIFICATION` (InjectionLite, nach jedem geladenen Patch) und
// `HotReloadStatus` (Shim, Zeitmessung und Kompilierfehler für die Statuspille).
// Ohne die Umgebungsvariable `HOT_RELOAD_ACTIVE=1` passiert gar nichts; in allen anderen Builds
// sind `hotReloadHost()` und `HotReload.observe()` wirkungslos.

extension View {
    /// Wurzel des Fensters: startet die Beobachtung und zeigt oben die Statuspille. Ohne
    /// `HOT_RELOAD_ACTIVE=1` bleibt der Inhalt unverändert, auch in DEBUG-Simulator-Builds.
    @ViewBuilder
    func hotReloadHost() -> some View {
        #if DEBUG && os(iOS) && targetEnvironment(simulator)
        if HotReloadMonitor.isActive {
            modifier(HotReloadHostModifier())
        } else {
            self
        }
        #else
        self
        #endif
    }
}

/// Lässt einen Bildschirm nach jedem Hot Reload seinen `body` neu auswerten, ohne Zustand zu verlieren.
///
/// Als erste Zeile in den `body` einer nicht privaten Ansicht schreiben: `let _ = HotReload.observe()`.
/// Hintergrund: InjectionLite tauscht nur Symbole aus, die das Modul exportiert. Der `body` privater
/// Ansichten wird nicht ersetzt, wohl aber der `body` der umgebenden, nicht privaten Ansicht; wertet
/// SwiftUI diesen neu aus, entstehen auch die privaten Unteransichten aus dem neuen Code. Werkzeug für die
/// Umsetzung, vor dem PR wieder entfernen.
enum HotReload {
    @MainActor
    @discardableResult
    static func observe() -> Int {
        #if DEBUG && os(iOS) && targetEnvironment(simulator)
        HotReloadMonitor.shared.generation
        #else
        0
        #endif
    }
}

#if DEBUG && os(iOS) && targetEnvironment(simulator)

/// Hält den Hot-Reload-Zustand des Prozesses. Beobachtet nur, wenn das Startskript
/// `HOT_RELOAD_ACTIVE=1` gesetzt hat.
@MainActor
@Observable
final class HotReloadMonitor {
    static let shared = HotReloadMonitor()

    enum Status: Equatable {
        case compiling(file: String)
        case reloaded(file: String, seconds: Double)
        case failed(file: String, message: String)
    }

    /// Steigt bei jedem geladenen Patch.
    private(set) var generation = 0
    private(set) var status: Status?

    @ObservationIgnored private var isStarted = false
    /// Steigt bei jedem Statuswechsel. Der Ausblend-Timer eines Erfolgs löscht nur „seinen“ Status:
    /// Ein danach gesetzter Kompilierfehler bleibt stehen (Wave-PR #188).
    @ObservationIgnored private var statusRevision = 0
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    /// Wie lange ein Erfolg sichtbar bleibt; Tests setzen kürzere Werte.
    @ObservationIgnored var successDisplayDuration: Duration = .seconds(2)

    static var isActive: Bool {
        ProcessInfo.processInfo.environment["HOT_RELOAD_ACTIVE"] == "1"
    }

    func startIfNeeded() {
        guard !isStarted, Self.isActive else { return }
        isStarted = true
        let center = NotificationCenter.default
        center.addObserver(
            forName: Notification.Name("INJECTION_BUNDLE_NOTIFICATION"), object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { HotReloadMonitor.shared.didLoadPatch() }
        }
        center.addObserver(forName: Notification.Name("HotReloadStatus"), object: nil, queue: .main) { note in
            let info = note.userInfo ?? [:]
            let event = info["event"] as? String ?? ""
            let file = info["file"] as? String ?? ""
            let millis = info["ms"] as? Int ?? 0
            let message = (info["errors"] as? [String])?.first ?? info["message"] as? String ?? ""
            MainActor.assumeIsolated {
                HotReloadMonitor.shared.apply(event: event, file: file, millis: millis, message: message)
            }
        }
    }

    func clearStatus() {
        setStatus(nil)
    }

    func apply(event: String, file: String, millis: Int, message: String) {
        let name = (file as NSString).lastPathComponent
        switch event {
        case "compile_start": setStatus(.compiling(file: name))
        case "reloaded": setStatus(.reloaded(file: name, seconds: Double(millis) / 1000))
        case "compile_failed", "load_failed": setStatus(.failed(file: name, message: message))
        default: break
        }
    }

    /// Einziger Schreibweg für `status`. Erfolg blendet sich nach `successDisplayDuration` aus, Fehler
    /// bleiben bis zum Antippen oder nächsten Lauf. Die Prüfung sitzt am Schreibzugriff: Der Timer löscht
    /// nur, solange seine Revision noch die aktuelle ist.
    private func setStatus(_ newStatus: Status?) {
        statusRevision += 1
        status = newStatus
        hideTask?.cancel()
        hideTask = nil
        guard case .reloaded = newStatus else { return }
        let revision = statusRevision
        let delay = successDisplayDuration
        hideTask = Task { [weak self] in
            guard (try? await Task.sleep(for: delay)) != nil else { return }
            guard let self, self.statusRevision == revision else { return }
            self.setStatus(nil)
        }
    }

    private func didLoadPatch() {
        generation += 1
        refreshVisibleViews()
    }

    /// UIKit-Seite: alle sichtbaren Fenster und Controller neu auslegen und zeichnen. Controller
    /// mit einer Methode `hotReloadRender` bekommen sie zusätzlich aufgerufen.
    private func refreshVisibleViews() {
        let renderHook = NSSelectorFromString("hotReloadRender")
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows where !window.isHidden {
                var pending: [UIViewController] = window.rootViewController.map { [$0] } ?? []
                while let controller = pending.popLast() {
                    if controller.isViewLoaded {
                        controller.view.setNeedsLayout()
                        controller.view.setNeedsDisplay()
                    }
                    if controller.responds(to: renderHook) {
                        controller.perform(renderHook)
                    }
                    pending.append(contentsOf: controller.children)
                    if let presented = controller.presentedViewController { pending.append(presented) }
                }
                window.setNeedsLayout()
                window.layoutIfNeeded()
            }
        }
    }
}

private struct HotReloadHostModifier: ViewModifier {
    private let monitor = HotReloadMonitor.shared

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let status = monitor.status {
                    HotReloadStatusPill(status: status) { monitor.clearStatus() }
                        .padding(.top, Spacing.s4)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.2), value: monitor.status)
            .task { monitor.startIfNeeded() }
    }
}

/// Kleine Pille am oberen Rand. Entwicklerwerkzeug, deshalb bewusst nicht lokalisiert.
private struct HotReloadStatusPill: View {
    let status: HotReloadMonitor.Status
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: Spacing.s8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(verbatim: text)
                .lineLimit(isFailure ? 4 : 1)
                .truncationMode(.tail)
        }
        .font(.caption.monospaced())
        .padding(.horizontal, Spacing.s12)
        .padding(.vertical, Spacing.s8)
        .background(.regularMaterial, in: Capsule())
        .padding(.horizontal, Spacing.s16)
        .allowsHitTesting(isFailure)
        .onTapGesture(perform: dismiss)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: "Hot Reload: \(text)"))
    }

    private var isFailure: Bool {
        if case .failed = status { return true }
        return false
    }

    private var symbol: String {
        switch status {
        case .compiling: "arrow.triangle.2.circlepath"
        case .reloaded: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        }
    }

    private var tint: Color {
        switch status {
        case .compiling: .secondary
        case .reloaded: .green
        case .failed: .orange
        }
    }

    private var text: String {
        switch status {
        case .compiling(let file): "kompiliert … \(file)"
        case .reloaded(let file, let seconds): "neu geladen · \(seconds.formatted(.number.precision(.fractionLength(2)))) s · \(file)"
        case .failed(let file, let message): "\(file): \(message)"
        }
    }
}

#endif
