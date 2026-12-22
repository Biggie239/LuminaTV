import IPTVModels

/// Erzeugt eine konkrete `PlaybackEngine`-Instanz für ein `MediaItem` (T-005, aus B-210 vertagt).
///
/// Trennt zwei vorher in `PlayerScreen` verwobene Zuständigkeiten: die AUSWAHL, welche Engine
/// passt (`EngineRouter.preferredEngineKind` — bereits eine pure, getestete Funktion im Package,
/// siehe `EngineRouterTests`), und die ERZEUGUNG der konkreten Instanz. Letztere kann NICHT
/// vollständig im Package leben: VLCKit (seit B-930 D2-2 `VLCKit` 4.0.0-a26 per SwiftPM) hängt nur an
/// den App-Targets, damit die Paket-Tests das 910-MB-Binärziel nicht auflösen müssen. Aufrufer
/// (`PlayerScreen`) kennen deshalb nur noch dieses Protokoll — nicht mehr `EngineRouter` direkt; die
/// einzige konforme Implementierung sitzt im App-Layer (`AppPlaybackEngineFactory`, Apple/Shared) und
/// wird per `Environment` injiziert. Seit D2-2 gibt es dort keine `canImport`-Weiche und keinen stillen
/// AVKit-Rückfall mehr: ohne VLC baut die App nicht.
@MainActor
public protocol PlaybackEngineFactory {
    func makeEngine(for media: MediaItem) -> any PlaybackEngine
    /// Dieselbe Auswahl wie `makeEngine`, ohne eine Engine zu erzeugen. Was hier zurückkommt, muss die Art der Engine sein, die
    /// **effektiv** spielt, sonst meldet der Zap-Vergleich einen Engine-Wechsel, den die Sitzung
    /// sofort wieder einebnet.
    ///
    /// Nach der tatsächlichen Art einer bereits erzeugten Engine wird die Fabrik nicht mehr
    /// gefragt: Die beantwortet `PlaybackEngine.engineKind` an der Engine selbst.
    func engineKind(for media: MediaItem) -> EngineRouter.EngineKind
}
