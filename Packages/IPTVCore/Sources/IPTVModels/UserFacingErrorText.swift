import Foundation

/// Sichtbarer Text zu einem Fehler — **niemals** aus dem Fehler selbst übernommen.
///
/// **ADR 0002.** `localizedDescription` ist Fremdtext: Das Betriebssystem, ein Anbieter oder eine
/// fremde Bibliothek setzen ihn frei zusammen, und er kann die scheiternde Adresse samt
/// Zugangsdaten enthalten. Aus einem Fehler wird deshalb nur gelesen, was strukturell keine
/// Adresse tragen kann — `domain` und `code`.
///
/// Der sichtbare Satz stammt aus einer **Positivliste** bekannter Kennungen; was dort nicht steht,
/// bekommt den neutralen Satz des Aufrufers und wird allein über den Zahlencode erkannt. Das ist
/// bewusst eine Positivliste und keine Filterregel: Eine Regel, die Fremdtext *bereinigt*, müsste
/// jede künftige Form vorhersehen, die eine Adresse annehmen kann — und wäre damit nie fertig.
///
/// Zwei Zeilen wie im Player: ein Satz für den Menschen, darunter Bereich und Zahlencode für die
/// Diagnose. Der Code bleibt unübersetzt — er ist eine Kennung, keine Sprache.
///
/// Eingeführt mit B-667; die Liste stammt aus dem Wiedergabepfad (B-661/PR #284), der sie seither
/// von hier bezieht.
public enum UserFacingErrorText {
    /// Der anzeigbare Text zu einem Fehler.
    ///
    /// - Parameters:
    ///   - error: Der Fehler. `nil` ergibt allein den Rückfallsatz — ohne Fehler gibt es keinen
    ///     Zahlencode, den man zeigen könnte.
    ///   - fallback: Der Satz für alles, was die Positivliste nicht kennt. Er gehört dem Aufrufer,
    ///     weil nur er weiß, was gerade misslungen ist — ein Import, ein Ladevorgang, eine
    ///     Übernahme von Zugangsdaten.
    ///   - extraReason: Zusätzliche Kennungen, die nur an dieser einen Aufrufstelle sinnvoll sind
    ///     (etwa AVFoundation im Wiedergabepfad). Wird nach der gemeinsamen Liste befragt.
    public static func message(
        for error: (any Error)?,
        fallback: String,
        extraReason: ((String, Int) -> String?)? = nil
    ) -> String {
        guard let error else { return fallback }
        let nsError = error as NSError
        let reason = reason(for: nsError, fallback: fallback, extraReason: extraReason)
        return "\(reason)\n\(codeTrail(of: nsError))"
    }

    /// Der Satz allein, ohne Zahlencode — für Stellen, an denen kein Platz für zwei Zeilen ist.
    public static func reason(
        for error: (any Error)?,
        fallback: String,
        extraReason: ((String, Int) -> String?)? = nil
    ) -> String {
        guard let error else { return fallback }
        return reason(for: error as NSError, fallback: fallback, extraReason: extraReason)
    }

    /// Die gemeinsame Positivliste. Bewusst kurz: Jeder Eintrag beschreibt einen Fall, der in einer
    /// Netzwerk-App wirklich vorkommt und den der Mensch davor unterschiedlich beantwortet.
    ///
    /// Ausschließlich `NSURLErrorDomain` — diese Fehler entstehen in jedem Modul, das etwas lädt.
    /// Kennungen, die nur einen Pfad betreffen, gehören als `extraReason` an dessen Aufrufstelle
    /// und nicht hierher.
    public static func knownReason(domain: String, code: Int) -> String? {
        switch (domain, code) {
        case (NSURLErrorDomain, NSURLErrorUserAuthenticationRequired):
            return String(localized: "Der Anbieter hat den Zugriff verweigert.")
        case (NSURLErrorDomain, NSURLErrorNotConnectedToInternet):
            return String(localized: "Keine Internetverbindung.")
        case (NSURLErrorDomain, NSURLErrorTimedOut):
            return String(localized: "Der Anbieter hat nicht rechtzeitig geantwortet.")
        case (NSURLErrorDomain, NSURLErrorCannotFindHost),
             (NSURLErrorDomain, NSURLErrorCannotConnectToHost):
            return String(localized: "Der Anbieter ist nicht erreichbar.")
        case (NSURLErrorDomain, NSURLErrorNetworkConnectionLost):
            return String(localized: "Die Verbindung ist abgerissen.")
        default:
            return nil
        }
    }

    /// Der gezielte Satz für Aktionen, die im Flugmodus zwangsläufig Internet brauchen.
    /// Andere Netzwerkfehler bleiben beim allgemeinen Rückfallsatz des jeweiligen Aufrufers.
    ///
    /// Welche Codes „kein Weg ins Netz" bedeuten, entscheidet ausschließlich
    /// `NoConnectionClassification` — die Begründung der Menge steht dort und soll nicht an zwei
    /// Orten gepflegt werden müssen.
    public static func offlineReason(for code: URLError.Code?) -> String? {
        guard NoConnectionClassification.indicatesNoConnection(code) else { return nil }
        return knownReason(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
    }

    /// **Der genaueste verfügbare Satz zu einem Netzcode — erst die feine, dann die grobe
    /// Auskunft** (B-744). `nil`, wenn keine der beiden Listen den Code kennt; dann gilt der
    /// neutrale Rückfallsatz des Aufrufers.
    ///
    /// **Warum es diese Reihenfolge gibt.** `offlineReason` beantwortet eine Ja/Nein-Frage: „hatte
    /// dieses Gerät einen Weg ins Netz?" Für kurze Abrufe reicht das. Ein Vorgang, der minutenlang
    /// überträgt, wird davon aber falsch beschrieben: Wird die App mitten im Transfer eingefroren,
    /// stirbt die Verbindung als `.networkConnectionLost` — und weil dieser Code laut
    /// `NoConnectionClassification` als „kein Netz" gilt, stand „Keine Internetverbindung." auf dem
    /// Schirm, während das WLAN nachweislich stand (am Gerät belegt, B-744). Der genauere Satz
    /// „Die Verbindung ist abgerissen." existierte die ganze Zeit in `knownReason` und wurde nur
    /// nicht gefragt.
    ///
    /// **Das ist ausdrücklich keine zweite Liste** — jene hat B-700 abgeschafft, und die Warnung
    /// davor gilt weiter. Es entsteht keine zweite Antwort auf „ist das Gerät offline?";
    /// `NoConnectionClassification` bleibt unangetastet und behält als zweite Stufe das letzte
    /// Wort. Gefragt wird nur zuerst der bereits vorhandene, genauere Textkatalog.
    ///
    /// **Die zweite Stufe ist tragend, nicht dekorativ.** `.dataNotAllowed` und
    /// `.internationalRoamingOff` kennt `knownReason` nicht, sie bedeuten aber sehr wohl „kein Weg
    /// ins Netz". Ohne die Offline-Stufe verlöre genau der Mobilfunk-Fall seine richtige Auskunft.
    ///
    /// **Wer das benutzt, trifft eine Produktentscheidung.** Kurze Abrufe (Wiedergabe, Serien,
    /// Metadaten) bleiben bewusst bei `offlineReason` — für sie ist der B-701-Kompromiss nicht
    /// spürbar, und ihre Meldungen sollen sich nicht ohne Anlass ändern.
    public static func detailedNetworkReason(for code: URLError.Code?) -> String? {
        guard let code else { return nil }
        return knownReason(domain: NSURLErrorDomain, code: code.rawValue) ?? offlineReason(for: code)
    }

    /// `NSCocoaErrorDomain 134060 · NSURLErrorDomain -1009` — Bereich und Code, sonst nichts.
    public static func codeTrail(of nsError: NSError) -> String {
        var trail = token(for: nsError)
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            trail += " · \(token(for: underlying))"
        }
        return trail
    }

    /// Bereiche, deren **Name** selbst gefahrlos angezeigt werden darf.
    ///
    /// B-667: `NSError.domain` ist keine strukturell
    /// sichere Kennung, sondern ein beliebiger String, den derjenige vergibt, der den Fehler
    /// wirft. Eine fremde Bibliothek darf dort die scheiternde Adresse hineinschreiben — womit
    /// die Zusage dieses Typs über den Umweg des Bereichsnamens gebrochen wäre.
    ///
    /// Deshalb auch hier eine Positivliste: Apples eigene, konstante Kennungen. Sie sind fest im
    /// System vergeben und können nichts über den Nutzer verraten. `AVFoundationErrorDomain` und
    /// `CoreMediaErrorDomain` stehen als Zeichenkette da, weil dieses Modul bewusst kein
    /// AVFoundation verlinkt; die Werte sind seit jeher stabil.
    public static let displayableDomains: Set<String> = [
        NSURLErrorDomain, NSCocoaErrorDomain, NSPOSIXErrorDomain,
        NSOSStatusErrorDomain, NSMachErrorDomain,
        "AVFoundationErrorDomain", "CoreMediaErrorDomain", "NSXPCConnectionErrorDomain"
    ]

    /// Steht anstelle eines nicht gelisteten Bereichsnamens. Der **Code** bleibt erhalten — er ist
    /// eine Zahl und kann nichts tragen; die Fehlersuche behält damit ihr Unterscheidungsmerkmal.
    ///
    /// Übersetzt, im Unterschied zum Zahlencode daneben: Der Code ist eine Kennung des Systems,
    /// dieser Platzhalter dagegen ein Wort, das der Mensch davor liest. Bewusst berechnet statt
    /// gespeichert — ein `static let` würde die Sprache beim ersten Zugriff einfrieren.
    public static var foreignDomainToken: String { String(localized: "fremder Bereich") }

    /// Öffentliche Variante von `token(for:)` für Aufrufer, die keinen `NSError` haben — etwa
    /// `AppResetError`, der Domain/Code bereits an der Quelle sanitisiert und persistiert (B-738).
    /// `domain: nil` und eine nicht gelistete Domain führen zum selben Platzhalter: Beide heißen
    /// „hier steht keine anzeigbare Domain".
    public static func token(domain: String?, code: Int) -> String {
        let shown = domain.map { displayableDomains.contains($0) ? $0 : foreignDomainToken } ?? foreignDomainToken
        return "\(shown) \(code)"
    }

    private static func token(for nsError: NSError) -> String {
        token(domain: nsError.domain, code: nsError.code)
    }

    /// Der verschachtelte Fehler zählt mit: Sowohl AVFoundation als auch SwiftData tragen den
    /// eigentlichen Grund regelmäßig nur dort.
    private static func reason(
        for nsError: NSError,
        fallback: String,
        extraReason: ((String, Int) -> String?)?
    ) -> String {
        if let known = lookup(domain: nsError.domain, code: nsError.code, extraReason: extraReason) {
            return known
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError,
           let known = lookup(domain: underlying.domain, code: underlying.code, extraReason: extraReason) {
            return known
        }
        return fallback
    }

    private static func lookup(
        domain: String,
        code: Int,
        extraReason: ((String, Int) -> String?)?
    ) -> String? {
        knownReason(domain: domain, code: code) ?? extraReason?(domain, code)
    }
}
