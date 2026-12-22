import Foundation
import IPTVModels

// Die Regeln rund um die **synthetisierte** Adresse (B-676 PR B, ADR 0004) — eigener Dateischnitt
// nach dem Muster der übrigen Erweiterungen. Getrennt liegt nur der Quelltext: Es sind dieselben
// reinen Entscheidungen ohne Speicher, ohne Dateisystem und ohne Uhr.

extension DownloadPolicy {

    /// Muss ein Versuch mit **synthetisierter** Adresse verdrängt und roh neu gestartet werden?
    ///
    /// **Die Pflicht-Neustart-Regel aus ADR 0004.** Eine selbst synthetisierte IPv6-Adresse ist nur
    /// im Netz ihrer Entstehung routbar: Sie entsteht aus dem NAT64-Präfix genau dieses Netzes.
    /// Verlässt das Gerät den teuren Pfad, zeigt sie ins Leere — und zwar **stumm**, denn genau
    /// diese Stille war der Ausgangsbefund von B-676. Der Transfer würde bis zur 24-Stunden-Frist
    /// weiterlaufen, ohne je ein Byte zu liefern.
    ///
    /// **Der Preis war Fortschrittsverlust** — bis B-735. Die Regel beantwortet weiterhin, OB der
    /// Versuch auf diesem Pfad neu starten muss; WANN das geschieht, entscheidet der
    /// Lebensbeweis (`synthesizedPathWatchTimeout`). Ein liefernder Transfer wird nicht
    /// verdrängt. Unter `offline` ist nichts zu retten — dort greift die Regel nicht, weil kein
    /// Ersatz starten könnte.
    ///
    /// **Nur der Klassenwechsel, nicht jeder Netzwechsel** (Nutzerentscheid 2026-08-08): Ein
    /// anderes Netz derselben Klasse — Hotspot, anderes WLAN, Roaming — bliebe unerkannt. Dafür
    /// gäbe es auf iOS kein ehrliches Signal, und der verbleibende Fall steht als Grenze in
    /// ADR 0004: Er endet unter der 24-Stunden-Frist, und vor dem ersten Byte fängt ihn ohnehin
    /// die Erste-Byte-Frist ab.
    public static func shouldRestartRaw(
        usesSynthesizedAddress: Bool, on networkClass: DownloadNetworkClass
    ) -> Bool {
        guard usesSynthesizedAddress else { return false }
        return networkClass == .unrestricted
    }

    /// Endet dieses Scheitern eines **synthetisierten** Versuchs im sichtbaren Warten statt im
    /// Fehler? (B-676 PR B, ADR 0004)
    ///
    /// **Der Heilversuch ist ein Versuch auf einem Pfad, der nachweislich Probleme macht.** Bricht
    /// er auf der Leitung ab, ist „Fehlgeschlagen" die falsche Auskunft: Im WLAN läuft derselbe
    /// Download. Die zugesagte Regel „jeder Fehlerpfad endet im Rückfall" gilt deshalb auch hier —
    /// sonst hielte sie nur für die stillen Fälle, nicht für den lauten.
    ///
    /// **Aber nicht für alles.** Was der Anbieter inhaltlich liefert, ändert sich im WLAN nicht —
    /// eine Fehlerseite bleibt eine Fehlerseite, und ein voller Speicher wird nicht leerer. Diese
    /// Zeilen scheitern weiterhin sichtbar, statt eine Hoffnung zu wecken, die niemand einlöst.
    /// **Ohne Bedingung an die aktuelle Netzlage**: Sie kann längst gewechselt
    /// haben, wenn die Meldung eintrifft — beim Umschalten ins WLAN setzt die Netzmeldung die
    /// Klasse, bevor die Verdrängung persistiert ist, und vor der ersten Pfadmeldung ist sie
    /// überhaupt unbekannt. Ein synthetisierter Versuch existiert ohnehin nur, weil das Gerät auf
    /// einem teuren Pfad war; die Marke blockiert im WLAN nichts. Die Klasse mitzuprüfen hätte den
    /// Transfer in genau diesen Fenstern terminal scheitern lassen, statt ihn neu starten zu lassen.
    ///
    /// **Korrektur (B-686):** Hier stand zusätzlich, die Marke werde „beim nächsten Anlauf
    /// gelöscht". Das gilt nur im Unbeschränkten. Auf dem teuren Pfad ist eine markierte Zeile gar
    /// nicht wählbar (`DownloadPolicy.isRunnable`, gattert in `DownloadRegistry+Claim`), und
    /// gelöscht wird die Marke erst durch einen Start — den es dort nicht geben kann. Es gibt also
    /// keinen „nächsten Anlauf", der sie aufhebt.
    ///
    /// Für diese Funktion bleibt es dennoch bei „ohne Bedingung an die Netzlage": Was hier fehlen
    /// könnte, ist nicht die Klasse, sondern die **Epoche** — ein synthetisiertes Scheitern aus
    /// einem Netz, das es nicht mehr gibt, begründet keine Zurückstellung. Diese Frage beantwortet
    /// die Nachbedingung beider Schreibtüren
    /// (`DownloadCoordinator.settleAndDropStallFromEndedEpoch`), nicht diese Regel: Sie sitzt dort,
    /// wo die Marke landet, und deckt damit auch die Wege, die gar keinen Auslöser haben.
    /// **`afterSpentHealing` (B-719 PR 1) hält diese Zusage über die Umkehrung hinweg.** Seit im
    /// teuren Netz zuerst geheilt wird, ist der **letzte** Versuch einer Zeile der direkte; die
    /// Adressform allein trüge die Regel dann nicht mehr, und ein Download, der bis dahin geduldig
    /// auf WLAN gewartet hätte, endete als harter Fehler. Gemeint ist beide Male dasselbe: In
    /// dieser Netz-Epoche wurde für diese Zeile umgeschrieben, das Scheitern kann also an unserer
    /// Adresse liegen — und im WLAN läuft derselbe Download.
    ///
    /// Der Vorgabewert `false` lässt jeden Aufrufer unberührt, der die Frage nicht stellen kann.
    public static func stallsInsteadOfFailing(
        _ reason: DownloadFailureReason, usesSynthesizedAddress: Bool,
        afterSpentHealing: Bool = false
    ) -> Bool {
        guard usesSynthesizedAddress || afterSpentHealing else { return false }
        return isTransportLevel(reason)
    }

    /// **Ob ein Fehlschlag dem Netz zuzurechnen ist statt dem Titel** (B-719).
    ///
    /// Dieselbe Menge, die auch die Zurückstellung trägt — bewusst als **eine** Formulierung: Beide
    /// Regeln beantworten dieselbe Frage („lag es am Transport?"), und zwei Listen liefen früher
    /// oder später auseinander. Was hier fehlt, ist die Bedingung, unter der die Antwort gilt; die
    /// steht an der Aufrufstelle, weil sie für Zurückstellung und Wiedereinreihung verschieden ist.
    ///
    /// Ausdrücklich NICHT enthalten: Ein Format-, Ablage- oder Quellenfehler. Der bliebe im neuen
    /// Netz derselbe, und ihn zu wiederholen ergäbe eine Schleife statt einer Heilung.
    public static func isTransportLevel(_ reason: DownloadFailureReason) -> Bool {
        switch reason {
        case .networkUnavailable, .timedOut, .transferFailed, .transferInterrupted:
            return true
        case .unsupportedFormat, .notMedia, .storageUnavailable, .sourceUnavailable, .fileMissing:
            return false
        }
    }
}
