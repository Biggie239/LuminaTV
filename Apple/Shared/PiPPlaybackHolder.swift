import AVKit
import SwiftUI
import SwiftData
import IPTVModels
import IPTVPlayback
import IPTVSync
import IPTVDownloads
import IPTVPlayerSession

/// Hält eine laufende Wiedergabe am Leben, wenn ihr `PlayerScreen` geschlossen wird,
/// während System-PiP aktiv ist (B-205, ADR 0003; AVKit).
///
/// `PlayerScreen.onDisappear` reißt die Engine normalerweise sofort ab (siehe dortige Doku) —
/// das würde aktives PiP abwürgen, weil `engine.teardown()` `player.replaceCurrentItem(with: nil)`
/// aufruft. Läuft PiP beim Schließen, übergibt der Screen die Engine stattdessen an diesen
/// App-weiten Holder (`.environment(...)`, analog `ImportFlowController`-Muster): der Holder wird
/// alleiniger Besitzer, bis entweder PiP real endet (`AVPlayerViewControllerDelegate
/// .playerViewControllerDidStopPictureInPicture`, ohne vorherigen Restore) — dann baut er die
/// Engine sauber ab — oder der Nutzer im PiP-Fenster auf „Zurück zur App" tippt — dann reicht er
/// die Session an `AppRootView` weiter, die `PlayerScreen` mit exakt derselben, weiterlaufenden
/// Engine erneut präsentiert.
///
/// Die Sitzung trägt eine `PiPSessionPresentation` (AVKit). `isHolding`/`detach`/`release`
/// bleiben über `any PlaybackEngine` am Port.
///
/// SwiftUI cancelt `PlayerScreen`s `.task(id:)` beim Dismiss —
/// auch wenn PiP läuft und die Engine an `detachForPiP` übergeben wurde. Empirisch verifiziert:
/// eine `for await`-Iteration über `AsyncStream` endet BEI Task-Cancellation SOFORT, auch OHNE
/// `continuation.finish()`. `resolveAndLoad`s eigenes Cancellation-Sicherheitsnetz
/// (`if engineFailed || Task.isCancelled { newEngine.teardown() }`) hätte die gerade übergebene
/// Engine deshalb Sekundenbruchteile später selbst wieder abgerissen — die „lebensnotwendige"
/// Beobachtung (Fehler-Erkennung) UND der Fortschritts-Ticker ziehen
/// deshalb HIER mit der Engine in den Holder um, statt am gecancelten Screen-Task zu hängen.
/// `PlayerScreen` prüft zusätzlich `isHolding(_:)`, bevor sein eigenes Sicherheitsnetz feuert
/// (Gürtel).
///
/// `AVPlayerViewController.delegate` ist (Standard-UIKit-
/// Muster) `weak`. Der `Coordinator` (das Delegate-Objekt der Representable) hing bislang NUR an
/// SwiftUIs eigener `Context`-Verwaltung — die räumt beim Dismiss auf, der Coordinator wird
/// dealloziert, `delegate` wird automatisch `nil`. Ergebnis: NACH einem PiP-Handoff kommen
/// `didStopPictureInPicture`/Restore-Callbacks NIE mehr an, obwohl Engine + Controller (per
/// `Session`) im Holder weiterleben — verwaistes PiP-Fenster, toter Restore-Pfad, der Holder räumt
/// nie auf. Fix: `Session` hält jetzt eine STARKE Referenz auf den `Coordinator`
/// (`AVPlayerViewControllerRepresentable.makeUIViewController` registriert ihn mit), sodass der
/// Holder ihn über die Detach-Phase am Leben hält. Beim Restore erzeugt der neu präsentierte
/// `PlayerScreen` einen FRISCHEN `Coordinator` (an SEINE eigenen Closures/`onPiPActiveChange`
/// gebunden) — der alte wird nicht wiederverwendet, sondern über die normale `session`/
/// `restoreRequest`-Ablöse freigegeben.
///
/// Retain-Zyklus-Check: `session` → Präsentation → Coordinator →
/// Holder-Rückverweis — Zyklus auf App-weiter Wurzel, kein Leck (siehe frühere Doku).
///
/// `register(_:)` überschrieb `session` bislang bedingungslos.
/// Startet der Nutzer einen ZWEITEN Stream, während eine vorherige Session per PiP DETACHT
/// weiterläuft (`isDetached == true`), wurde die alte Session ersatzlos verwaist — ihre Engine
/// spielt unsichtbar weiter (oder leakt), Beobachtung/Ticker liefen auf toten Referenzen weiter.
/// iOS erlaubt ohnehin nur EIN PiP-Fenster gleichzeitig — v1-Single-Session-Policy: `register(_:)`
/// ist der EINE Einstiegspunkt für jeden neuen PiP-fähigen Stream — bevor eine NEUE Session eine
/// bereits DETACHTE alte mit ANDERER Engine ersetzt, wird die alte zuerst sauber beendet.
///
/// **B-658 — ein Abschlussweg:** PiP-X, Verdrängung durch einen neuen
/// Stream und ein Wiedergabefehler enden alle über `finalizeDetachedSession`.
///
/// v1 bewusst klein gehalten (User-Entscheid 2026-07-09): kein Multi-Fenster-Ehrgeiz — genau eine
/// Session gleichzeitig, kein Tracking mehrerer parallel laufender PiP-Sitzungen.
@MainActor @Observable
final class PiPPlaybackHolder {
    /// Laufende PiP-Sitzung — Präsentation plus die Werte, die ein neu präsentierter
    /// `PlayerScreen` zum Andocken braucht.
    @MainActor
    struct Session: Identifiable {
        let id = UUID()
        let presentation: PiPSessionPresentation
        let item: PlayableItem
        /// Optional wie am Player: Eine wiederhergestellte Sitzung reicht den Wert unverändert
        /// durch, auch wenn er fehlt (lokale Wiedergabe).
        let source: SourceSnapshot?
        /// B-604: Bewahrt die Queue für den Restore. Die detachte v1-Session konsumiert sie nie,
        /// sondern markiert am Ende nur den Abschluss; Countdown nach Restore siehe B-625.
        let autoplayQueue: EpisodeAutoplayQueue?
        /// B-658: Übergabekandidat des Screens; nach Detach alleiniger Schutzbesitz des Holders.
        var downloadLease: DownloadLeaseHandle?

        var engine: any PlaybackEngine { presentation.engine }

        var controller: AVPlayerViewController? {
            switch presentation {
            case .avkit(let presentation):
                return presentation.controller
            }
        }
    }

    /// Von `AVPlayerViewControllerRepresentable.makeUIViewController` bei JEDEM Aufbau aktuell
    /// gehalten — solange ein `PlayerScreen` (sichtbar ODER nur per PiP im Hintergrund) für diesen
    /// AVKit-Pfad verantwortlich ist. `nil`, solange kein AVKit-Pfad lief/läuft.
    private(set) var session: Session?

    /// `true`, sobald `PlayerScreen.onDisappear` die Verantwortung übergeben hat, WEIL PiP beim
    /// Schließen aktiv war — der Holder ist ab dann alleiniger Besitzer, bis PiP real endet oder
    /// ein Restore reinkommt. Läuft der Screen noch (dieses Flag `false`), rührt der Holder die
    /// Session nicht an — der Screen räumt in seinem EIGENEN `onDisappear` selbst auf.
    private(set) var isDetached = false

    /// Von `AppRootView` beobachtet (`$pipHolder.restoreRequest`, `.fullScreenCover(item:)`) —
    /// sobald gesetzt, präsentiert sie `PlayerScreen` erneut mit dieser Session.
    var restoreRequest: Session?

    /// Beobachtet `session.engine.statePublisher` WEITER, solange `isDetached` gilt
    /// — einziger Zweck: bei einem echten Wiedergabefehler ohne sichtbaren Screen sauber abbauen,
    /// statt eine tote Engine/Session verwaist im Holder stehen zu lassen. Kein UI, das einen
    /// Fehlertext zeigen könnte — best effort. Nicht mehr `private` (B-777, Muster `AppRootView
    /// .allSources`): `PiPPlaybackHolder+DetachedObservation.swift` schreibt dies.
    var stateObservationTask: Task<Void, Never>?

    /// Derselbe 10s-Fortschritts-Ticker wie `PlayerScreen.startProgressTrackingIfNeeded`
    /// — sonst verliert ein Nutzer, der im PiP weiterschaut, seinen Fortschritt, weil
    /// der Screen-eigene Ticker in `onDisappear` gecancelt wird. Nicht mehr `private` (B-777):
    /// dieselbe Erweiterungsdatei schreibt auch dies.
    var progressTickerTask: Task<Void, Never>?

    /// Die Film-Runden der abgedockten Sitzung (B-908 P5a): Ticker und Abschlusssicherung lesen die aktuelle Runde; ein Replay im
    /// PiP-Fenster beginnt eine neue. Je Detach frisch (`startObserving`).
    var detachedFilmRounds = FilmRoundHolder()

    /// Der `ModelContainer`, mit dem `detachForPiP` zuletzt gestartet wurde — gehalten für den Fall,
    /// dass `register(_:)` diese (dann detachte) Session später als Orphan finalisieren muss.
    /// Invariante: nicht-`nil` GENAU wenn `isDetached == true`. Setter
    /// bleibt `private` (nur dieser Datei erlaubt zu schreiben); der Getter ist es nicht mehr
    /// (B-777, Muster `session`/`isDetached` oben): `PiPPlaybackHolder+DetachedObservation.swift`
    /// liest dies.
    private(set) var detachedContainer: ModelContainer?

    /// Registriert/aktualisiert die aktuell angezeigte AVKit-Session. Wird bei jedem Aufbau der
    /// Representable aufgerufen (auch im Normalfall ohne PiP) — DER Einstiegspunkt, an dem die
    /// Single-Session-Policy durchgesetzt wird: eine bereits DETACHTE
    /// alte Session mit ANDERER Engine wird zuerst sauber beendet, bevor die neue übernimmt.
    func register(_ newSession: Session) {
        finalizeOrphanedSessionIfNeeded(replacingWith: newSession)
        // Ein später Aufbau derselben Engine darf den bereits übertragenen Handle nicht ersetzen.
        // AVKit: derselbe Controller braucht den neuen Delegate stark gehalten.
        if isDetached, let current = session, current.engine === newSession.engine {
            switch (current.presentation, newSession.presentation) {
            case (.avkit(let old), .avkit(let new)):
                guard old.controller === new.controller else { return }
            }
            var refreshed = newSession
            refreshed.downloadLease = current.downloadLease
            session = refreshed
            return
        }
        session = newSession
    }

    /// Aktualisiert nur den Kandidaten des sichtbaren Players; detachter Besitz bleibt unberührt.
    func updateDownloadLease(
        _ downloadLease: DownloadLeaseHandle?, for engine: any PlaybackEngine
    ) {
        guard !isDetached, var current = session, current.engine === engine else { return }
        guard current.downloadLease !== downloadLease else { return }
        current.downloadLease = downloadLease
        session = current
    }

    /// `PlayerScreen.onDisappear`: PiP lief beim Schließen — Engine NICHT abreißen, der Holder
    /// wird alleiniger Besitzer UND startet Beobachtung + Fortschritts-Ticker.
    /// `container` kommt vom Screen (`modelContext.container`) — der Holder selbst ist kein View
    /// und hat keinen `@Environment`-Zugriff. Er wird auch für eine spätere Orphan-Finalisierung
    /// in `register(_:)` vorgehalten (`detachedContainer`).
    @discardableResult
    func detachForPiP(engine: any PlaybackEngine, container: ModelContainer) -> Bool {
        guard !isDetached, var current = session, current.engine === engine else { return false }
        if let screenLease = current.downloadLease {
            guard let holderLease = screenLease.transfer() else { return false }
            current.downloadLease = holderLease
            session = current
        }
        isDetached = true
        detachedContainer = container
        startObserving(container: container)
        return true
    }

    /// `true`, wenn GENAU diese Engine aktuell als PiP-Übergabe gehalten wird —
    /// `PlayerScreen.resolveAndLoad`s Cancellation-Sicherheitsnetz darf eine an den Holder
    /// übergebene Engine NICHT zusätzlich abreißen.
    func isHolding(_ engine: any PlaybackEngine) -> Bool {
        isDetached && session?.engine === engine
    }

    /// `PlayerScreen.onDisappear`: PiP lief NICHT — normaler Fall, der Screen reißt seine Engine
    /// selbst ab. Nur die Holder-Buchhaltung für DIESE Engine wird gekappt (ein zwischenzeitlich
    /// neu registrierter, andersartiger Eintrag bleibt unangetastet).
    func release(engine: any PlaybackEngine) {
        guard session?.engine === engine else { return }
        stopObserving()
        session = nil
        isDetached = false
        detachedContainer = nil
    }

    /// `AVPlayerViewControllerDelegate.playerViewControllerDidStopPictureInPicture` — reales Ende
    /// (kein Restore, z.B. Nutzer tippt das X im PiP-Fenster). Nur relevant, wenn der Holder gerade
    /// ALLEINIGER Besitzer ist (`isDetached`); läuft der Screen noch, ist dieser Aufruf ein No-op
    /// (der Screen baut in seinem eigenen `onDisappear` ab, sobald er tatsächlich schließt).
    /// Schreibt zuerst den letzten Fortschritt („Drei Ausgänge, ein
    /// Final-Write", siehe Klassendoku), DANN abbauen.
    func handlePiPStopped(engine: any PlaybackEngine) {
        finalizeIfHeld(engine: engine)
    }

    /// B-876 PR 6: Die Jugendschutz-Sperre beendet eine bereits übergebene Sitzung — über genau
    /// denselben Abschlussweg wie ein reales PiP-Ende (Fortschritt sichern, Engine abbauen,
    /// Anwesenheit abmelden, Download-Schutz freigeben). No-op, wenn der Holder diese Engine nicht
    /// (mehr) hält, damit ein zweiter Aufruf nichts doppelt abschließt.
    ///
    /// **Bekannte, dokumentierte Grenze (Nutzerentscheid 2026-11-15):** Bild-in-Bild, das der Nutzer
    /// vor der Sperre selbst abgedockt hat (Player geschlossen, Fenster läuft), erreicht diesen Weg
    /// nicht — das Sitzungsmodell kennt es nicht mehr. Es läuft nach der Rückkehr in die gesperrte
    /// App weiter; Antippen führt durch das Tor. Dafür gibt es bewusst keinen Zusatzcode.
    func terminateHeld(engine: any PlaybackEngine) {
        finalizeIfHeld(engine: engine)
    }

    private func finalizeIfHeld(engine: any PlaybackEngine) {
        guard isDetached, let session, session.engine === engine else { return }
        finalizeDetachedSession(session)
    }

    /// `AVPlayerViewControllerDelegate
    /// .restoreUserInterfaceForPictureInPictureStopWithCompletionHandler` — Nutzer tippt im
    /// PiP-Fenster auf „Zurück zur App". Nur relevant, wenn der Holder gerade alleiniger Besitzer
    /// ist — läuft der Screen noch (PiP startete, während die App im Vordergrund blieb, kein
    /// Handoff nötig), ist dieser Aufruf ein No-op; die bereits sichtbare UI zeigt ohnehin
    /// dieselbe Wiedergabe. Beendet die Holder-eigene Beobachtung/Ticker — der neu präsentierte
    /// `PlayerScreen` übernimmt beides wieder selbst (kein Doppel-Recorder) mit einem FRISCHEN
    /// Coordinator (der alte hängt nur noch inert an `restoreRequest`, bis
    /// `AppRootView`s `fullScreenCover` ihn beim nächsten Dismiss freigibt).
    func handleRestoreRequested(engine: any PlaybackEngine) {
        guard isDetached, let session, session.engine === engine else { return }
        stopObserving()
        restoreRequest = session
        self.session = nil
        isDetached = false
        detachedContainer = nil
    }

    /// Nicht mehr `private` (B-777): `startObserving(container:)` in
    /// `PiPPlaybackHolder+DetachedObservation.swift` ruft dies vor dem eigenen Neustart.
    func stopObserving() {
        stateObservationTask?.cancel()
        stateObservationTask = nil
        progressTickerTask?.cancel()
        progressTickerTask = nil
    }

    /// Eine bereits DETACHTE alte Session mit einer ANDEREN Engine als
    /// `newSession` sauber beenden, BEVOR sie überschrieben wird — letzter Fortschritts-
    /// Schnappschuss über `writeFinalProgressIfNeeded`, dann synchroner
    /// Teardown. Eine noch nicht-detachte alte Session (ihr Screen lebt noch) bleibt unangetastet —
    /// dessen `onDisappear` räumt selbst auf, sobald er tatsächlich schließt.
    private func finalizeOrphanedSessionIfNeeded(replacingWith newSession: Session) {
        guard isDetached, let old = session, old.engine !== newSession.engine else { return }
        finalizeDetachedSession(old)
    }

    /// Einziger Abschlussweg: Zustand synchron räumen, Fortschritt vor Teardown einfangen und
    /// anschließend den genau einmal wirksamen Download-Handle freigeben.
    /// Nicht mehr `private` (B-728): `PiPPlaybackHolder+Reset.swift` braucht denselben Weg.
    func finalizeDetachedSession(_ finishedSession: Session) {
        stopObserving()
        if let container = detachedContainer {
            writeFinalProgressIfNeeded(session: finishedSession, container: container)
        }
        finishedSession.engine.teardown()
        session = nil
        isDetached = false
        detachedContainer = nil
        // B-777: Diese Session zählte seit dem Detach ununterbrochen als „Player präsent" mit —
        // `PlayerScreen.handleDisappear` hat sie beim Abdocken bewusst NICHT abgemeldet
        // (`PlayerPresenceTracker`-Doku). Jeder Aufrufer hier prüft vorher `isDetached`, das
        // Gegenstück zur Anmeldung ist also garantiert genau einmal fällig.
        PlayerPresenceTracker.shared.unregister()
        if let downloadLease = finishedSession.downloadLease {
            Task { await downloadLease.release() }
        }
    }

    // `writeFinalProgressIfNeeded`, die Beobachtung der detachten Session
    // (`startObserving`/`startProgressTicker`) und ihre beiden Zustandszweige
    // (`handleDetachedPlaybackEnded`/`handleDetachedPlaybackResumed`) liegen seit B-777 in
    // `PiPPlaybackHolder+DetachedObservation.swift` (Dateilängen-Gate).
}

extension PiPPlaybackHolder: PiPHandoffHolding {
    // Die Protokollmethoden sind identisch mit den typisierten Einstiegen oben — der Holder
    // spricht `any PlaybackEngine`; die Extension bleibt als Port-Erfüllung.
}
