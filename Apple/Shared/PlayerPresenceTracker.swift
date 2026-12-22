import Foundation
import Observation

/// **B-777 (Nutzerentscheid 2026-09-03): Prozessweiter Merker „mindestens ein Player ist
/// präsent"**, damit die automatische Aktualisierung (B-773/B-774) niemals unter einem laufenden
/// Player startet — deren eigenes Vollbild legt sich sonst unter den Player und macht die ganze
/// App unbedienbar (`AppRootView.swift`s `.disabled(isBlockingOverlayPresented)` wirkt über die
/// Umgebung auch auf den `fullScreenCover`-präsentierten Player, und SwiftUI lässt einen so
/// deaktivierten Teilbaum von innen nicht wieder aktivieren).
///
/// **Warum EIN Merker statt acht.** Bislang hielt jede der acht Präsentationsstellen
/// (`ChannelRouting.swift`, `MovieDetailScreen`, `HomeScreen`, `SeriesDetailScreen`,
/// `M3USeriesDetailScreen`, `ChannelPlaybackSelection`, `AppRootView`, `DownloadsScreen`) ihren
/// eigenen Präsentations-Zustand — niemand kannte den anderen. Alle acht laufen aber durch
/// denselben `PlayerScreen`, dessen eigenem Lebenszyklus (`onAppear`/`handleDisappear`) dieser
/// Merker deshalb angehängt ist — eine Stelle statt acht.
///
/// **Singleton statt Umgebungsobjekt** (Muster `PlaylistStagingSignal`/`AutoRefreshArbiter`):
/// Anders als `pipHolder` (App-weites `@State` auf `AppRootView`, per `.environment(...)`
/// verteilt) braucht `PiPPlaybackHolder` selbst Schreibzugriff auf diesen Merker — und der hat
/// laut eigener Doku keinen `@Environment`-Zugriff, weil er kein View ist. Ein Singleton spart
/// eine zusätzliche Parameterkette durch `detachForPiP`/`finalizeDetachedSession`, nur um denselben,
/// ohnehin app-weit einmaligen Merker weiterzureichen.
///
/// **Bild-in-Bild zählt mit.** Wird `PlayerScreen` bei laufendem System-PiP geschlossen, übergibt
/// es die Engine an `PiPPlaybackHolder` (B-205/ADR 0003) — die Wiedergabe läuft weiter, nur ohne
/// sichtbaren `PlayerScreen`. Ein Vollbild der automatischen Aktualisierung wäre in diesem
/// Augenblick genauso falsch wie bei einem sichtbaren Player: Der Nutzer schaut aktiv etwas. Die
/// Registrierung wandert deshalb NICHT beim Schließen ab (`PlayerScreen.handleDisappear` lässt sie
/// stehen, sobald die Übergabe an den Holder glückt) — erst `PiPPlaybackHolder
/// .finalizeDetachedSession(_:)`, der EINE Abschlussweg für ein echtes PiP-Ende (X im PiP-Fenster,
/// Verdrängung durch einen neuen Stream, Wiedergabefehler, Reset), meldet ab. Ein PiP-Restore
/// (`AppRootView`s `fullScreenCover(item: $pipHolder.restoreRequest)`) präsentiert denselben
/// logischen Player erneut, OHNE erneut anzumelden (`PlayerScreen.resumeSession != nil` markiert
/// genau diesen Fall) — der Merker bleibt über die ganze Detach→Restore-Kette hinweg ununterbrochen
/// gezählt, statt zwischendurch kurz auf null zu fallen.
///
/// **Zähler statt Bool.** Bei einem Präsentations-Wechsel (z. B. ein neuer AVKit-Stream, der eine
/// bereits per PiP abgedockte alte Session verdrängt, `PiPPlaybackHolder
/// .finalizeOrphanedSessionIfNeeded`) kann kurz eine zweite Instanz existieren, bevor die erste
/// abgemeldet ist — `register()` der neuen liefe vor `unregister()`/`finalizeDetachedSession` der
/// alten. Ein Bool kippte dann fälschlich auf „kein Player mehr da"; ein Zähler bleibt bei 2 und
/// fällt erst mit der zweiten Abmeldung auf 0.
@MainActor @Observable
final class PlayerPresenceTracker {
    static let shared = PlayerPresenceTracker()

    private(set) var count = 0

    private init() {}

    /// `true`, solange irgendwo im Prozess ein Player sichtbar ist oder (siehe Klassendoku) eine
    /// Wiedergabe per Bild-in-Bild weiterläuft.
    var isPlayerPresent: Bool { count > 0 }

    func register() {
        count += 1
    }

    /// Kein Guard auf `count > 0`: Ein Aufruf ohne vorheriges `register()` wäre ein Programmfehler
    /// in der Paar-Disziplin oben (Doku `PlayerScreen`/`PiPPlaybackHolder`), kein regulärer
    /// Leerlauf, den man still abfangen sollte. `max(0, ...)` bleibt trotzdem als Sicherheitsnetz
    /// stehen — ein Merker, der unter 0 rutscht, wäre schlimmer als einer, der sich verzählt.
    func unregister() {
        assert(count > 0, "PlayerPresenceTracker.unregister() ohne vorheriges register()")
        count = max(0, count - 1)
    }
}

/// **Die eine Regel „nie starten, solange ein Player präsent ist" — an beiden Mutationsgrenzen**
/// (B-777).
///
/// **Warum ein benanntes Tor statt zweier Abfragen.** Dieselbe Fehlerklasse ist an diesem Feature
/// dreimal aufgetreten: Ein Zustand wird vor den `await`s geprüft, danach angewandt — und war
/// zwischenzeitlich ein anderer. Erst bei der Quellenkennung (PR #458), dann bei der
/// Gültigkeit derselben Auswertung, jetzt bei der Player-Präsenz. Eine weitere einzelne Abfrage
/// hätte die Klasse nicht geschlossen; der nächste Auslöser hätte sie wieder vergessen. Deshalb
/// liegt die Regel an genau einer Stelle und wird dort gerufen, wo etwas entsteht:
/// `SourceSwitchCoordinator.applyAutomaticRefreshEvaluation(_:source:)` — bevor ein Angebot
/// abgelegt wird (deckt Vordergrund-/Kaltstart- UND Wechsel-Auslöser ab, beide gehen dort durch).
///
/// Die frühere zweite Grenze vor dem stillen Start ist mit ihm entfallen: Eine zu alte Quelle wird
/// seit dem Nutzerentscheid vom 2026-10-13 gefragt, und der Import startet erst aus dem Dialog —
/// unter einem stehenden Dialog kann kein Player neu erscheinen.
///
/// **Abbruchkriterium für diese Fehlerklasse:** Wer künftig einen dritten Auslöser ergänzt, muss
/// nichts Neues wissen — er landet zwangsläufig an dieser Grenze. Eine Ablehnung
/// verbraucht ausdrücklich **nichts** (kein Ticket, keine Frist); das Nachholen beim Verschwinden
/// des Players übernimmt die reguläre neue Auswertung.
///
/// **Warum der Typ hier wohnt und nicht in einer `AppRootView`-Erweiterung**:
/// Die Regel liest ausschließlich den Merker oben und hat keine View-Abhängigkeit. Beim
/// Besitzer des Zustands ist die Abhängigkeitsrichtung für jeden künftigen Auslöser eindeutig —
/// wer starten will, fragt den Zustand, nicht die Oberfläche.
enum AutoRefreshStartGate {
    @MainActor
    static func mayStart() -> Bool {
        !PlayerPresenceTracker.shared.isPlayerPresent
    }
}
