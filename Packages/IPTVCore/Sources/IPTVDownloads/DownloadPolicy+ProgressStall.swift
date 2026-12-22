import Foundation
import IPTVModels

// Die Frist der Fortschritts-Überwachung auf dem teuren Pfad (B-735 PR 2) — eigener
// Dateischnitt nach dem Muster von `DownloadPolicy+Synthesis.swift`. Sie steht hier und nicht
// in `DownloadPolicy.swift`, weil jene Datei mit ihr über die Zeilengrenze liefe; die Regel
// selbst bleibt genau EINE Stelle.

extension DownloadPolicy {

    /// Wie lange ein Transfer auf dem **teuren** Pfad nach seinem ersten Byte stillstehen darf,
    /// bevor die Zeile in die Warteschlange zurückkehrt (B-735 PR 2).
    ///
    /// **Der Fall, den sie beantwortet:** Beim Wechsel WLAN → Mobilfunk wird korrekt nicht
    /// verdrängt — der Auftrag liegt auf einer Sitzung, die übertragen darf. Danach schaute
    /// niemand mehr hin: Die Erste-Byte-Frist fragt nur „je ein Byte?", und bei vorhandenem
    /// Bestand lautet die Antwort „Bytes angekommen". Ein Transfer, der **nach** den ersten Bytes
    /// verstummt, lief damit in die 24-Stunden-Frist, während die Zeile sichtbar auf „Wird
    /// geladen" stand.
    ///
    /// **Eigene Konstante, bewusst derselbe Wert.** Sie beantwortet eine eigene Frage; an
    /// `firstByteTimeout` oder `synthesizedPathWatchTimeout` gekoppelt ließe sich keine der drei
    /// je ändern, ohne die anderen mitzubegründen. Der Wert ist **keine neue geratene Grenze**: Er
    /// übernimmt die gemessene Begründung der Erste-Byte-Frist — deutlich über einem gesunden
    /// Zuwachs (erstes Byte über 5G nach 829 ms, Messreihe 2026-08-08), deutlich unter dem, was
    /// als Hänger gelesen wird.
    ///
    /// **Nicht im WLAN.** Dort ist Stillstand eine schwache Leitung, kein Befund — dieselbe
    /// Grenze wie bei der Erste-Byte-Frist.
    public static let progressStallTimeout: TimeInterval = 60
}
