import Foundation
import IPTVModels
import IPTVSync
import SwiftUI
import IPTVDownloads

/// Wie ein Download-Zustand aussieht und klingt (B-624, PR 5).
///
/// **Reine Werte, eine Quelle für zwei Oberflächen.** Die Zeile in der Downloads-Liste und der
/// Knopf an der Detailseite zeigen denselben Zustand; entstünden ihre Texte getrennt, sagten sie
/// über kurz oder lang Verschiedenes über dieselbe Zeile.
///
/// **Jede Aussage hat eine gesprochene Fassung.** Symbol und Farbe allein sind für VoiceOver
/// unsichtbar, und Farbe allein darf ohnehin nie die einzige Information tragen.
///
/// **Achtung, blinder Fleck der Lokalisierungsprüfung:** Die Texte hier stehen als Argumente an
/// einer Hilfsfunktion, nicht als Literale in Aufrufposition. Die Prüfung
/// findet sie deshalb **nicht** — ein fehlender Eintrag in `Localizable.xcstrings` fiele hier nicht
/// auf, sondern erst im laufenden Betrieb an einem deutschen Text in der englischen App. Wer hier
/// einen Zustand oder Grund ergänzt, trägt ihn von Hand in **beide** Tabellen ein.
enum DownloadStatusPresentation {

    struct RowState {
        let title: LocalizedStringKey
        /// Für VoiceOver bereits aufgelöst — ein `LocalizedStringKey` lässt sich nicht vorlesen.
        let spokenTitle: String
        let systemImage: String
        let tint: Color
    }

    /// Der sichtbare Zustand einer Zeile.
    ///
    /// **„Wartet auf anderes Netz" ist abgeleitet, kein gespeicherter Zustand** (B-683;
    /// Entwurfsentscheidung aus
    /// PR 1): Eine wartende Zeile ohne Mobilfunk-Freigabe auf einem teuren Pfad wartet genau
    /// darauf. Ein eigener Zustand dafür müsste bei jeder Netzänderung nachgeführt werden und
    /// liefe unweigerlich der Wirklichkeit hinterher.
    ///
    /// **„Wird geladen" beginnt erst mit dem ersten Byte** (B-719). Davor heißt es „Verbindung wird
    /// aufgebaut" — auch das ist abgeleitet, aus der ohnehin angezeigten Byte-Zahl. Der Anlass ist
    /// gemessen: Im Mobilfunk kann der erste Anlauf über eine Minute lang kein einziges Byte
    /// bringen, während die App die Adresse selbst übersetzt. „Wird geladen" bei null Bytes und
    /// stehendem Balken liest sich in dieser Minute als Totalausfall.
    ///
    /// **Bewusst netzunabhängig** (Nutzerentscheid 2026-08-16): Ein hängender Start ist im WLAN
    /// derselbe Vorgang und verdient dieselbe Auskunft. Eine Sonderregel für den teuren Pfad wäre
    /// zudem eine Aussage über die Ursache, die diese Ebene gar nicht kennt.
    ///
    /// **Und bewusst OHNE eigenen Text für den übersetzten zweiten Anlauf** (derselbe Entscheid):
    /// Seit dem persistierten Merker aus B-719 kann schon der **erste** Anlauf übersetzt starten.
    /// Ein Text wie „Neuer Versuch" behauptete dort einen gescheiterten Vorgänger, den es nie gab —
    /// und ein Feld, das beide Fälle unterscheidet, wäre genau der nachlaufende Zustand, den diese
    /// Datei mit „Wartet auf anderes Netz" schon einmal vermieden hat.
    static func rowState(
        status: DownloadStatus, allowsCellular: Bool, cellularStalled: Bool,
        networkClass: DownloadNetworkClass?, byteCount: Int64,
        suspensionReason: DownloadSuspensionReason? = nil,
        persistedByteCount: Int64? = nil,
        blockingDevice: String? = nil
    ) -> RowState {
        switch status {
        case .queued, .suspended:
            return waitingState(
                status: status, allowsCellular: allowsCellular, cellularStalled: cellularStalled,
                networkClass: networkClass,
                // Der gespeicherte Stand, nicht die Live-Zahl: Eine nicht fortsetzbare Pause hat ihn
                // auf 0 gesetzt, während ein alter Live-Eintrag noch eine Zahl zeigen kann.
                suspension: Suspension(
                    reason: suspensionReason, keepsBytes: (persistedByteCount ?? byteCount) > 0,
                    blockingDevice: blockingDevice
                )
            )
        case .preparing, .downloading:
            guard byteCount > 0 else {
                return state(
                    "Verbindung wird aufgebaut", image: "arrow.down.circle.dotted",
                    tint: .accentColor
                )
            }
            return state("Wird geladen", image: "arrow.down.circle", tint: .accentColor)
        case .finishing:
            return state("Wird abgeschlossen", image: "arrow.down.circle", tint: .accentColor)
        case .preempting, .cancelling:
            return state("Wird angehalten", image: "pause.circle", tint: .secondary)
        case .removing:
            return state("Wird entfernt", image: "trash", tint: .secondary)
        case .interrupted:
            // Bewusst nicht „Fehlgeschlagen": Der Beweis steht noch aus, und die Zeile kann sich
            // noch von selbst vollenden, wenn die Abschlussmeldung nachkommt.
            //
            // **Und bewusst ohne Handlungsaufforderung im Text** (B-721): Dieser Wert
            // beschreibt einen ZUSTAND und wird von zwei Oberflächen gelesen — der Zeile in der
            // Downloads-Liste und dem Knopf an der Detailseite. Der Knopf trägt in bestimmten
            // Lagen eine andere Aktion (bei entfernter Quelle „Entfernen"), und sein gesprochenes
            // Etikett setzt sich aus genau diesem Text zusammen. Ein „erneut versuchen" darin
            // forderte dort zu etwas auf, was der Knopf gar nicht tut. Dass ein Tippen nötig ist,
            // sagt die Downloads-Zeile deshalb mit einem sichtbaren Knopf statt mit Worten.
            return state("Unterbrochen", image: "exclamationmark.arrow.circlepath", tint: .orange)
        case .completed:
            return state("Verfügbar offline", image: "checkmark.circle.fill", tint: .green)
        case .failed:
            return state("Fehlgeschlagen", image: "exclamationmark.triangle.fill", tint: .red)
        case .cancelled:
            return state("Abgebrochen", image: "xmark.circle", tint: .secondary)
        }
    }

    /// **Die Auskunft richtet sich danach, worauf die Zeile wirklich wartet** (B-657).
    ///
    /// Ohne Freigabe für teure Netze kann sie ausschließlich auf einem nicht als teuer eingestuften
    /// Pfad starten.
    /// Ein persönlicher Hotspot kann technisch WLAN und trotzdem teuer sein; „Wartet auf WLAN"
    /// wäre dort deshalb falsch. „Anderes Netz" benennt den nötigen Wechsel, ohne einen bestimmten
    /// Anschlusstyp oder eine garantierte Kostenfreiheit zu erfinden.
    ///
    /// Mit Freigabe und ohne Netz wäre derselbe Text dagegen falsch: Die Zeile liefe auch mobil
    /// los, und „Wartet auf anderes Netz" schickte die Nutzerin auf einen unnötigen Wechsel.
    ///
    /// **Unbekannte Netzlage bleibt bewusst unbenannt** (`nil`, bis zur ersten Pfadmeldung nach dem
    /// Kaltstart): „keine Verbindung" wäre dort eine Behauptung ohne Grundlage — dieselbe Regel,
    /// nach der der Scheduler in diesem Zustand gar nichts tut.
    ///
    /// **Die zurückgestellte Zeile wartet ebenfalls auf ein anderes Netz** (B-676): Sie hat die
    /// Freigabe für teure Netze, aber ihr letzter Versuch hat dort kein einziges Byte gebracht, und
    /// die Auswahl übergeht sie auf dem teuren Pfad deshalb. „In der Warteschlange" wäre dann die
    /// falsche Auskunft — es steht nichts vor ihr, es fehlt ein anderer Netzpfad. Der Text ist
    /// derselbe wie beim nicht freigegebenen Fall, weil die Nutzerin dasselbe tun kann und
    /// derselbe Wechsel sie löst.
    private static func queuedState(
        allowsCellular: Bool, cellularStalled: Bool, networkClass: DownloadNetworkClass?
    ) -> RowState {
        switch (allowsCellular && !cellularStalled, networkClass) {
        case (false, .expensive), (false, .offline):
            return state("Wartet auf anderes Netz", image: "wifi.exclamationmark", tint: .orange)
        case (true, .offline):
            return state("Wartet auf Verbindung", image: "wifi.exclamationmark", tint: .orange)
        default:
            return state("In der Warteschlange", image: "clock", tint: .secondary)
        }
    }

    /// Was die Zeile über ihre Zurückstellung weiß (B-859) und darüber, wer sie gerade aufhält
    /// (B-860: Name des anderen Geräts, zur Laufzeit gemeldet).
    private struct Suspension {
        let reason: DownloadSuspensionReason?
        let keepsBytes: Bool
        let blockingDevice: String?
    }

    /// Beide Zustände warten; woran es liegt, entscheidet der Zustand (B-859).
    private static func waitingState(
        status: DownloadStatus, allowsCellular: Bool, cellularStalled: Bool,
        networkClass: DownloadNetworkClass?, suspension: Suspension
    ) -> RowState {
        if status == .suspended {
            return suspendedState(
                suspension.reason, keepsBytes: suspension.keepsBytes,
                blockingDevice: suspension.blockingDevice
            )
        }
        // B-860: Eine wartende Zeile, die nur wegen eines anderen Geräts nicht startet, nennt es.
        if let blockingDevice = suspension.blockingDevice {
            return state(
                "Wartet, \(blockingDevice) nutzt den Zugang", image: "person.2.circle", tint: .orange
            )
        }
        return queuedState(
            allowsCellular: allowsCellular, cellularStalled: cellularStalled,
            networkClass: networkClass
        )
    }

    /// **Die Zeile wartet auf die Nutzerin, nicht auf das Netz** (B-859). „Zugang wird gerade
    /// anderswo genutzt" nennt die Ursache, ohne einen Schuldigen zu behaupten; „Jetzt fortsetzen"
    /// steht am Knopf. Ohne Grund ist die Zeile bereits freigegeben und wartet auf den Platz.
    ///
    /// **Die Pause für die eigene Wiedergabe unterscheidet ehrlich nach gespeichertem Stand**
    /// (B-859, B-967): Mit behaltenem Byte-Stand ist der Download pausiert; bei 0 gespeicherten
    /// Bytes (frisch geparkter Start oder nicht fortsetzbare Pause) wartet er, bis die Wiedergabe
    /// endet — ohne fälschlich einen Abbruch für einen noch nicht begonnenen Start zu melden.
    /// Abgeleitet aus dem gespeicherten Byte-Stand, kein eigenes Feld.
    ///
    /// **Ein anderes Gerät (B-860):** Der Name kommt zur Laufzeit vom Koordinator und wird nie
    /// gespeichert. Fehlt er (die Gegenseite ist gerade verfallen, der Strom noch nicht
    /// angekommen), steht die neutrale Fassung ohne Namen — nie ein erfundener.
    private static func suspendedState(
        _ reason: DownloadSuspensionReason?, keepsBytes: Bool, blockingDevice: String?
    ) -> RowState {
        switch reason {
        case .accessContended:
            return state(
                "Zugang wird gerade anderswo genutzt", image: "person.2.circle", tint: .orange
            )
        case .ownPlayback:
            return keepsBytes
                ? state("Pausiert, bis die Wiedergabe endet", image: "pause.circle", tint: .orange)
                : state("Wartet, bis die Wiedergabe endet", image: "clock", tint: .orange)
        case .remoteDevice:
            return remoteDeviceState(keepsBytes: keepsBytes, device: blockingDevice)
        case nil:
            return state("In der Warteschlange", image: "clock", tint: .secondary)
        }
    }

    private static func remoteDeviceState(keepsBytes: Bool, device: String?) -> RowState {
        let restart = "arrow.counterclockwise.circle"
        switch (keepsBytes, device) {
        case let (true, device?):
            return state("Pausiert, \(device) nutzt den Zugang", image: "pause.circle", tint: .orange)
        case (true, nil):
            return state(
                "Pausiert, ein anderes Gerät nutzt den Zugang", image: "pause.circle", tint: .orange
            )
        case let (false, device?):
            return state(
                "Abgebrochen, startet neu, wenn \(device) den Zugang freigibt",
                image: restart, tint: .orange
            )
        case (false, nil):
            return state(
                "Abgebrochen, startet neu, wenn ein anderes Gerät den Zugang freigibt",
                image: restart, tint: .orange
            )
        }
    }

    private static func state(
        _ key: String.LocalizationValue, image: String, tint: Color
    ) -> RowState {
        RowState(
            title: LocalizedStringKey(String(localized: key)),
            spokenTitle: String(localized: key),
            systemImage: image,
            tint: tint
        )
    }

    struct FailureText {
        let subtitle: LocalizedStringKey
        let spokenSubtitle: String
    }

    static func failureText(_ reason: DownloadFailureReason?) -> FailureText {
        switch reason {
        case .networkUnavailable:
            return text("Keine Verbindung")
        case .timedOut:
            return text("Zeitüberschreitung")
        case .storageUnavailable:
            return text("Kein Speicherplatz")
        case .transferFailed:
            return text("Übertragung fehlgeschlagen")
        case .transferInterrupted:
            return text("Übertragung unterbrochen")
        case .unsupportedFormat:
            return text("Format wird nicht unterstützt")
        case .notMedia:
            return text("Der Anbieter hat keine Mediendatei geliefert")
        case .sourceUnavailable:
            return text("Quelle nicht verfügbar")
        case .fileMissing:
            return text("Datei nicht mehr vorhanden")
        case nil:
            return text("Fehlgeschlagen")
        }
    }

    private static func text(_ key: String.LocalizationValue) -> FailureText {
        FailureText(
            subtitle: LocalizedStringKey(String(localized: key)),
            spokenSubtitle: String(localized: key)
        )
    }

    /// Die Fortschrittszeile.
    ///
    /// Ohne bekannte Gesamtgröße wird das **gesagt**, statt eine Prozentzahl zu erfinden: Viele
    /// Anbieter liefern keine Größe mit, und eine geratene Angabe wäre schlechter als keine.
    static func progressText(byteCount: Int64, expectedByteCount: Int64?) -> String? {
        guard byteCount > 0 || expectedByteCount != nil else { return nil }
        let loaded = format(byteCount)
        guard let expectedByteCount, expectedByteCount > 0 else {
            return String(localized: "\(String(loaded)) — Größe unbekannt")
        }
        return String(localized: "\(String(loaded)) von \(String(format(expectedByteCount)))")
    }

    /// Anteil zwischen 0 und 1 — nur bei bekannter Größe. `nil` heißt: unbestimmter Balken.
    static func progressFraction(byteCount: Int64, expectedByteCount: Int64?) -> Double? {
        guard let expectedByteCount, expectedByteCount > 0, byteCount >= 0 else { return nil }
        return min(1, Double(byteCount) / Double(expectedByteCount))
    }

    private static func format(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useMB, .useGB]
        return formatter.string(fromByteCount: bytes)
    }
}
