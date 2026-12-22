import SwiftUI
import IPTVModels
import IPTVPlayback

/// Der Schalter „Nativen Player nutzen wenn möglich" (B-672) — **die eine Stelle, an der er
/// gelesen wird.**
///
/// **Was er tut.** Aus bedeutet: VLC spielt alles. An bedeutet: Formate, die AVKit nativ
/// beherrscht (HLS und progressive MP4/M4V/MOV), laufen wieder über den Systemplayer. **Ab Werk
/// steht er aus** — das ist der Kern des Produktentscheids vom 2026-08-07 (B-672).
///
/// **Warum er umgedreht wurde.** Vorher hieß er „Immer VLC verwenden" und war ein Werkzeug: Ohne
/// ihn ließ sich derselbe Titel nie über beide Wege prüfen, weil allein die Dateiendung entschied
/// — daran war die Beweisführung zu B-661 gescheitert. Er hat seinen Zweck erfüllt und dabei
/// gezeigt, dass VLC durchläuft, wo AVKit scheitert. Daraus wurde die Vorgabe.
///
/// **Der Preis steht in B-666** und gehört in jede Diskussion darüber: Auf dem VLC-Weg gibt es
/// kein AirPlay (Apple erlaubt den Knopf nur Apps mit Systemplayer), kein Bild-im-Bild und keine
/// Systemsteuerung. Wer das braucht, schaltet ihn ein.
///
/// **Eigener Speicherplatz, nicht der alte umgedeutet** (B-672): Der frühere Schlüssel
/// `playbackForcesVLC` bedeutete das **Gegenteil**. Würde er weiterverwendet, hieße ein gesetztes
/// „immer VLC" plötzlich „nativ wo möglich" — die Einstellung kehrte sich für jeden um, der sie je
/// angefasst hat, ohne dass es jemand merkt. Ein neuer Schlüssel mit eigener Vorgabe ist die
/// einzige Variante, die das ausschließt; der alte bleibt unberührt liegen und verfällt mit der
/// Zeit.
///
/// **Gerätelokal, bewusst nicht über CloudKit** — dieselbe Linie wie bei allen Verhaltensschaltern
/// (`AutoplayNextEpisodeSetting`): Die Präferenz darf je Gerät abweichen.
///
/// Wohnt hier statt in einer eigenen Datei, weil neue Dateien im App-Target einen
/// XcodeGen-Lauf verlangen und der die eingecheckte CocoaPods-Integration entfernt.
/// Die Nachbarschaft passt: Diese Datei verantwortet ohnehin die Engine-Auswahl.
enum PlaybackEngineOverride {
    static let key = "playbackPrefersNativePlayer"

    /// `bool(forKey:)` liefert für einen unbelegten Schlüssel `false` — genau die gewünschte
    /// Werkseinstellung, ohne sie zusätzlich registrieren zu müssen.
    static var prefersNativePlayer: Bool {
        UserDefaults.standard.bool(forKey: key)
    }

    /// Der Router für **jede** Frage nach der Engine-Art.
    ///
    /// Bewusst bei jedem Zugriff frisch gebaut, nicht einmal gespeichert: Der Schalter muss ohne
    /// App-Neustart wirken. Ein bei der Injektion eingefrorener Router hätte die Umstellung erst
    /// beim nächsten Kaltstart gezeigt — genau die halbe Wirkung, die einen Diagnoseschalter
    /// unbrauchbar macht.
    ///
    /// **Alle Aufrufstellen müssen ihn benutzen, nicht nur die Fabrik.** Die Zap-Logik entscheidet
    /// an der Engine-Art, ob sie die Engine neu bauen muss, und die Startmessung schreibt sie ins
    /// Protokoll. Läse eine davon weiter am nackten `EngineRouter()`, risse der Zap bei einem
    /// Wechsel auf einen MP4-Titel die laufende VLC-Wiedergabe ab, um danach wieder VLC zu bauen —
    /// und die Messung schriebe „avkit", während VLC spielt.
    static var router: EngineRouter {
        EngineRouter(prefersNativePlayer: prefersNativePlayer)
    }
}

/// Die gewählte Puffergröße des VLC-Wegs (B-671).
///
/// **Gerätelokal, bewusst nicht über iCloud** — dieselbe Linie wie beim Schalter darüber, hier mit
/// einem eigenen Grund: Die passende Stufe hängt am Netz *dieses* Geräts. Das iPhone im Mobilfunk
/// und die Apple TV am Kabel brauchen nicht dieselbe Antwort.
///
/// Wohnt aus demselben Grund wie `PlaybackEngineOverride` in dieser Datei: Eine neue Datei im
/// App-Target verlangt einen XcodeGen-Lauf, und der entfernt die eingecheckte
/// CocoaPods-Integration.
/// Ob ein Nachbar-Befehl den Live-Sender wechseln darf (B-718).
///
/// **Gerätelokal wie die beiden Schalter darüber**, und aus demselben Grund in dieser Datei: Eine
/// neue Datei im App-Target verlangt einen XcodeGen-Lauf, und der entfernt die eingecheckte
/// CocoaPods-Integration. Damit stehen jetzt alle drei Wiedergabe-Schlüssel an einem
/// Ort statt verstreut über den Player.
///
/// Ab Werk **an**: Das ist das heutige Verhalten, und ein Schalter darf es nicht stillschweigend
/// ändern. Er sperrt ausschließlich Wisch, VoiceOver-Aktion und Links/Rechts — nie die Senderliste.
enum LiveZapSetting {
    static let key = "playbackAllowsLiveZap"
}

/// Ob der Player beim Öffnen selbst ins Querformat dreht (B-779) — die Zwangsdrehung nur bei
/// **compact**-Fenstern (B-815). Der Schalter bleibt auf dem Duo sichtbar; die Falte setzt ihn aus.
///
/// **Ab Werk aus**, und das ist keine Vorsicht, sondern der Kern der Entscheidung
/// (Nutzerentscheid 2026-09-03): `requestGeometryUpdate` dreht auch dann, wenn der Nutzer die
/// Systemsperre für die Bildschirmdrehung eingeschaltet hat. Wer sie einschaltet, hat sich gegen
/// Drehen entschieden — eine App, die sich darüber hinwegsetzt, ohne dass jemand sie darum
/// gebeten hat, wirkt kaputt. Der Schalter macht daraus eine Wahl.
///
/// **Nur iPhone.** Auf dem iPad entfällt der Schalter (B-802, Geräteabnahme 2026-09-08): Ohne
/// den veralteten Vollbild-Zwang lässt sich die Drehung aus dem Hochformat nicht zuverlässig
/// erzwingen; der Player folgt dort der Gerätelage. Auf tvOS existiert der Begriff nicht.
///
/// Gerätelokal wie die übrigen Wiedergabe-Schlüssel und aus demselben Grund in dieser Datei: Eine
/// neue Datei im App-Target verlangt einen XcodeGen-Lauf, und der entfernt die eingecheckte
/// CocoaPods-Integration.
enum PlayerAutoRotateSetting {
    static let key = "playbackAutoRotatesToLandscape"

    /// Ein unbelegter Schlüssel liest sich als `false` — genau die Werkseinstellung, ohne dass ein
    /// Erststart erst etwas schreiben müsste.
    static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: key)
    }
}

/// Die beiden erweiterten Wiedergabe-Regler (B-785) — Werkzeuge fuer defekte Streams, keine
/// Verbesserungen. Beide lesen bei JEDEM Ladevorgang frisch (siehe `VLCPlaybackEngine.load`),
/// damit eine Umstellung ohne Kaltstart wirkt; ein eingefrorener Wert machte einen
/// Diagnoseschalter unbrauchbar (dieselbe Lehre wie beim VLC-Schalter aus B-672).
///
/// Gerätelokal wie die uebrigen Wiedergabe-Schluessel: Ob der Hardware-Decoder eines bestimmten
/// Geraets an einem Stream scheitert, ist eine Eigenschaft dieses Geraets — der Wert darf nicht
/// auf ein anderes wandern. Und in dieser Datei aus demselben Grund wie die Nachbarn: Eine neue
/// Datei im App-Target verlangt einen XcodeGen-Lauf, und der entfernt die eingecheckte
/// CocoaPods-Integration.
enum HardwareDecodingPreference {
    static let key = "playbackHardwareDecoding"

    /// Unbelegter ODER unbekannter Schluessel faellt auf VLCs Vorgabe zurueck — das deckt den
    /// Erststart genauso ab wie einen Wert aus einer aelteren Fassung.
    static var setting: HardwareDecodingSetting {
        UserDefaults.standard.string(forKey: key)
            .flatMap(HardwareDecodingSetting.init(rawValue:)) ?? .default
    }
}

/// Siehe `HardwareDecodingPreference` — dieselbe Begruendung fuer Ort und Geraetelokalitaet.
enum DeinterlacePreference {
    static let key = "playbackDeinterlace"

    static var setting: DeinterlaceSetting {
        UserDefaults.standard.string(forKey: key)
            .flatMap(DeinterlaceSetting.init(rawValue:)) ?? .default
    }
}

/// Bevorzugte Tonspur-Sprache für Filme und Serien (B-810).
///
/// Gerätelokal wie die übrigen Wiedergabe-Schlüssel: die passende Spur hängt am Stream und am
/// Gerät. In dieser Datei aus demselben Grund wie die Nachbarn — kein neuer App-Target-File ohne
/// XcodeGen-Hazard.
enum PreferredAudioLanguagePreference {
    static let key = "preferredAudioLanguage"

    static var setting: PreferredAudioLanguage {
        UserDefaults.standard.string(forKey: key)
            .flatMap(PreferredAudioLanguage.init(rawValue:)) ?? .default
    }
}

enum PlaybackBufferSetting {
    static let key = "playbackBufferLevel"

    /// Ein unbelegter oder unbekannter Schlüssel fällt auf die Werkseinstellung zurück — das deckt
    /// den Erststart genauso ab wie einen Wert, den eine ältere Fassung geschrieben hat.
    static var level: PlaybackBufferLevel {
        UserDefaults.standard.string(forKey: key)
            .flatMap(PlaybackBufferLevel.init(rawValue:)) ?? .default
    }
}

/// Einzige App-seitige Implementierung von `PlaybackEngineFactory` (T-005, aus B-210 vertagt) —
/// die konkrete Konsequenz aus dessen Protokoll-Doku: verdrahtet die pure Auswahl
/// (`EngineRouter.preferredEngineKind`, Package) mit der Erzeugung, die zwingend im App-Target
/// bleiben muss (VLCKit nur hier per CocoaPods verlinkt, siehe `VLCPlaybackEngine`-Doku). Ersetzt
/// das vormals in `PlayerScreen.makeEngine` inline liegende `switch` — Verhalten bewusst
/// unverändert (gleicher Fallback auf AVKit ohne Pods).
///
/// `@MainActor @Observable final class` statt Struct + eigenem `EnvironmentKey` (Muster wie
/// `ImportFlowController`/`PiPPlaybackHolder`, per `.environment(...)` injiziert): das Protokoll
/// selbst ist `@MainActor`-isoliert (`PlaybackEngine`-Erzeugung MUSS auf dem Main Actor laufen),
/// eine `any PlaybackEngineFactory`-Existenz ist damit nicht `Sendable` — ein eigener
/// `EnvironmentKey` mit `static let defaultValue: any PlaybackEngineFactory` kollidiert unter
/// Swift 6 strict concurrency mit genau dieser Nicht-Sendability (SwiftUIs generische
/// `Environment(_:)`-für-`Observable`-API kennt/verwaltet diesen Fall bereits, ein selbstgebauter
/// `EnvironmentKey` nicht). Keine beobachtete Mutation nötig (`@Observable` ist hier nur
/// Fahrschein für den Injection-Mechanismus, keine reaktive Nutzlast) — konsistent mit den beiden
/// bestehenden App-weiten Dependencies.
@MainActor @Observable
final class AppPlaybackEngineFactory: PlaybackEngineFactory {
    private let injectedRouter: EngineRouter?

    init(router: EngineRouter? = nil) {
        self.injectedRouter = router
    }

    /// B-663/B-672: bei jedem Zugriff frisch, damit der Schalter „Nativen Player nutzen wenn
    /// möglich" ohne App-Neustart wirkt. Die Fabrik wird einmal erzeugt und per `.environment`
    /// weitergereicht — ein bei der Injektion eingefrorener Router zeigte die Umstellung erst beim
    /// nächsten Kaltstart.
    private var router: EngineRouter {
        injectedRouter ?? PlaybackEngineOverride.router
    }

    func makeEngine(for media: MediaItem) -> any PlaybackEngine {
        switch router.preferredEngineKind(for: media) {
        case .avkit:
            return AVKitPlaybackEngine()
        case .vlc:
            return makeVLCEngine()
        }
    }

    /// B-930 D2-2: VLC ist für beide Apps eine zwingende Abhängigkeit — es gibt keinen stillen
    /// AVKit-Rückfall mehr. Der Systemplayer-Schalter (`EngineRouter`) bleibt die einzige Weiche.
    private func makeVLCEngine() -> any PlaybackEngine {
        VLCPlaybackEngine()
    }

    /// Vorhersage = Erzeugung (PR #469): beides folgt dem Router und kennt keinen Rückfall mehr.
    func engineKind(for media: MediaItem) -> EngineRouter.EngineKind {
        router.preferredEngineKind(for: media)
    }
}
