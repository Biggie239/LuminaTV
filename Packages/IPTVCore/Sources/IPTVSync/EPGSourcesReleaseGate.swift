/// **Ob dieser Build die Liste eigener EPG-Quellen (B-905) anbietet** — die eine
/// Build-Entscheidung (Muster `ArchivePlaybackReleaseGate`).
///
/// Ab Version 2.0 freigeschaltet (`true`): Oberfläche, Lesereihenfolge, Abgleich, Automatik und
/// Kopplung sind aktiv. Rückweg bei einem Befund: auf `false` zurückstellen (Plan §22). Eine
/// Konstante ohne Zustand: Sie schreibt nichts, also gibt es auch beim Aus- und Wiedereinschalten
/// keinen Schreibvorgang (Plan §9.1, A31).
public enum EPGSourcesReleaseGate {
    public static let isOfferedInThisBuild = true
}
