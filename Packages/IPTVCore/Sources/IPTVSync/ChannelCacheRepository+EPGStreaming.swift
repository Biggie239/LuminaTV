import Foundation
import SwiftData
import IPTVModels
import IPTVParsing

/// **Der Streaming-Teil des EPG-Imports** — Feeds lesen, Sendungen einfügen, Sendernamen sammeln.
///
/// Eigener Dateischnitt seit B-707 (Muster `+Grid`/`+CardActions`): Mit der Namenssammlung riss
/// `ChannelCacheRepository+Programmes.swift` die Längenschwelle. Die Trennung folgt der Sache —
/// dort die Wirbelsäule aus Staging, Marker und Nachlauf, hier das Lesen und Einfügen.
extension ChannelCacheRepository {
    /// Test-Naht (B-905): wirft vor jedem Zwischenspeichern der Sendungen — der einzige Weg, einen
    /// echten Speicherfehler mitten im Lauf herzustellen. Produktiv `nil`.
    @TaskLocal static var programmeBatchSaveHookForTest: (@Sendable () throws -> Void)?

    /// Die Eckdaten eines Streaming-Laufs, gebündelt — sie gehören zusammen und wären einzeln
    /// eine Parameterliste, die niemand mehr liest.
    ///
    /// Modulintern statt `private`, weil Swifts `private` datei-scoped ist und der Aufrufer seit
    /// dem Dateischnitt nebenan liegt — dieselbe Begründung wie bei `deleteExistingProgrammes`.
    struct FeedStreamRun {
        let sourceID: UUID
        let generation: UUID
        let batchSize: Int
        let onBatch: (@Sendable (Int) -> Void)?
        let retainingFrom: Date?
        /// B-905: Regeln für eine externe Quelle (Vorschau, Sendungszahl, Textlängen). `nil` für
        /// Anbieter-Feeds — dort ändert sich nichts.
        var external: EPGExternalStreamRules?

        /// B-905: Für eine externe Quelle verlangt der Parser `<tv>` als Wurzel und deckelt Text schon
        /// beim Sammeln (der größere der beiden Textdeckel). Anbieter-Feeds: Vorgabe, also unverändert.
        var parseOptions: XMLTVParseOptions {
            guard let limits = external?.limits else { return XMLTVParseOptions() }
            let characters = max(limits.titleLength, limits.descriptionLength)
            // Bytebudget: vier Byte je Zeichen (ein Skalar). Ein Zeichen aus vielen kombinierten
            // Skalaren sprengt damit den Puffer nicht.
            return XMLTVParseOptions(
                requiresTVRoot: true, maxTextCharacters: characters, maxTextBytes: characters * 4
            )
        }

        /// Titel und Beschreibung, die geschrieben werden — oder `nil`, wenn die Sendung entfällt.
        /// Für Anbieter-Feeds unverändert die Werte der Sendung. Für eine externe Quelle (B-905,
        /// Plan §4.6): hinter der Vorschau-Grenze entfällt die Sendung; ab der Sendung über dem
        /// Deckel wird gekürzt (`programmesTruncated`); Texte werden auf ihre Höchstlänge gekürzt.
        func admittedTexts(
            _ dto: CachedProgrammeDTO, state: MultiFeedStreamingState
        ) -> (title: String, desc: String?)? {
            guard let rules = external else { return (dto.title, dto.desc) }
            guard rules.admits(start: dto.start) else { return nil }
            guard state.count < rules.limits.programmeCount else {
                state.programmesTruncated = true
                return nil
            }
            return (rules.clippedTitle(dto.title), rules.clippedDescription(dto.desc))
        }

        func mappedProgramme(
            _ parsed: ParsedProgramme, diagnostics: EPGImportDiagnostics
        ) -> CachedProgrammeDTO {
            let dto = ImportMapping.programme(parsed)
            diagnostics.record(parsed)
            return dto
        }

        /// Prüft die Aufbewahrung am **rohen** Parserwert. `ImportMapping` setzt ein fehlendes
        /// Ende absichtlich auf den Start zurück; dieser Fallback darf nicht dazu führen, dass
        /// ein unlesbares oder widersprüchliches Ende als abgelaufen gilt.
        func retains(_ parsed: ParsedProgramme, diagnostics: EPGImportDiagnostics) -> Bool {
            guard let cutoff = retainingFrom,
                  let stop = parsed.stop,
                  stop > parsed.start,
                  stop <= cutoff
            else { return true }
            diagnostics.recordExpired()
            return false
        }
    }

    /// **Der Fehler an der Parsergrenze, typisiert** (B-905). Für eine externe Quelle
    /// geht ein vorher gemerkter Speicherfehler vor (er ist die eigentliche Ursache, Wort `write`);
    /// sonst ist es ein Formatfehler (`malformed`, Wort `notXMLTV`) — auch ein fremdes Wurzelelement.
    /// Anbieter-Feeds reichen den Fehler unverändert durch.
    static func parseFailure(_ error: any Error, run: FeedStreamRun, deferredSaveError: (any Error)?) -> any Error {
        guard run.external != nil else { return error }
        return deferredSaveError ?? XMLTVParseError.malformed
    }

    /// Liest die Feeds und schreibt ihre Sendungen — der Streaming-Teil des Umschwenks.
    ///
    /// Eigene Funktion seit B-707: Mit der Namenssammlung riss der Umschwenk die Längenschwelle,
    /// und die beiden Teile sind ohnehin verschiedene Dinge — hier das Lesen und Einfügen, dort
    /// die Wirbelsäule aus Staging, Marker und Nachlauf.
    func streamFeeds(
        _ feedURLs: [URL], run: FeedStreamRun,
        state incomingState: MultiFeedStreamingState, diagnostics incoming: EPGImportDiagnostics
    ) throws {
        let sourceID = run.sourceID
        let stagingGeneration = run.generation
        let batchSize = run.batchSize
        let onBatch = run.onBatch
        // Dieselbe Begründung wie vor der Auslagerung: `XMLTVParser.parse` feuert seinen (formal
        // @escaping) Rückruf ausschliesslich SYNCHRON während dieses Aufrufs, auf dem Executor
        // dieses Aktors. Der Zugriff bleibt strikt sequenziell — anlegen, im Lauf mutieren, danach
        // lesen. Die Markierung muss hier stehen, weil ein Parameter sie nicht mitbringt.
        nonisolated(unsafe) let state = incomingState
        nonisolated(unsafe) let diagnostics = incoming
        for (feedIndex, fileURL) in feedURLs.enumerated() {
            // Gesammelt wird nur, wenn noch Feeds folgen — der Ein-Feed-Fall hat damit exakt
            // null Dedup-Aufwand und bleibt im Verhalten bitgleich zur bisherigen Fassung.
            let collectsIDs = feedIndex < feedURLs.count - 1
            guard let stream = InputStream(url: fileURL) else { throw ChannelCacheError.unreadableFile }
            do {
                try XMLTVParser(options: run.parseOptions).parse(stream) { parsed in
                    // B-905 (Nutzerentscheid): Ab dem Sendungsdeckel ist
                    // JEDER Datenausgang des Laufs stumm — Sendungen, Dedup-Besitz, Diagnose hier,
                    // Sendernamen und Logos in `onChannel`, der Überspring-Zähler darunter. Der Parser
                    // liest das Dokument aber bis zum Ende, damit ein Formatfehler im Rest den
                    // Umschwenk noch verhindert.
                    guard !state.programmesTruncated else { return }
                    let dto = run.mappedProgramme(parsed, diagnostics: diagnostics)
                    guard !state.claimsAsDuplicate(dto.channelTvgID, collectsIDs: collectsIDs) else { return }
                    guard run.retains(parsed, diagnostics: diagnostics) else { return }
                    // B-905: Deckel für externe Quellen (bei Anbieter-Feeds ein Durchreichen).
                    guard let text = run.admittedTexts(dto, state: state) else { return }
                    // W1 (B-905 Stufe 2): einfügen UND sammeln an der einen Stelle; der Sammler lebt
                    // im Zustand über alle Feeds des Umschwenks.
                    self.insertProgramme(
                        CachedProgramme(
                            channelTvgID: dto.channelTvgID, title: text.title, desc: text.desc,
                            start: dto.start, stop: dto.stop, sourceID: sourceID,
                            generation: stagingGeneration
                        ),
                        collector: &state.channelListCollector
                    )
                    state.count += 1
                    if state.count.isMultiple(of: batchSize) {
                        // Der Parser-Callback kann nicht werfen — ersten Save-Fehler merken, danach werfen.
                        do {
                            try Self.programmeBatchSaveHookForTest?()
                            try self.modelContext.saveUnlessResetting()
                            // `onBatch` nur bei ERFOLGREICHEM Save (B-414) — bei einem Fehlschlag hier
                            // bricht der Lauf sowieso über `deferredSaveError` unten ab, ein weiterer
                            // Fortschritts-Tick für einen Stand, der am Ende verworfen wird, wäre irreführend.
                            onBatch?(state.count)
                        } catch { state.deferredSaveError = state.deferredSaveError ?? error }
                    }
                } onChannel: { channel in
                    // B-707: Die Senderdefinitionen stehen am Feed-Anfang — vor den Sendungen,
                    // die sich auf sie beziehen. Gesammelt wird nur; geschrieben wird nach
                    // allen Feeds, weil erst dann feststeht, welche Namen mehrdeutig sind.
                    state.whileWriting { state.note(channel: channel) }
                } onSkippedProgramme: {
                    state.whileWriting { diagnostics.recordSkipped() }
                } shouldAbort: {
                    // **Der einzige Abbruchpunkt der EPG-Stufe (B-612 PR 3).** Ohne ihn liest der
                    // Lauf einen mehrere hundert Megabyte großen Feed nach dem „Abbrechen" noch
                    // vollständig zu Ende — minutenlang, für ein Ergebnis, das ohnehin verworfen
                    // wird. Der Parser-Rückruf kann nicht werfen, deshalb dieselbe Mechanik wie
                    // beim Speicherfehler: merken, nach dem Feed werfen.
                    //
                    // Der Wurf geht in den Fehlerpfad des EPG-Umschwenks, der das Staging räumt
                    // und den Marker nicht anfasst — der bisherige Programmführer bleibt also
                    // vollständig sichtbar.
                    // B-905: Die Sendungsgrenze hält den Parser NICHT an (siehe `stopsParsing`).
                    return state.stopsParsing()
                }
            } catch XMLTVParseError.aborted {
                // Der Parser meldet nur, DASS angehalten wurde. Der Grund liegt in
                // `deferredSaveError` — `finishFeed` wirft ihn gleich als das, was er ist.
                // Ohne diese Uebersetzung kaeme ein Abbruch als Feed-Fehler heraus.
            } catch {
                throw Self.parseFailure(error, run: run, deferredSaveError: state.deferredSaveError)
            }

            // Der gemerkte Speicherfehler wird nach JEDEM Feed geworfen — der Fehlerpfad der
            // Wirbelsäule übernimmt ihn dann wie jeden anderen, und kein weiterer Feed
            // schreibt in einen Lauf, der ohnehin verworfen wird.
            try state.finishFeed()
        }
    }
}

/// Feedübergreifender Zustand des Mehr-Feed-Streamings (B-600 PR 3) — Zähler, gemerkter
/// Speicherfehler und das Kanal-Dedup „erster Feed gewinnt". Als Datei-Typ statt Funktions-Typ,
/// damit die Dedup-Regeln als benannte Methoden lesbar sind; die Nebenläufigkeits-Begründung
/// (`nonisolated(unsafe)`, strikt sequenzieller Zugriff) steht an der Verwendungsstelle.
final class MultiFeedStreamingState {
    var count = 0
    /// B-905: Eine externe Quelle hat mehr Sendungen geliefert als der Deckel erlaubt.
    var programmesTruncated = false

    /// **Sendername → Kennung** (B-707) — das Ergebnis, das der Import in die Zuordnungstabelle
    /// schreibt. Berechnet statt gepflegt, weil die Antwort erst feststeht, wenn alle Feeds durch
    /// sind.
    ///
    /// **Zwei Bedingungen, und beide müssen gelten:**
    ///
    /// ① **Eindeutig — auf dem besten Rang.** XMLTV erlaubt einem Sender mehrere Namen; der erste
    /// ist sein Hauptname, die weiteren sind Zweitnamen. **Ein Name, den genau ein Sender als
    /// HAUPTnamen trägt, gehört ihm** — auch wenn andere ihn als Zweitnamen führen. Erst wenn
    /// niemand ihn als Hauptnamen trägt, entscheiden die Zweitnamen, und auch dort muss es genau
    /// einer sein.
    ///
    /// **Warum Ränge und nicht einfach „alle Namen gleich"** (Nutzerentscheid 2026-08-12): Trüge
    /// Sender A die Namen „Sport One" und „Sport", und hiesse Sender B schlicht „Sport", würde
    /// „Sport" ohne Rangordnung mehrdeutig — B verlöre sein Programm, obwohl niemand einen Fehler
    /// gemacht hat. Mit Rängen behält B seinen Hauptnamen, und A gewinnt zusätzlich über seine
    /// Kurzform. Kein Sender verliert etwas, mehr finden ihr Programm.
    ///
    /// Tragen zwei Sender denselben Namen auf demselben Rang, kann keine Regel der Welt sagen,
    /// welcher gemeint ist — ein falsches Programm ist ärgerlicher als gar keines (Nutzerentscheid
    /// 2026-08-11). Dass einer der beiden gerade keine Sendungen liefert, entscheidet die Frage
    /// NICHT: Es sagt etwas über den heutigen Spielplan, nichts über die Identität des Senders.
    ///
    /// ② **Besessen.** Die Kennung muss von dem Feed belegt sein, der den Namen auch definiert —
    /// „belegt" heisst, er hat mindestens eine Sendung dafür geliefert und kein früherer Feed
    /// hatte sie schon. Sonst zeigte der Name auf Sendungen, die ein anderer Feed unter einem
    /// anderen Namen führt.
    ///
    /// Die beiden Bedingungen greifen in verschiedene Richtungen, und genau deshalb braucht es
    /// beide: ① allein liesse den Namen eines Feeds auf fremde Sendungen zeigen; ② allein machte
    /// aus zwei gleichnamigen Sendern einen eindeutigen, sobald nur einer von beiden gerade etwas
    /// sendet.
    var channelNames: [String: String?] {
        var ergebnis: [String: String?] = [:]
        for (name, eintrag) in nameDefinitions {
            let beste = eintrag.besteStufe
            guard beste.count == 1, let kandidat = beste.first,
                  ownedNameIDs[name]?.contains(kandidat) == true
            else {
                // Bewusst als „gestrichen" und nicht als Lücke: Der Schreibpfad soll den Namen
                // kennen und ihn NICHT eintragen, statt ihn nie gesehen zu haben.
                ergebnis[name] = String?.none
                continue
            }
            ergebnis[name] = kandidat
        }
        return ergebnis
    }
    private(set) var channelNamesTruncated = false

    /// **Senderlogos** (B-904) — Sammler siehe `EPGIconCollector`. Eigene Struktur neben den
    /// Namen: Ein Icon hängt an der Kennung, die Namenstabelle an Namen.
    private var iconCollector: EPGIconCollector

    /// **Die Kennungsliste** (B-905 Stufe 2, W1): lebt über ALLE Feeds desselben Umschwenks und wird
    /// nur von `insertProgramme` gefüttert.
    var channelListCollector = EPGChannelListCollector(limit: ChannelCacheRepository.channelListLimit)
    var channelIcons: [String: String] { iconCollector.addresses }
    var channelIconsDropped: Int { iconCollector.droppedForLimit }

    func note(channelIcon address: String, channelTvgID: String) {
        iconCollector.note(canonicalID: channelTvgID, address: address)
    }

    /// Eine Senderdefinition des Feeds: ihre Namen (B-707) und ihr Logo (B-904).
    ///
    /// Das Logo hängt an der Kennung, nicht am Namen — auch ein Sender ganz ohne Namen (leere
    /// Liste) bringt seines mit.
    func note(channel: ParsedXMLTVChannel) {
        let kennung = EPGChannelID.normalized(channel.channelID) ?? ""
        for (position, name) in channel.displayNames.enumerated() {
            note(channelName: name, channelTvgID: kennung, istHauptname: position == 0)
        }
        if let adresse = channel.iconURL { note(channelIcon: adresse, channelTvgID: kennung) }
    }

    /// Die Kennungen eines Namens, **getrennt nach Stufe**: als Hauptname (erster
    /// `<display-name>` eines Senders) und als Zweitname (jeder weitere).
    ///
    /// **Zwei Stufen und keine feinere Auflösung.** Ein ganzzahliger Rang liesse „erster
    /// Zweitname" gegen „zweiter Zweitname" gewinnen — eine Unterscheidung, die niemand
    /// entschieden hat und die als Nebenprodukt der Zählung entstünde. Entschieden wurde:
    /// Hauptname gewinnt, Zweitnamen ergänzen.
    ///
    /// **Getrennte Mengen statt einer gemeinsamen sind die Bedingung, unter der der Deckel trägt.**
    /// In einer gemeinsamen Menge konnten zwei Zweitnamen-Kennungen die gewinnende
    /// Hauptnamen-Kennung hinausdrängen — dann verlor ein Sender seinen Hauptnamen, je nachdem, an
    /// welcher Stelle der Datei er stand. Je Stufe gilt die Begründung wieder: Ist die Stufe
    /// eindeutig, wurde sie nie mit einer zweiten Kennung gesehen; ist sie mehrdeutig, entscheidet
    /// sie ohnehin nichts.
    ///
    /// **Hier — und nur hier — wird gedeckelt.** Alle abgeleiteten Strukturen (Feed-Zwischenstand,
    /// Besitz) führen ausschliesslich Mitglieder dieser Menge und haben deshalb keine eigene
    /// Obergrenze. Drei Anläufe an dieser Naht hatten dieselbe Ursache: mehrere Strukturen über
    /// denselben Daten, jede mit einer eigenen, unabhängig würfelnden Grenze. Unabhängige Deckel
    /// auf zusammenhängenden Daten erzeugen zwangsläufig Reihenfolge-Abhängigkeit.
    ///
    /// **Eine Restlücke bleibt bewusst offen:** Wird eine Definition selbst am Stufen-Deckel
    /// verworfen (die Kennung ist die dritte auf ihrer Stufe) und erhebt eine SPÄTERE Datei
    /// dieselbe Kennung ohne eigenen Besitz zum alleinigen Hauptnamen, fehlt der Besitzzeuge der
    /// früheren — die Zuordnung fällt. Sie zu schliessen hiesse, Besitzpaare unbegrenzt zu
    /// speichern, und genau das verbietet der Speicherfund, der den Deckel überhaupt begründet.
    private struct NameDefinition {
        var hauptnamen: Set<String> = []
        var zweitnamen: Set<String> = []

        /// Die Kennungen der besten belegten Stufe — Hauptnamen, sonst Zweitnamen.
        var besteStufe: Set<String> { hauptnamen.isEmpty ? zweitnamen : hauptnamen }

        /// Für die Besitzprüfung: über beide Stufen hinweg. Ein Feed kann eine Kennung als
        /// Zweitnamen belegt haben, während ein späterer denselben Namen zum Hauptnamen erklärt.
        func enthaelt(_ kennung: String) -> Bool {
            hauptnamen.contains(kennung) || zweitnamen.contains(kennung)
        }

        /// Nimmt eine Kennung auf der angegebenen Stufe auf — gedeckelt bei zwei, denn ab der
        /// zweiten verschiedenen steht „mehrdeutig" für diese Stufe endgültig fest.
        mutating func aufnehmen(_ kennung: String, istHauptname: Bool) {
            if istHauptname {
                guard hauptnamen.count < 2 else { return }
                hauptnamen.insert(kennung)
            } else {
                guard zweitnamen.count < 2 else { return }
                zweitnamen.insert(kennung)
            }
        }
    }

    /// Anzeigename → beste Definition, über alle Feeds. Grundlage von Bedingung ①.
    private var nameDefinitions: [String: NameDefinition] = [:]
    /// Die Kennungen je Anzeigename, die der definierende Feed auch belegt hat — Bedingung ②.
    /// Eine Menge, weil derselbe Name auf verschiedenen Rängen zu verschiedenen Kennungen gehören
    /// kann; welche davon gewinnt, entscheidet der Rang oben.
    private var ownedNameIDs: [String: Set<String>] = [:]

    /// **Nimmt eine Senderdefinition ENTGEGEN — noch ohne sie zu bewerten.**
    ///
    /// Definitionen stehen am Feed-Anfang, vor den Sendungen. Ob dieser Feed die Kennung am Ende
    /// überhaupt besitzt, steht zu diesem Zeitpunkt noch gar nicht fest; entschieden wird deshalb
    /// erst in `adoptCurrentFeedNames` und endgültig in `channelNames`.
    /// `istHauptname` unterscheidet den ersten `<display-name>` eines Senders von jedem weiteren.
    func note(channelName: String, channelTvgID: String, istHauptname: Bool = true) {
        guard let kanonisch = CachedEPGChannelName.canonical(channelName),
              !channelTvgID.isEmpty
        else { return }
        if nameDefinitions[kanonisch] == nil {
            // Der Deckel greift beim Anlegen eines neuen Namens — weitere Kennungen zu einem
            // bekannten Namen kosten keinen zusätzlichen Eintrag und machen ihn nur mehrdeutiger.
            guard nameDefinitions.count < channelNameLimit else {
                channelNamesTruncated = true
                return
            }
            nameDefinitions[kanonisch] = NameDefinition()
        }
        nameDefinitions[kanonisch]?.aufnehmen(channelTvgID, istHauptname: istHauptname)
        // **Der Zwischenstand führt nur MITGLIEDER und deckelt selbst nicht**.
        // Vorher hatte er eine eigene Obergrenze — und die konnte eine andere Kennung
        // verdrängen als die Definitionen darüber. Dann gewann eine Kennung auf der
        // Hauptnamen-Stufe, ihr Besitz war aber auf der Zweitnamen-Stufe herausgefallen, und die
        // gültige Zuordnung fiel durch. Ob es funktionierte, hing an der Reihenfolge in der Datei.
        //
        // **Der Schluss dahinter:** Der Gewinner ist immer Element der besten Stufe der
        // Definitionen. Was dort nie aufgenommen wurde, kann nie gewinnen — Besitz dafür zu
        // speichern wäre wertlos. Umgekehrt darf für ein Mitglied der Besitz nie fehlen. Damit
        // erbt der Zwischenstand die Schranke, statt eine zweite zu würfeln.
        guard nameDefinitions[kanonisch]?.enthaelt(channelTvgID) == true else { return }
        currentFeedNames[kanonisch, default: []].insert(channelTvgID)
    }

    /// Hält am Feed-Ende fest, welche der eben gesehenen Namen auf eine Kennung zeigen, die
    /// **dieser** Feed belegt hat. Läuft VOR der Besitzübernahme; danach wären die eigenen
    /// Kennungen von denen früherer Feeds nicht mehr zu unterscheiden.
    private func adoptCurrentFeedNames() {
        for (name, kennungen) in currentFeedNames {
            for kennung in kennungen where currentFeedNewIDs.contains(kennung) {
                ownedNameIDs[name, default: []].insert(kennung)
            }
        }
        currentFeedNames.removeAll(keepingCapacity: true)
    }

    /// Die Definitionen des LAUFENDEN Feeds: Name → alle dort genannten Kennungen.
    private var currentFeedNames: [String: Set<String>] = [:]

    /// Führt `body` nur aus, solange der Sendungsdeckel einer externen Quelle nicht erreicht ist
    /// (B-905): Danach ist jeder Datenausgang des Laufs stumm. Bei
    /// Anbieter-Feeds ist `programmesTruncated` nie gesetzt — dort ein Durchreichen.
    func whileWriting(_ body: () -> Void) {
        guard !programmesTruncated else { return }
        body()
    }

    /// Ob der Parser anhalten soll: nur, wenn die Task abgebrochen wurde (B-612 PR 3; der Abbruch
    /// wird als gemerkter Fehler nach dem Feed geworfen).
    ///
    /// **Die Sendungsgrenze einer externen Quelle hält bewusst nicht an** (B-905, Nutzerentscheid,
    /// PR #843): Ab dem Deckel wird nichts mehr geschrieben, das Dokument aber bis zum
    /// Ende auf Wohlgeformtheit geprüft. Gekürzt übernommen wird nur ein vollständig gültiges Dokument;
    /// ein Syntaxfehler im ungelesenen Rest ergäbe sonst einen Umschwenk über unbekanntem Inhalt.
    func stopsParsing() -> Bool {
        guard Task.isCancelled else { return false }
        deferredSaveError = deferredSaveError ?? CancellationError()
        return true
    }

    var deferredSaveError: Error?
    var duplicatesSkipped = 0
    private(set) var dedupTruncated = false
    /// Kennungen, die ein FRÜHERER Feed belegt hat — Sendungen späterer Feeds dafür fliegen.
    private var claimedChannelIDs: Set<String> = []
    /// Kennungen, die der LAUFENDE Feed neu belegt. Erst nach Feed-Ende übernommen — innerhalb
    /// desselben Feeds wird nie dedupliziert.
    private var currentFeedNewIDs: Set<String> = []
    private let dedupChannelIDLimit: Int
    private let channelNameLimit: Int

    init(
        dedupChannelIDLimit: Int, channelNameLimit: Int,
        channelIconLimit: Int = ChannelCacheRepository.epgChannelIconLimit
    ) {
        self.dedupChannelIDLimit = dedupChannelIDLimit
        self.channelNameLimit = channelNameLimit
        self.iconCollector = EPGIconCollector(limit: channelIconLimit)
    }

    /// `true`, wenn die Sendung einem bereits belegten Kanal gehört und fliegt. Merkt sich sonst
    /// die Kennung für spätere Feeds — gedeckelt, und **leere Kennungen nimmt niemand in Besitz**:
    /// Sonst blockierte eine einzige unzuordenbare Sendung in Feed 1 alle unzuordenbaren aller
    /// Folgefeeds.
    func claimsAsDuplicate(_ channelID: String, collectsIDs: Bool) -> Bool {
        guard !channelID.isEmpty else { return false }
        if claimedChannelIDs.contains(channelID) {
            duplicatesSkipped += 1
            return true
        }
        // **Auch der LETZTE Feed sammelt, sobald er Definitionen mitgebracht hat** — nicht mehr
        // nur, weil noch Feeds folgen. Ohne diese Ergänzung stünde am Ende des letzten Feeds eine
        // leere Besitzliste, und `adoptCurrentFeedNames` verwürfe alle seine Namen. Der
        // Ein-Feed-Fall ohne Senderdefinitionen behält seinen Null-Aufwand.
        if collectsIDs || !currentFeedNames.isEmpty, !currentFeedNewIDs.contains(channelID) {
            if claimedChannelIDs.count + currentFeedNewIDs.count < dedupChannelIDLimit {
                currentFeedNewIDs.insert(channelID)
            } else {
                dedupTruncated = true
            }
        }
        return false
    }

    /// Nach jedem Feed: gemerkten Speicherfehler werfen und die neuen Kennungen in den Besitzstand
    /// übernehmen.
    func finishFeed() throws {
        if let deferredSaveError { throw deferredSaveError }
        // **Erst die Namen, dann der Besitzübertrag.** `adoptCurrentFeedNames` fragt
        // `currentFeedNewIDs` — also genau die Kennungen, die DIESER Feed belegt hat. Nach dem
        // Übertrag wären sie von denen früherer Feeds nicht mehr zu unterscheiden.
        adoptCurrentFeedNames()
        claimedChannelIDs.formUnion(currentFeedNewIDs)
        currentFeedNewIDs.removeAll(keepingCapacity: true)
    }
}
