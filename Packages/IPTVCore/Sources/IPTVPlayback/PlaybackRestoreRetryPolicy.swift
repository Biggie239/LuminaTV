/// Entscheidet, ob ein Wiederholen nach einer PiP-Rückkehr eine neue Engine auflösen muss.
/// Eine übernommene Engine darf nur den ersten Restore-Versuch bedienen. Ist sie danach in den
/// Fehlerzustand gelaufen, ist sie bereits abgebaut und ein erneutes Andocken wäre wirkungslos.
public enum PlaybackRestoreRetryPolicy {
    public static func shouldResolveFreshEngine(isRestoring: Bool) -> Bool {
        isRestoring
    }
}
