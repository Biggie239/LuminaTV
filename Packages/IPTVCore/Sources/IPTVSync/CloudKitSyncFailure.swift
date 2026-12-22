import CloudKit
// NSDetailedErrorsKey ist eine CoreData-Konstante, keine aus Foundation.
import CoreData
import Foundation

/// Ein Knoten der Fehlerkette — Domäne und Nummer, sonst nichts.
public struct CloudKitSyncFailureCode: Sendable, Hashable, Comparable, CustomStringConvertible {
    /// `let`, nicht `var`: Ein Wert, der nach der Prüfung noch verändert werden kann, ist
    /// nicht geprüft. Die Erlaubnis für `privacy: .public` hängt genau daran.
    public let domain: String
    public let code: Int

    public init(domain: String, code: Int) {
        self.domain = CloudKitSyncFailureDetail.safeDomain(domain)
        self.code = code
    }

    public var description: String { "\(domain)/\(code)" }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.domain, lhs.code) < (rhs.domain, rhs.code)
    }
}

/// Entkleideter Fehlschlag — **ausschließlich** Fehlerdomänen und Fehlernummern.
///
/// B-752: Der Spiegel meldet Export-Abstürze nur als `CKError.partialFailure`. Ohne die
/// Codes der Teilfehler bleibt die Diagnose bei „Code 2", und der Ausgangskorb bleibt
/// undurchsichtig.
///
/// **Warum kein Freitext.** `NSDebugDescriptionErrorKey`, `NSLocalizedFailureReasonErrorKey`
/// und `localizedDescription` sind Fremdtexte aus CloudKit und Core Data. Sie können
/// Record-Namen, Zonen, Adressen oder Nutzerwerte tragen; ein Filter, der nur bekannte
/// Muster streicht, kann das nicht garantieren. Dieser Typ trägt deshalb gar keinen Text —
/// dadurch ist die Zusage „secret- und recordnamenfrei" nicht geprüft, sondern gebaut.
/// Die Klartextseite steht weiterhin in der CloudKit-Konsole und in Apples eigenen
/// Core-Data-Protokollen; wir legen davon keine zweite Kopie an.
public struct CloudKitSyncFailureDetail: Sendable, Equatable {
    /// Höchstens so viele Ebenen tief …
    static let maxDepth = 4
    /// … und höchstens so viele Knoten insgesamt. Ein Ausgangskorb kann beliebig groß
    /// werden; für die Diagnose zählt die Klasse der Fehler, nicht ihre Anzahl.
    static let maxNodes = 32

    /// Alle drei Felder sind unveränderlich. Sonst könnte ein Aufrufer nach der Prüfung
    /// beliebigen Text hineinschreiben, und die Logzeile trüge ihn mit `privacy: .public`
    /// weiter — die Zusage wäre wieder eine Konvention statt einer Eigenschaft des Typs.
    public let domain: String
    public let code: Int
    /// Die untergeordneten Knoten: sortiert, dedupliziert und gedeckelt, ohne den obersten.
    public let relatedCodes: [CloudKitSyncFailureCode]

    /// Der einzige Weg in den Typ hinein. Er kanonisiert vollständig — auch eine von Hand
    /// zusammengestellte, unsortierte oder überlange Kette kommt hier geordnet wieder heraus.
    public init(domain: String, code: Int, relatedCodes: [CloudKitSyncFailureCode] = []) {
        self.domain = Self.safeDomain(domain)
        self.code = code
        self.relatedCodes = Array(Set(relatedCodes).sorted().prefix(Self.maxNodes))
    }

    public init(error: Error) {
        let nsError = error as NSError
        self.init(
            domain: nsError.domain,
            code: nsError.code,
            relatedCodes: Self.relatedCodes(of: nsError)
        )
    }

    /// Ein Fehlschlag, zu dem Core Data kein Fehlerobjekt mitgeliefert hat. Bewusst als
    /// eigene Domäne statt als erfundener `CKError` — sonst behauptet die Zeile eine
    /// Ursache, die niemand beobachtet hat.
    public static let unspecified = CloudKitSyncFailureDetail(
        domain: "IPTVSync.kein-fehlerobjekt",
        code: 0
    )

    /// Die Zeile fürs Protokoll. Enthält nur Domänen und Nummern und darf deshalb
    /// `privacy: .public` tragen.
    public var summary: String {
        var teile = ["\(domain)/\(code)"]
        if !relatedCodes.isEmpty {
            teile.append("kette=" + relatedCodes.map(\.description).joined(separator: ","))
        }
        return teile.joined(separator: " | ")
    }

    /// Läuft `NSUnderlyingError`, `NSDetailedErrors` und die CloudKit-Teilfehler ab.
    static func relatedCodes(of error: NSError) -> [CloudKitSyncFailureCode] {
        var gefunden: Set<CloudKitSyncFailureCode> = []
        var budget = maxNodes
        walk(children(of: error), depth: 1, budget: &budget, into: &gefunden)
        return gefunden.sorted()
    }

    private static func walk(
        _ knoten: [NSError],
        depth: Int,
        budget: inout Int,
        into gefunden: inout Set<CloudKitSyncFailureCode>
    ) {
        guard depth <= maxDepth else { return }
        for kind in knoten {
            guard budget > 0 else { return }
            budget -= 1
            gefunden.insert(CloudKitSyncFailureCode(domain: kind.domain, code: kind.code))
            walk(children(of: kind), depth: depth + 1, budget: &budget, into: &gefunden)
        }
    }

    /// Die Teilfehler stehen in einem Dictionary, dessen Reihenfolge zwischen zwei Läufen
    /// wechseln darf. Ohne das Sortieren hier entschiede der Zufall, welche Knoten das
    /// Budget aufbrauchen — dieselbe Eingabe ergäbe dann verschiedene Zeilen.
    private static func children(of error: NSError) -> [NSError] {
        var kinder: [NSError] = []
        if let darunter = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            kinder.append(darunter)
        }
        if let viele = error.userInfo[NSDetailedErrorsKey] as? [NSError] {
            kinder.append(contentsOf: viele)
        }
        if let teil = error.userInfo[CKPartialErrorsByItemIDKey] as? [AnyHashable: Error] {
            kinder.append(contentsOf: teil.values.map { $0 as NSError })
        }
        return kinder.sorted { ($0.domain, $0.code) < ($1.domain, $1.code) }
    }

    /// Fehlerdomänen sind Framework-Konstanten wie `CKErrorDomain`. Weil sie trotzdem aus
    /// fremdem Code kommen, lassen wir nur das Zeichenalphabet solcher Konstanten durch.
    /// Alles andere — und damit jeder Freitext — wird zu `<andere>`.
    static func safeDomain(_ roh: String) -> String {
        let erlaubt = roh.allSatisfy { zeichen in
            zeichen.isASCII && (zeichen.isLetter || zeichen.isNumber || "._-".contains(zeichen))
        }
        guard !roh.isEmpty, roh.count <= 64, erlaubt else { return "<andere>" }
        return roh
    }
}
