import Foundation

/// **Das Budget einer Gone-Lesung** (B-908 G1a, Plan §30.r.3 „Budget“): ein Zähler über **alle** Store-Abrufe, die das Auffinden der
/// ersten freien Fassungen und der entfernten Anker kostet — Fassungsblöcke, Anker-Runden (samt der internen Blöcke von
/// `TitleAnchorCatalog.resolve`), Verzeichnisblöcke, Abrufe des Einzelwegs und Wiederholungen der Klammer. Ein Wert, den der Aufrufer
/// durch alle Teile reicht (`inout`); er gehört zu genau einer Lesung.
///
/// **Überschritten heißt Fehler, nie Teilergebnis.** `charge` wirft `Exceeded`, bevor der Abruf läuft. Der Aufrufer (die Gruppenlesung
/// von G1b) macht daraus den Gruppenfehler „nur eigener Stand“; bis dahin gilt der bestehende Fehlerzweig („Teil ohne Gone“).
///
/// **Der Deckel** (`limit`) ist eine Konstante mit Messbeleg, kein Erfahrungswert: Er steht in `Architecture.md` („Favoriten-Lesung mit
/// entfernten Fassungen“, Kosten) neben den Messwerten aus Schritt 0. Der Einzelweg ist zusätzlich auf `singlePathCap` Kennungen je
/// Lesung begrenzt, weil jede dort einen eigenen Seitenlauf kostet.
struct TitleGoneBudget: Sendable, Equatable {
    /// Wofür ein Abruf gezählt wird (gleich den Prüfschritten des Lesers, damit Zählwerte und Zählnaht dieselbe Sprache sprechen).
    enum Kind: Sendable, Equatable {
        /// Ein Fassungsblock (`rowsByTitleKeys`) bzw. ein Abruf der Verzeichnis-Fassungen.
        case versionBlock
        /// Eine Anker-Runde: ein Abruf je Block zu 50 Stream-Kennungen.
        case anchorRound
        /// Ein Verzeichnisblock (entfernte Verzeichnis-Anker).
        case directoryBlock
        /// Ein Abruf des Einzelwegs (Seite einer Kennung oder Auflösung ihres Ankers).
        case singlePath
        /// Eine Wiederholung der Klammer (`readConsistently` liest erneut).
        case retry
    }

    /// Das Budget ist verbraucht oder der Einzelweg überlaufen. Trägt die Art des Abrufs, an dem es riss (nur für Tests und Diagnose).
    struct Exceeded: Error, Equatable { let kind: Kind }

    /// Höchstens so viele Store-Abrufe je Gruppenlesung (Messbeleg: `Architecture.md`, Abschnitt „Favoriten-Lesung mit entfernten Fassungen“).
    static let limit = 600
    /// Höchstens so viele Kennungen je Lesung gehen auf den Einzelweg (Plan §30.r.3 Regel 5).
    static let singlePathCap = 20

    let capacity: Int
    private(set) var spent = 0
    private(set) var singlePathKeys = 0

    init(capacity: Int = TitleGoneBudget.limit) { self.capacity = capacity }

    /// Bucht `count` Abrufe der Art `kind`; wirft `Exceeded`, wenn das Budget sie nicht mehr trägt (dann ist nichts gebucht).
    mutating func charge(_ kind: Kind, count: Int = 1) throws {
        guard spent + count <= capacity else { throw Exceeded(kind: kind) }
        spent += count
    }

    /// Meldet eine Kennung, die auf den Einzelweg geht; die 21. wirft.
    mutating func beginSinglePathKey() throws {
        guard singlePathKeys < Self.singlePathCap else { throw Exceeded(kind: .singlePath) }
        singlePathKeys += 1
    }
}
