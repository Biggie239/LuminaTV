import Foundation

/// **Was der Nutzer erfahren soll, wenn der Abhol-Weg endgültig aufgegeben hat** (B-794, B-822,
/// B-902).
///
/// Bis B-794 merkte sich der Vendor das Aufgeben in `haltedReason` — und **niemand las es**. Wer
/// keinen Schlüssel bekam, sah keine Meldung, sondern nur fehlende Inhalte. Genau so entstand
/// B-793, und dort war der Melder der Entwickler selbst.
///
/// Es gibt **keinen Ausweg über einen eigenen Schlüssel** (F3). Der Hinweis erklärt deshalb nur,
/// was los ist. Die Texte nennen keine Quelle und gelten für den TMDB-Schlüssel unverändert; ihre
/// Schlüssel (`keyVendingNotice.tmdb.*`) tragen den freigegebenen Wortlaut unverändert (seit B-902 PR 8 unter dem TMDB-Namen).
public enum MetadataKeyVendingNotice: Sendable, Equatable, CaseIterable {
    /// Diese Installation ist gesperrt.
    case blocked
    /// Apples Nachweis hat nicht überzeugt — bis zum nächsten Start ist Ruhe, dann wird es erneut
    /// versucht.
    case untrusted
    /// Apples Echtheitsprüfung steht auf diesem Gerät nicht zur Verfügung.
    case unsupported

    /// **Schlüssel der Hinweistexte** in beiden Sprachtabellen
    /// (`Apple/Shared/Localizable.xcstrings`). Der Wortlaut ist vom Nutzer freigegeben
    /// (2026-10-15).
    ///
    /// Bewusst ein Schlüssel mit Punkten und kein deutscher Satz (anders als die übrige Tabelle):
    /// So lässt sich der freigegebene Text ändern, ohne dass jede Aufrufstelle mitzieht.
    public var localizationKey: String {
        switch self {
        case .blocked: "keyVendingNotice.tmdb.blocked"
        case .untrusted: "keyVendingNotice.tmdb.untrusted"
        case .unsupported: "keyVendingNotice.tmdb.unsupported"
        }
    }
}

/// Entscheidet, **ob** ein Hinweis fällig ist. Bewusst hier und nicht in der Oberfläche: Für
/// `Apple/Shared` gibt es kein Testziel, und die Regel hat zwei Eingänge, von denen einer leicht
/// vergessen wird.
public enum KeyVendingNoticeRule {
    /// - Parameters:
    ///   - haltedReason: Warum der Abhol-Weg endgültig aufgegeben hat (`MetadataKeyVendor.haltedReason`),
    ///     oder `nil`.
    ///   - hasUsableKey: Ob die App **jetzt** mit einem Schlüssel arbeiten kann
    ///     (`TMDBKeyConfiguration.resolvedKey` ist nicht `nil`).
    ///
    /// - Returns: Der fällige Hinweis, oder `nil`, wenn keiner angebracht ist.
    ///
    /// **Ein gesetzter `haltedReason` allein rechtfertigt keinen Hinweis.** Er kann anliegen,
    /// während ein früher geholter Schlüssel noch im Schlüsselbund liegt (er wird bei einem
    /// Fehlversuch ausdrücklich **nicht** verworfen — „ohne Netz ist ein alter besser als keiner",
    /// siehe `VendedKey.expiresIn`). Dann funktioniert die App vollständig, und eine Warnung wäre ein
    /// Fehlalarm über ein Problem, das niemand hat.
    ///
    /// `unavailable` und `throttled` ergeben nie einen Hinweis: Sie sind vorübergehend, führen zu
    /// einem neuen Versuch und landen deshalb gar nicht erst in `haltedReason`. Sie werden hier
    /// trotzdem abgefangen, damit die Regel auch dann stimmt, wenn jemand sie später doch dort
    /// ablegt.
    public static func notice(
        for haltedReason: KeyVendingError?,
        hasUsableKey: Bool
    ) -> MetadataKeyVendingNotice? {
        guard !hasUsableKey else { return nil }
        return switch haltedReason {
        case .blocked: .blocked
        case .untrusted: .untrusted
        case .unsupported: .unsupported
        case .unavailable, .throttled, .none: nil
        }
    }
}
