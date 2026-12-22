import Foundation
import os
import SwiftData
import IPTVModels

/// Eigene Kategorie statt der EPG-Kategorie: Ein inkonsistenter Katalog-Lesevorgang und ein
/// EPG-Befund haben nichts miteinander zu tun und sollen sich im Protokoll nicht vermischen.
let catalogReadLogger = Log.catalogRead

/// Marker-Zugriff und konsistentes Lesen für den Katalog (B-612) — Schwesterstück zu den
/// gleichnamigen Teilen von `ProgrammeFetch`, bewusst als eigene Datei, damit `ChannelFetch`
/// selbst reine Deskriptor-Ebene bleibt.
extension ChannelFetch {

    /// Liest den sichtbaren Marker einer (Quelle, Art).
    ///
    /// **Bewusst je Abfrage und nicht zwischengespeichert:** Lesepfade leben über Importe hinweg
    /// (Fenster-Stores, langlebige Ansichten) und würden nach einem Umschalten sonst dauerhaft die
    /// alte Generation filtern. Es ist ein Zeilenzugriff auf eine Tabelle mit einem Datensatz je
    /// Quelle.
    ///
    /// **Wirft, statt `nil` zu liefern.** Ein `try?` hier wäre der Fehler aus B-600: `nil` bedeutet
    /// „noch nie umgeschaltet" und ist ein gültiger Zustand. Nach dem ersten Umschalten trägt jede
    /// sichtbare Zeile eine Generation — ein verschluckter Datenbankfehler würde dann stumm auf
    /// „Altbestand" filtern und ein **leeres** Ergebnis liefern, das die Oberfläche für eine echte
    /// Lücke halten müsste. Zwei verschiedene Dinge auf denselben Wert abzubilden war dort der
    /// Kernfehler.
    ///
    /// **Die Zeilenwahl ist die eine Regel `SourceMetaSelection`** (B-939): die jüngste Zeile, die für
    /// diese Art einen Marker trägt, sonst die jüngste Zeile. Liegen doch einmal mehrere Meta-Zeilen
    /// für eine Quelle vor (Altbestand aus der Zeit vor dem Tor), liest die Anzeige damit dasselbe,
    /// was die Zusammenführung der Schreiber als Marker rettet — auch **ohne** dass sie vorher lief.
    /// Die jüngste Zeile allein zu nehmen wäre falsch: Seit B-612 heißt „kein Marker" praktisch immer
    /// „leerer Katalog", der frisch importierte Katalog wäre unsichtbar.
    ///
    /// Bewusst ohne Zusammenführen: Das gehört den Schreibern, und diese Lesung läuft auf Kontexten,
    /// die nichts verändern sollen (`hasUnsavedChangesForTest`).
    public static func activeGeneration(
        sourceID: UUID, kind: ChannelKind, in context: ModelContext
    ) throws -> UUID? {
        try selectedSourceMeta(sourceID: sourceID, kind: kind, in: context)?.activeChannelGeneration(for: kind)
    }

    /// **Die maßgebliche Meta-Zeile einer Quelle für eine Katalogart** — `SourceMetaSelection`.
    ///
    /// Ein Helfer statt leicht verschiedener Fetches (B-724): Der Generationsmarker
    /// und die Stempel dieser Art (Sortiertitel, Titel-Kennung, Nummern-Flagge, Serienverzeichnis)
    /// beschreiben dieselbe Zusage über denselben Import und kommen **aus derselben Zeile**. Läsen
    /// sie verschiedene Zeilen, könnte die Sortierung an einer Aussage über einen Bestand hängen, der
    /// gar nicht der sichtbare ist. Je Art kann es eine andere Zeile sein; innerhalb einer Art nie.
    private static func selectedSourceMeta(
        sourceID: UUID, kind: ChannelKind, in context: ModelContext
    ) throws -> CachedSourceMeta? {
        try SourceMetaSelection.selectMetaRow(for: .catalog(kind), sourceID: sourceID, in: context)
    }

    /// Der Typ dieser Quelle (B-708) — er entscheidet, wonach „Neueste zuerst" sortiert: nach dem
    /// Einstelldatum des Anbieters (Xtream) oder nach der Position in der Playlist (alles andere).
    ///
    /// **Fällt auf `.m3uURL` zurück, wenn die Zeile fehlt.** Ohne Quellenzeile gibt es auch keine
    /// gecachten Kanäle mehr — die folgende Abfrage liefert dann ohnehin nichts, und die
    /// Sortierform ist gegenstandslos. Ein Fehler an dieser Stelle würde einen Lesepfad zum
    /// Absturz bringen, den das Löschen einer Quelle regulär passiert.
    ///
    /// Bewusst eine Punkt-Abfrage auf den Primärschlüssel statt einer Durchreichung von oben: Die
    /// Aufrufer sind Repository-Lesewege ohne Zugriff auf das Quellen-Modell, und ein zusätzlicher
    /// Parameter durch drei Ebenen wäre teurer als diese eine Zeile.
    public static func sourceKind(
        sourceID: UUID, in context: ModelContext
    ) throws -> SourceKind {
        var descriptor = FetchDescriptor<Source>(predicate: #Predicate { $0.id == sourceID })
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first?.kind ?? .m3uURL
    }

    /// **Darf nach dem Sortiertitel sortiert werden?** (B-724) — `true`, sobald der Stempel dieser
    /// Art auf der aktuellen Fassung des Anzeigenamens steht.
    ///
    /// Solange er das nicht tut, ist `CachedChannel.sortTitle` für den sichtbaren Bestand leer oder
    /// nach einer älteren Regel geschrieben. Danach zu sortieren ordnete den Katalog nicht
    /// unbereinigt, sondern **zufällig**. Die Antwort `false` bedeutet: weiter nach dem Rohnamen,
    /// also exakt das Verhalten von vor B-724 — der Index dafür besteht unverändert fort.
    ///
    /// Gelesen wird über `selectedSourceMeta` — **dieselbe Zeile wie der Generationsmarker dieser Art**. Fehlt
    /// sie, gilt `false`: die vorsichtige Richtung.
    public static func usesSortTitle(
        sourceID: UUID, kind: ChannelKind, in context: ModelContext
    ) throws -> Bool {
        try sortFlags(sourceID: sourceID, kind: kind, in: context).usesSortTitle
    }

    /// **Ist die Titel-Kennung dieser Art gültig?** (B-908) — `true`, sobald der Stempel der Quelle
    /// für die Art auf `TitleIdentity.ruleVersion` steht. Sonst gilt die Quelle für diese Art als
    /// **nicht zusammengefasst**: Aufrufer, die über die Kennung gruppieren, bekommen „keine
    /// Fassungsgruppe" und dürfen die Spalte nicht lesen (sie kann halb gefüllt sein, solange
    /// `TitleKeyReheal` läuft). Gelesen über dieselbe Meta-Zeile wie der Generationsmarker dieser Art; fehlt
    /// sie, gilt `false` (die vorsichtige Richtung).
    public static func hasCurrentTitleKeys(
        sourceID: UUID, kind: ChannelKind, in context: ModelContext
    ) throws -> Bool {
        try selectedSourceMeta(sourceID: sourceID, kind: kind, in: context)?.hasCurrentTitleKeys(for: kind) ?? false
    }

    /// Dasselbe für das M3U-Serienverzeichnis (`CachedSeries.titleKey`).
    public static func hasCurrentSeriesDirectoryTitleKeys(
        sourceID: UUID, in context: ModelContext
    ) throws -> Bool {
        try selectedSourceMeta(sourceID: sourceID, kind: .series, in: context)?.hasCurrentSeriesDirectoryTitleKeys ?? false
    }

    /// **Beide Sortier-Schalter aus EINER Meta-Lesung** (B-724, B-893 PR 3): Sortiertitel-Stempel
    /// und Nummern-Flagge beschreiben denselben sichtbaren Bestand und dürfen nie aus zwei
    /// verschiedenen Zeilen kommen. Die Nummern-Flagge gilt nur für `.live` **und** nur zusammen
    /// mit aktuellem Sortierstempel (ohne ihn stünde die Nummer vor einem ungeordneten Titel).
    /// Fehlt die Zeile, gilt beides `false`: die vorsichtige Richtung.
    static func sortFlags(
        sourceID: UUID, kind: ChannelKind, in context: ModelContext
    ) throws -> (usesSortTitle: Bool, usesChannelNumbers: Bool) {
        guard let meta = try selectedSourceMeta(sourceID: sourceID, kind: kind, in: context) else { return (false, false) }
        let usesSortTitle = meta.sortTitleVersion(for: kind)
            >= TitleSanitizer.requiredSortTitleVersion(isLive: kind == .live)
        return (usesSortTitle, kind == .live && meta.liveHasChannelNumbers && usesSortTitle)
    }

    /// **Welche dieser Titel im sichtbaren Katalog einer Gruppe bereits stehen** (B-708).
    ///
    /// **Der Titel ist hier die Identität, nicht die Adresse.** Die Frage lautet „ist dieser Film
    /// neu?", und das ist eine Frage an den Inhalt. Beide URL-Schlüssel des Imports beantworten
    /// eine Transportfrage: `streamID` ist die volle Adresse und zerbricht an Anbietern, die ihre
    /// Zugangs-Tokens **pro Abruf** wechseln — dann sähe jeder Titel an beiden Enden neu aus, und
    /// die Beobachtung bliebe für genau diese Anbieter dauerhaft stumm. Der token-stabile
    /// Zweitschlüssel trüge kein Index, und einen dafür anzulegen hieße Schemaänderung an einer
    /// sechsstelligen Tabelle. Der Titel überlebt beides und liegt bereits im Index.
    ///
    /// **Die Fehlerrichtung ist die harmlose.** Namensgleiche Zeilen (Qualitätsvarianten,
    /// Wiedereinstellungen) lassen einen echten Neuzugang „bekannt" aussehen, nie umgekehrt. Zu
    /// wenig gezählte Neuzugänge drücken das Ergebnis Richtung *unentschieden* — und
    /// unentschieden lässt die bisherige Annahme stehen, statt sie falsch herum zu drehen.
    ///
    /// **Zwei Generationsfälle, nicht einer** (Regel des Generationen-Rezepts): Bei gesetztem
    /// Marker ist ausschließlich dessen Generation sichtbar; ohne Marker sind es die
    /// generationslosen Zeilen. „Vorhanden" heißt damit belegbar „war zuletzt sichtbar" statt
    /// „liegt irgendwo im Store" — Reste eines abgebrochenen Laufs zählen nicht mit.
    ///
    /// Das Prädikat trifft den Composite-Index `[sourceID, kindRawValue, generation, groupTitle,
    /// name]` in voller Länge; `propertiesToFetch` hält die reine Ja/Nein-Frage davon ab, ganze
    /// Kanalzeilen zu materialisieren. Der Aufrufer häppchelt (Regel 7).
    public static func presentNames(
        in scope: VisibleGroupScope, names: [String], context: ModelContext
    ) throws -> Set<String> {
        guard !names.isEmpty else { return [] }
        let sourceID = scope.sourceID
        let kindRaw = scope.kind.rawValue
        let generation = scope.generation
        let groupTitle = scope.groupTitle
        var descriptor = FetchDescriptor<CachedChannel>(
            predicate: #Predicate {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw
                    && $0.generation == generation && $0.groupTitle == groupTitle
                    && names.contains($0.name)
            }
        )
        descriptor.propertiesToFetch = [\.name]
        return Set(try context.fetch(descriptor).map(\.name))
    }

    /// Eine sichtbare Kategorie einer Quelle — die vier Werte, die den Composite-Index bilden.
    ///
    /// Als Bündel, weil sie nur gemeinsam Sinn ergeben: Fehlte einer von ihnen im Prädikat, fiele
    /// die Abfrage von einem Punkt-Lookup auf einen Scan über alle Zeilen der Art zurück.
    public struct VisibleGroupScope: Sendable {
        public let sourceID: UUID
        public let kind: ChannelKind
        /// Die aktive Generation, oder `nil` für den Zustand „noch nie umgeschaltet".
        public let generation: UUID?
        public let groupTitle: String?

        public init(sourceID: UUID, kind: ChannelKind, generation: UUID?, groupTitle: String?) {
            self.sourceID = sourceID
            self.kind = kind
            self.generation = generation
            self.groupTitle = groupTitle
        }
    }

    /// Liest konsistent über ein Umschalten hinweg.
    ///
    /// **Das Problem:** Marker und Katalogzeilen sind zwei getrennte Abfragen. Liest jemand den
    /// Marker A, und schaltet in genau diesem Moment ein Import auf B um und räumt A weg, filtert
    /// die anschließende Zeilen-Abfrage auf eine bereits gelöschte Generation — Ergebnis leer.
    ///
    /// **Warum das hier besonders teuer wäre:** Eine leere, aber volle Seite liest die Pagination
    /// seit B-618 zwar nicht mehr als Fehler, aber als **Katalogende**. Der Nutzer bekäme eine
    /// stillschweigend verkürzte Liste — exakt die Fehlerklasse, die B-618 gerade beseitigt hat,
    /// nur durch die Hintertür.
    ///
    /// **Warum die Nachprüfung ein Beweis ist und keine Heuristik:** Der Umschwenk speichert den
    /// Marker **vor** dem Räumen der alten Generation. Zeigt die zweite Marker-Lesung noch
    /// denselben Wert, war der neue Marker zu diesem Zeitpunkt noch nicht gespeichert — und damit
    /// lag auch das Räumen zeitlich nach der Zeilen-Abfrage. Marker unverändert ⇒ gelesener Stand
    /// vollständig, ganz ohne Transaktion über beide Abfragen. **Diese Korrektheit hängt an der
    /// Phasenreihenfolge**; wer dort je das Räumen vor den Marker-Commit zieht, bricht die
    /// Nachprüfung unsichtbar mit. Der Vermerk steht auch dort.
    ///
    /// **Was die Nachprüfung bewusst NICHT leistet:** Sie schützt eine EINZELNE Abfrage. Eine über
    /// mehrere Seiten laufende Pagination kann trotzdem Seiten zweier Generationen mischen — das
    /// heilt der bestehende Neuaufbau nach Import-Ende (`loadInitial`), und dabei bleibt es.
    public static func readConsistently<Result>(
        sourceID: UUID, kind: ChannelKind, in context: ModelContext, read: (UUID?) throws -> Result
    ) throws -> Result {
        try readConsistently(
            sourceID: sourceID, kind: kind, in: context, generationReader: nil, read: read
        )
    }

    /// Wie `readConsistently`, mit einer einspritzbaren Marker-Lesung (B-876 PR 7a). Die gesperrten
    /// Lesewege reichen sie bis in ihre Klammer durch; ein Test kann so den Marker auf A stehen
    /// lassen, während die Naht B liefert, und prüft, dass Urteil und Zeilen beide aus B stammen.
    /// `nil` ist die echte Lesung — der Produktionspfad.
    static func readConsistently<Result>(
        sourceID: UUID, kind: ChannelKind, in context: ModelContext,
        generationReader: GenerationReader?, read: (UUID?) throws -> Result
    ) throws -> Result {
        try retryingOnGenerationChange(
            readGeneration: {
                if let generationReader { return try generationReader(sourceID, kind) }
                return try activeGeneration(sourceID: sourceID, kind: kind, in: context)
            },
            read: read
        )
    }

    /// Testnaht für die Marker-Lesung je (Quelle, Art), s. `readConsistently`.
    typealias GenerationReader = @Sendable (_ sourceID: UUID, _ kind: ChannelKind) throws -> UUID?

    /// Die Wiederholungs-Politik allein — als eigene Funktion, damit sie ohne Store und ohne
    /// Zeitabhängigkeit prüfbar ist. Zwei Aktoren mitten im Aufruf zu verschränken lässt sich nicht
    /// deterministisch erzwingen; eine geskriptete Marker-Folge schon.
    ///
    /// **Der Deckel ist die Abbruchbedingung, keine stille Kürzung:** Nach `maxReadAttempts`
    /// Versuchen wird geworfen und protokolliert. Bewusst kein „letztes Ergebnis trotzdem
    /// zurückgeben" — das wäre genau der ungeprüfte Stand, um den es hier geht. Ein Wurf ist die
    /// mildere Folge als ein leeres Ergebnis: Letzteres ist von einer echten Lücke nicht zu
    /// unterscheiden, ein Wurf lässt den nächsten Takt es erneut versuchen.
    static func retryingOnGenerationChange<Result>(
        readGeneration: () throws -> UUID?, read: (UUID?) throws -> Result
    ) throws -> Result {
        for _ in 1...maxReadAttempts {
            let before = try readGeneration()
            let result = try read(before)
            if try readGeneration() == before { return result }
        }
        catalogReadLogger.error(
            "catalog-read-failed type=inconsistentRead attempts=\(maxReadAttempts, privacy: .public)"
        )
        throw ChannelCacheError.inconsistentRead
    }

    /// Drei Lesungen: Der erste Wechsel ist der erwartete Fall (ein Umschalten während des Lesens),
    /// der zweite deckt zwei dicht aufeinanderfolgende Stufen ab. Wer danach noch wechselt,
    /// schreibt schneller, als ein Import laufen kann — dann ist Aufgeben ehrlicher.
    static let maxReadAttempts = 3
}
