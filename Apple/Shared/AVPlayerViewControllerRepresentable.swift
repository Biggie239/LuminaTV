import AVKit
import SwiftUI
import IPTVPlayback
import IPTVModels
import IPTVSync
import IPTVDownloads
import IPTVDesignSystem
import IPTVPlayerSession
// Kein `#if os(...)`-Guard nötig: das Projekt hat kein macOS-Target, UIKit ist auf
// iOS UND tvOS verfügbar — siehe Doku-Kommentar unten zur UIKit-Ausnahme.
import UIKit

/// **UIKit-Ausnahme (User-Entscheid 2026-07-09):** SwiftUIs `VideoPlayer` kann kein System-PiP —
/// `allowsPictureInPicturePlayback`/`canStartPictureInPictureAutomaticallyFromInline` existieren
/// nur auf `AVPlayerViewController` (ADR 0003). Deshalb hier bewusst und GEKAPSELT ein
/// `UIViewControllerRepresentable`-Wrapper um `AVPlayerViewController`, obwohl das Projekt sonst
/// kein UIKit einsetzt (Projektregel „kein UIKit“). Der UIKit-Import bleibt auf genau
/// diese eine Datei beschränkt — analog `IdleTimerGuard`.
///
/// PiP-Überleben beim Schließen des `PlayerScreen` läuft über `PiPPlaybackHolder`.
///
/// Bildformat (B-470 / B-483): AVKit ohne eigene Chrome — nur Doppeltipp Fit/Fill auf iOS.
/// Feste Ratios und Strecken-Button bleiben VLC vorbehalten.
struct AVPlayerViewControllerRepresentable: UIViewControllerRepresentable {
    let engine: AVKitPlaybackEngine
    let item: PlayableItem
    let source: SourceSnapshot?
    /// B-604: wandert in die PiP-Session, damit ein Restore das Autoplay behält.
    let autoplayQueue: EpisodeAutoplayQueue?
    /// B-658: Der sichtbare Player besitzt diesen Handle nicht; er reicht ihn nur synchron an
    /// den Holder weiter, damit ein Detach den echten Besitz atomar übernehmen kann.
    let downloadLease: DownloadLeaseHandle?
    let holder: PiPPlaybackHolder
    var existingController: AVPlayerViewController?
    /// Vom `PlayerScreen` gespiegeltes `@State` — löst `updateUIViewController` zuverlässig aus.
    let videoGravity: VideoGravity
    /// B-907 PR 4b: Systemaktionen „Überspringen“/„Nächste Folge“. Nur auf tvOS wirksam, sonst `nil`.
    let systemActions: SkipOfferSystemWiring?
    let onPiPActiveChange: (Bool) -> Void
    /// Doppeltipp: nur Einpassen ↔ Füllen.
    let onFitFillToggle: () -> Void
    /// B-505: entschlossener Wisch nach unten schließt den Player (nur iOS).
    let onSwipeDismiss: () -> Void

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller: AVPlayerViewController
        if let existingController {
            controller = existingController
            // Zweiter Riegel zum `restoredControllerForCurrentAttempt`-Gate im `PlayerScreen`:
            // Ein wiederverwendeter Controller darf nie an einer anderen
            // Engine hängen als der, die gerade spielt. Der Vergleich ist billig und macht aus
            // einem stillen „Ton ohne Bild" einen Nicht-Fall.
            if controller.player !== engine.player {
                controller.player = engine.player
            }
        } else {
            controller = AVPlayerViewController()
            controller.player = engine.player
            controller.allowsPictureInPicturePlayback = true
            #if os(iOS)
            controller.canStartPictureInPictureAutomaticallyFromInline = true
            #endif
        }
        applyVideoGravity(to: controller)
        Self.syncRadioSurface(isRadio: item.isRadio, title: item.title, logoURL: item.logoURL, on: controller)
        #if os(iOS)
        context.coordinator.installDoubleTapGravityIfNeeded(on: controller)
        context.coordinator.installSwipeDismissIfNeeded(on: controller)
        #endif
        // B-451 / B-483: keine eigene Chrome — AVKit bleibt alleiniger UI-Besitzer.
        controller.delegate = context.coordinator
        #if os(tvOS)
        context.coordinator.syncContextualActions(systemActions?.list, on: controller)
        #endif
        holder.register(Session(
            presentation: .avkit(AVKitPiPPresentation(
                engine: engine, controller: controller, coordinator: context.coordinator
            )),
            item: item,
            source: source, autoplayQueue: autoplayQueue, downloadLease: downloadLease
        ))
        return controller
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        context.coordinator.parent = self
        #if os(tvOS)
        context.coordinator.syncContextualActions(systemActions?.list, on: uiViewController)
        #endif
        holder.updateDownloadLease(downloadLease, for: engine)
        applyVideoGravity(to: uiViewController)
        Self.syncRadioSurface(
            isRadio: item.isRadio, title: item.title, logoURL: item.logoURL, on: uiViewController
        )
        #if os(iOS)
        context.coordinator.installDoubleTapGravityIfNeeded(on: uiViewController)
        context.coordinator.installSwipeDismissIfNeeded(on: uiViewController)
        #endif
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    /// B-907 PR 4b / B-908 P5e: Beim Abbau endet die Bindung auf beiden Plattformen; auf tvOS gehen die Systemaktionen
    /// mit, sofern der Controller noch diesem Coordinator gehört. Ein früherer Coordinator berührt danach weder
    /// Systemaktionen noch PiP-Meldungen eines Nachfolgers.
    static func dismantleUIViewController(_ uiViewController: AVPlayerViewController, coordinator: Coordinator) {
        coordinator.dismantle(controller: uiViewController)
    }

    // MARK: - Radio-Fläche (B-893 Teil 3)

    /// Gleicht die Radio-Fläche in `contentOverlayView` mit dem Sender ab — in `make` UND `update`.
    /// **Der Zustand steht am Controller, nicht an dieser Struktur:** Die Fläche ist ein Kind-
    /// Controller (`RadioSurfaceHostingController`), den man dort wiederfindet. Ein wiederverwendeter
    /// Controller (PiP-Wiederherstellung) hängt so nie doppelt, und ein Wechsel von Radio zu Bild
    /// räumt sie ab. Die Fläche liegt im Überlagerungsbereich UNTER den System-Bedienelementen.
    /// Statisch und ohne `item`, damit der Hosted-Test den Abgleich am echten Controller durch alle
    /// Übergänge führen kann.
    static func syncRadioSurface(
        isRadio: Bool, title: String, logoURL: String?, on controller: AVPlayerViewController
    ) {
        let existing = controller.children.compactMap { $0 as? RadioSurfaceHostingController }
        guard isRadio, let overlay = controller.contentOverlayView else {
            existing.forEach { $0.removeFromHierarchy() }
            return
        }
        let surface = RadioPlaybackSurface(title: title, logoURL: logoURL)
        if let host = existing.first, host.view.superview === overlay {
            host.rootView = surface
            // Mehr als eine (veraltete) Fläche kann es nur nach einem Abbruch geben — aufräumen.
            existing.dropFirst().forEach { $0.removeFromHierarchy() }
            return
        }
        existing.forEach { $0.removeFromHierarchy() }
        let host = RadioSurfaceHostingController(rootView: surface)
        controller.addChild(host)
        host.view.frame = overlay.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        overlay.addSubview(host.view)
        host.didMove(toParent: controller)
    }

    // MARK: - Bildformat (B-470)

    /// Nur fit / fill — Strecken und feste Ratios setzt die UI auf AVKit nicht mehr.
    private func applyVideoGravity(to controller: AVPlayerViewController) {
        switch videoGravity {
        case .fill:
            controller.videoGravity = .resizeAspectFill
        case .fit, .ratio16to9, .ratio4to3, .ratio21to9, .stretch:
            controller.videoGravity = .resizeAspect
        }
    }
    private typealias Session = PiPPlaybackHolder.Session

    @MainActor
    final class Coordinator: NSObject, @preconcurrency AVPlayerViewControllerDelegate {
        var parent: AVPlayerViewControllerRepresentable
        #if os(iOS)
        private weak var doubleTapHostView: UIView?
        private weak var doubleTapRecognizer: VideoGravityDoubleTapRecognizer?
        private weak var swipeDismissHostView: UIView?
        private weak var swipeDismissRecognizer: SwipeDismissPanRecognizer?
        #endif

        init(_ parent: AVPlayerViewControllerRepresentable) {
            self.parent = parent
        }

        /// Besitz: Geschrieben, gemeldet und ausgelöst wird nur bei aktiver Bindung und wenn der Controller noch
        /// diesem Coordinator gehört (`SkipOfferSystemBinding` — gilt auf iOS und tvOS für PiP und Systemaktionen).
        private var binding = SkipOfferSystemBinding()

        func dismantle(controller: AVPlayerViewController) {
            #if os(tvOS)
            if binding.allows(controllerOwned: controller.delegate === self) {
                controller.contextualActions = []
            }
            #endif
            binding.invalidate()
        }

        #if os(tvOS)
        /// Die zuletzt gesetzte Liste. Ein neuer Coordinator hat keinen Merker und setzt einmal zwingend; das räumt
        /// Altbestand an einem wiederverwendeten Controller.
        private var writtenList: SkipOfferSystemActionList<PlayerOfferTicket>?
        private var hasWritten = false

        /// **Der eine Abgleich, der `contextualActions` schreibt** — in `make` und `update`. Nur bei Änderung, und
        /// mit neuen `UIAction`-Instanzen je Schreiben (das System hält die alten nicht fest).
        func syncContextualActions(
            _ list: SkipOfferSystemActionList<PlayerOfferTicket>?, on controller: AVPlayerViewController
        ) {
            guard binding.allows(controllerOwned: controller.delegate === self) else { return }
            guard !hasWritten || writtenList != list else { return }
            hasWritten = true
            writtenList = list
            controller.contextualActions = list.map { list in
                list.actions.map { makeAction($0, ticket: list.ticket, controller: controller) }
            } ?? []
        }

        /// Handler: fängt Coordinator und Controller schwach und das Ticket als Wert; prüft den Besitz vor dem Aufruf.
        /// Ob das Ticket noch gilt, prüft die Sitzung (`redeem` / `acceptTitleResumeOffer`).
        private func makeAction(
            _ action: SkipOfferSystemAction, ticket: PlayerOfferTicket, controller: AVPlayerViewController
        ) -> UIAction {
            let uiAction = UIAction(title: action.titleText) { [weak self, weak controller] _ in
                guard let self, let controller,
                      binding.allows(controllerOwned: controller.delegate === self) else { return }
                switch (action.role, ticket) {
                case (.skip, .skip(let skipTicket)): parent.systemActions?.onSkip(skipTicket)
                case (.playNext, .skip(let skipTicket)): parent.systemActions?.onPlayNext(skipTicket)
                case (.resumeTitle, .titleResume(let titleTicket)): parent.systemActions?.onResumeTitle(titleTicket)
                default: break
                }
            }
            uiAction.accessibilityLabel = action.spokenText
            return uiAction
        }

        /// Meldung der Systemleiste. Jede Überblendung bekommt eine Laufnummer; der Abschluss kommt immer, bei
        /// überholten Überblendungen aber nach dem neuen „wird sichtbar“ — deshalb prüft er Besitz und Nummer.
        func playerViewController(
            _ playerViewController: AVPlayerViewController,
            willTransitionToVisibilityOfTransportBar visible: Bool,
            with animationCoordinator: any AVPlayerViewControllerAnimationCoordinator
        ) {
            guard binding.allows(controllerOwned: playerViewController.delegate === self),
                  let wiring = parent.systemActions else { return }
            let transition = wiring.willTransition(visible)
            animationCoordinator.addCoordinatedAnimations(nil) { [weak self, weak playerViewController] finished in
                MainActor.assumeIsolated {
                    guard let self, let playerViewController,
                          self.binding.allows(controllerOwned: playerViewController.delegate === self) else { return }
                    self.parent.systemActions?.didFinish(transition, finished)
                }
            }
        }
        #endif

        #if os(iOS)
        /// B-470: Doppeltipp wechselt nur Einpassen ↔ Füllen, ohne Scrubbing zu blockieren.
        /// PiP-Restore erzeugt neuen Coordinator amselben Controller — stale Recognizer entfernen.
        func installDoubleTapGravityIfNeeded(on controller: AVPlayerViewController) {
            guard let host = controller.view else { return }
            if doubleTapHostView === host, doubleTapRecognizer != nil { return }
            removeStaleDoubleTapRecognizers(from: host)
            let tap = VideoGravityDoubleTapRecognizer(target: self, action: #selector(handleDoubleTapGravity))
            tap.numberOfTapsRequired = 2
            tap.cancelsTouchesInView = false
            tap.delegate = self
            host.addGestureRecognizer(tap)
            doubleTapRecognizer = tap
            doubleTapHostView = host
        }

        private func removeStaleDoubleTapRecognizers(from host: UIView) {
            for recognizer in host.gestureRecognizers ?? [] {
                guard recognizer is VideoGravityDoubleTapRecognizer else { continue }
                host.removeGestureRecognizer(recognizer)
            }
            doubleTapRecognizer = nil
        }

        @objc private func handleDoubleTapGravity() {
            parent.onFitFillToggle()
        }

        /// B-505: Wisch nach unten schließt — gleicher Installationsweg wie der Doppeltipp
        /// (inkl. Stale-Bereinigung beim PiP-Restore, siehe dort). Der Pan beobachtet nur und
        /// cancelt keine Touches — AVKits eigene Bedienung bleibt vollständig intakt.
        func installSwipeDismissIfNeeded(on controller: AVPlayerViewController) {
            guard let host = controller.view else { return }
            if swipeDismissHostView === host, swipeDismissRecognizer != nil { return }
            removeStaleSwipeDismissRecognizers(from: host)
            let pan = SwipeDismissPanRecognizer(target: self, action: #selector(handleSwipeDismissPan(_:)))
            pan.cancelsTouchesInView = false
            pan.delegate = self
            host.addGestureRecognizer(pan)
            swipeDismissRecognizer = pan
            swipeDismissHostView = host
        }

        private func removeStaleSwipeDismissRecognizers(from host: UIView) {
            for recognizer in host.gestureRecognizers ?? [] {
                guard recognizer is SwipeDismissPanRecognizer else { continue }
                host.removeGestureRecognizer(recognizer)
            }
            swipeDismissRecognizer = nil
        }

        @objc private func handleSwipeDismissPan(_ recognizer: UIPanGestureRecognizer) {
            guard recognizer.state == .ended, let view = recognizer.view else { return }
            let translation = recognizer.translation(in: view)
            let velocity = recognizer.velocity(in: view)
            let shouldDismiss = SwipeDismissDecision.shouldDismiss(
                translation: CGVector(dx: translation.x, dy: translation.y),
                velocity: CGVector(dx: velocity.x, dy: velocity.y)
            )
            if shouldDismiss {
                parent.onSwipeDismiss()
            }
        }
        #endif

        func playerViewControllerDidStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
            guard binding.allows(controllerOwned: playerViewController.delegate === self) else { return }
            parent.onPiPActiveChange(true)
        }

        func playerViewController(
            _ playerViewController: AVPlayerViewController,
            failedToStartPictureInPictureWithError error: Error
        ) {
            guard binding.allows(controllerOwned: playerViewController.delegate === self) else { return }
            parent.onPiPActiveChange(false)
        }

        func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
            if binding.allows(controllerOwned: playerViewController.delegate === self) {
                parent.onPiPActiveChange(false)
            }
            parent.holder.handlePiPStopped(engine: parent.engine)
        }

        func playerViewController(
            _ playerViewController: AVPlayerViewController,
            restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
        ) {
            parent.holder.handleRestoreRequested(engine: parent.engine)
            completionHandler(true)
        }
    }
}

/// Hostet die Radio-Fläche im Überlagerungsbereich des System-Players (B-893 Teil 3). Eigener Typ,
/// damit der Abgleich seine Fläche am Controller wiederfindet.
final class RadioSurfaceHostingController: UIHostingController<RadioPlaybackSurface> {
    func removeFromHierarchy() {
        willMove(toParent: nil)
        view.removeFromSuperview()
        removeFromParent()
    }
}

#if os(iOS)
private final class VideoGravityDoubleTapRecognizer: UITapGestureRecognizer {}
/// B-505: eigener Typ nur zur Identifikation (Stale-Bereinigung + Delegate-Guard).
private final class SwipeDismissPanRecognizer: UIPanGestureRecognizer {}

extension AVPlayerViewControllerRepresentable.Coordinator: UIGestureRecognizerDelegate {
    nonisolated func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }

    /// B-505: Der Beenden-Wisch zählt nicht, wenn die Berührung auf einem Bedienelement der
    /// System-UI beginnt (Scrubber, Knöpfe) — sonst würde ein abrutschender Spul-Finger den
    /// Film schließen. Betrifft NUR den Pan; Doppeltipp bleibt unverändert.
    nonisolated func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldReceive touch: UITouch
    ) -> Bool {
        guard gestureRecognizer is SwipeDismissPanRecognizer else { return true }
        // UIKit ruft den Delegate auf dem Main Thread; die View-Hierarchie ist MainActor-Zustand.
        return MainActor.assumeIsolated {
            var view = touch.view
            while let current = view {
                if current is UIControl { return false }
                view = current.superview
            }
            return true
        }
    }
}
#endif
