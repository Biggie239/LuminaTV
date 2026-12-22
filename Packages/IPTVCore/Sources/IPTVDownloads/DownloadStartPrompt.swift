import Foundation
import IPTVModels

/// Was beim Antippen von „Herunterladen" geschehen soll (B-624, PR 5).
///
/// **Nur noch zwei Ausgänge** (B-656, Nutzerentscheid): Die Größenwarnung ist ersatzlos entfallen.
/// Sie beantwortete eine Frage, die niemand gestellt hatte — Speicherplatz ist am iPhone sichtbar
/// und wird vom System verwaltet —, und sie erzog dazu, Dialoge wegzutippen. Was übrig bleibt, ist
/// die eine Rückfrage, die wirklich Geld kosten kann.
public enum DownloadStartPrompt: Sendable, Equatable {
    /// Direkt einreihen — mit genau dieser Netzfreigabe.
    case start(allowsCellular: Bool)
    /// Teurer Pfad ohne Freigabe: erst fragen. Die Größe wird nur genannt, wenn sie bekannt ist.
    case askCellular(expectedByteCount: Int64?)
}

/// Dauerhafte Wünsche der Nutzerin, die vor jeder Einzelentscheidung stehen.
///
/// **Ein Verzicht auf eine Rückfrage, keine neue Fähigkeit.** Wer ihn setzt, sagt „ich weiß, was
/// ich tue" — die App fragt dann nicht mehr, tut aber nichts, was sie ohne die Einstellung nicht
/// auch täte.
///
/// Ein Typ mit einem Feld statt eines nackten `Bool`: Er ist die Naht, an der die Oberfläche ihre
/// gespeicherten Wünsche hereinreicht, und die bleibt auch mit nur einem Wunsch dieselbe. Der
/// zweite (`suppressesSizeWarning`) ist mit der Größenwarnung entfallen (B-656).
public struct DownloadStartPreferences: Sendable, Equatable {
    /// Downloads dürfen ohne Rückfrage über Mobilfunk laufen.
    public let alwaysAllowsCellular: Bool

    public init(alwaysAllowsCellular: Bool = false) {
        self.alwaysAllowsCellular = alwaysAllowsCellular
    }

    public static let askEveryTime = DownloadStartPreferences()
}

/// Die **einzige** Stelle, die „Dialog oder direkt einreihen?" beantwortet.
///
/// Als reine Rechnung im Paket, weil sie sonst in drei Bildschirmen dreimal leicht anders
/// entstünde — und weil nur hier prüfbar ist, dass eine Mobilfunk-Rückfrage wirklich nur dann
/// kommt, wenn sie Geld kostet.
///
/// **Ohne Uhr und ohne Netzbeobachtung:** Die Netzlage wird hereingereicht. Damit sind alle Fälle
/// ohne Warten reproduzierbar, auch die unangenehmen.
public enum DownloadStartPromptPlan {

    /// Eine Wiederholung kennt mehr als ein erster Start: Die Registry kann bereits die vom
    /// vorigen Transfer gemessene Größe und die damals erteilte Mobilfunk-Freigabe tragen.
    /// Beides kommt aus derselben Momentaufnahme, damit kein Aufrufer die Größe wieder auf `nil`
    /// setzt oder die Freigabe neu errät.
    public static func promptForRetry(
        download: DownloadSnapshot,
        networkClass: DownloadNetworkClass?,
        preferences: DownloadStartPreferences = .askEveryTime
    ) -> DownloadStartPrompt {
        prompt(
            allowsCellular: download.allowsCellular,
            expectedByteCount: download.expectedByteCount,
            networkClass: networkClass,
            preferences: preferences
        )
    }

    public static func prompt(
        allowsCellular: Bool,
        expectedByteCount: Int64?,
        networkClass: DownloadNetworkClass?,
        preferences: DownloadStartPreferences = .askEveryTime
    ) -> DownloadStartPrompt {
        // Die dauerhafte Freigabe wirkt wie eine bereits erteilte Einzelfreigabe — und sie wird
        // an den Auftrag **weitergegeben**, nicht nur für die Rückfrage unterdrückt. Sonst bliebe
        // die Zeile im Mobilfunk liegen, obwohl die Nutzerin genau das abgeschaltet hat.
        let allowsCellular = allowsCellular || preferences.alwaysAllowsCellular
        guard let networkClass else {
            // **Unbekannt heißt nicht teuer.** Vor der ersten Pfadmeldung wüsste eine
            // Mobilfunk-Rückfrage nicht, wovon sie redet — und die Warteschlange läuft ohnehin
            // erst an, wenn die Netzlage bekannt ist. Nichts behaupten, einreihen.
            return .start(allowsCellular: allowsCellular)
        }
        switch networkClass {
        case .offline:
            // Ohne Netz kostet nichts etwas; der Auftrag wartet, bis wieder eines da ist.
            return .start(allowsCellular: allowsCellular)
        case .expensive where !allowsCellular:
            // Der einzige Fall, in dem gefragt werden MUSS: teurer Pfad, keine Freigabe.
            return .askCellular(expectedByteCount: expectedByteCount)
        case .expensive, .unrestricted:
            // **Kein Größendialog mehr** (B-656): Ist die Netzfrage geklärt, wird eingereiht.
            return .start(allowsCellular: allowsCellular)
        }
    }
}
