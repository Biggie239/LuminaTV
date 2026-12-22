/// **Ob dieser Build „laufende Sendung von vorn" (B-891, Archiv-Wiedergabe) überhaupt anbietet** —
/// die eine Build-Entscheidung (Muster `ParentalControlReleaseGate`).
///
/// Seit PR 6 `true` (Nutzerentscheid 2026-11-17: Freischaltung per TestFlight, Geräteabnahme im
/// TestFlight-Build). Rückweg: auf `false` setzen, `ArchivePlaybackReleaseGateTests` mitändern und
/// einen neuen Build ausliefern — erst dann erscheint keine Oberfläche und es entsteht keine
/// Archiv-Anfrage (ADR 0012).
public enum ArchivePlaybackReleaseGate {
    public static let isOfferedInThisBuild = true
}
