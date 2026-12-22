import SwiftUI
import OSLog
import SwiftData
import Observation
import IPTVSync
import IPTVEPG
import IPTVModels

/// B-599-Diagnose: derselbe Kanal wie auf der Import- und Abfrageseite, damit sich der komplette
/// EPG-Weg am Gerät mit einem einzigen Filter verfolgen lässt.
private let epgReadLogger = Log.epgRead

/// Die Lesestelle der Senderliste — als Protokoll, damit die gehosteten Tests eine Antwort
/// zurückhalten oder einen Fehler einspielen können (Muster `EPGGridProgrammeReading`).
protocol NowNextReading: Sendable {
    func nowNext(
        _ lookup: LiveProgrammeLayout.ChannelLookup, sourceID: UUID, at: Date
    ) async throws -> NowNext
    /// Dieselbe Einzellesung samt Lesefassung (B-905 PR 5d). Nur der offene Weg liest sie.
    func nowNextRead(
        _ lookup: LiveProgrammeLayout.ChannelLookup, sourceID: UUID, at: Date
    ) async throws -> NowNextReadResult
}

/// Jetzt/Gleich einer Einzellesung samt Lesefassung (`nil`, wenn es nichts zu fragen gab oder der Leser sie nicht kennt).
struct NowNextReadResult: Sendable {
    let nowNext: NowNext
    let version: EPGReadVersion?
}

extension NowNextReading {
    /// Vorgabe für Leser ohne Lesefassung (Attrappen): Die Fassung bleibt unbekannt.
    func nowNextRead(
        _ lookup: LiveProgrammeLayout.ChannelLookup, sourceID: UUID, at: Date
    ) async throws -> NowNextReadResult {
        NowNextReadResult(nowNext: try await nowNext(lookup, sourceID: sourceID, at: at), version: nil)
    }
}

/// Produktion: liest Jetzt/Gleich über einen `ProgrammeStore`, der außerhalb des Hauptthreads
/// entsteht — und **ruft ihn aus einer losgelösten Task auf** (B-895).
///
/// **Warum losgelöst:** Im Zeitprofil (B-878 C, 500 Sender) lief `ProgrammeStore.nowNext` samt
/// SwiftData-Lesung auf dem Hauptthread, obwohl der Store im Hintergrund entstand (B-547). Der
/// Modell-Executor führt seine Arbeit offenbar auf dem Thread aus, der sie einreiht, und der
/// Aufrufer war der Hauptaktor. Das Raster hatte denselben Befund und dieselbe Abhilfe
/// (`EPGGridBackgroundReader`); die Form hier ist bewusst genau dieselbe, weil nur sie gemessen ist.
///
/// **Abbruch erbt die Task nicht — mit Absicht.** Eine Lesung, die mehrere Zeilen teilen
/// (Doppelsender, Fortsetzen, Minuten-Tick), darf nicht verloren gehen, weil die Zeile, die sie
/// angestoßen hat, gerade wegscrollt. Das fertige Ergebnis ist nach Sender geschlüsselt und
/// bleibt damit richtig, wer auch immer es liest; der Abbruchpfad war schon vorher wirkungslos,
/// weil die Punktabfrage keinen Abbruch prüft.
nonisolated struct NowNextBackgroundReader: NowNextReading {
    private let store: Task<ProgrammeStore, Never>
    /// B-890: Standard aus — die Senderlisten lesen nur Titel und Zeiten. Nur der Live-Player
    /// schaltet die Beschreibung ein; die Lesung bleibt dabei dieselbe losgelöste Task.
    private let includingDescription: Bool

    init(container: ModelContainer, includingDescription: Bool = false) {
        store = Task { await ProgrammeStore.makeBackground(modelContainer: container) }
        self.includingDescription = includingDescription
    }

    func nowNext(
        _ lookup: LiveProgrammeLayout.ChannelLookup, sourceID: UUID, at: Date
    ) async throws -> NowNext {
        let store = store
        let includingDescription = includingDescription
        // Der ganze Lookup reist mit, damit der EPG-Zeitversatz (B-893) nicht verloren geht.
        return try await Task.detached(priority: .userInitiated) {
            try await store.value.nowNext(
                lookup: lookup, sourceID: sourceID, at: at, includingDescription: includingDescription
            )
        }.value
    }

    /// Wie `nowNext`, mit der Lesefassung (`nowNextRead`, dieselben Abfragen) — für den offenen Weg.
    func nowNextRead(
        _ lookup: LiveProgrammeLayout.ChannelLookup, sourceID: UUID, at: Date
    ) async throws -> NowNextReadResult {
        let store = store
        let includingDescription = includingDescription
        return try await Task.detached(priority: .userInitiated) {
            let read = try await store.value.nowNextRead(
                lookup: lookup, sourceID: sourceID, at: at, includingDescription: includingDescription
            )
            return NowNextReadResult(nowNext: read.nowNext, version: read.version)
        }.value
    }
}

/// Cacht Now/Next pro Kanal (tvgID) für die sichtbaren Zeilen einer Quelle. On-demand:
/// Zeilen laden ihre zwei Sendungen erst beim Erscheinen; ein Minuten-Tick (`tick(at:)`)
/// invalidiert nur abgelaufene Einträge, statt das ganze EPG neu zu laden.
///
/// Eigene Datei (aus `SourceChannelListView.swift` herausgezogen, B-Profile Task 4): rein
/// organisatorisch, kein Verhaltensunterschied — hält die Kanal-Listen-Datei unter 500 Zeilen.
@MainActor @Observable
final class NowNextViewStore {
    fileprivate struct Entry {
        let value: NowNext
        /// Wann dieser Eintrag frühestens neu geladen werden muss (Ende der laufenden Sendung,
        /// bzw. Start der nächsten, wenn gerade nichts läuft).
        let expiresAt: Date
        /// Nur für den seitenweisen Weg (B-905 PR 5d): die Veröffentlichungsepoche beim Fragen und die
        /// Fassungsnummer des Speichers. Der Einzelweg lässt beides bei 0 und prüft es nie.
        var epoch: UInt64 = 0
        var versionGeneration = 0
    }

    /// Trägt genau einen Eintrag; wird pro Sender einzeln beobachtet (siehe `boxes`), damit ein
    /// Schreibvorgang für einen Sender nur dessen eigene Zeile invalidiert.
    @MainActor @Observable
    fileprivate final class EntryBox {
        var entry: Entry?

        init(entry: Entry? = nil) {
            self.entry = entry
        }
    }

    /// **Der Schlüssel ist ein Typ, keine Zeichenkette** (B-707).
    ///
    /// Zweimal trat derselbe Fehler auf: irgendein Schreib- oder Leseweg schlüsselte
    /// anders als die übrigen. Die Ursache war nicht Unachtsamkeit, sondern dass jede beliebige
    /// Zeichenkette ein formal gültiger Schlüssel war — ein Aufrufer, der die Regel nicht kannte,
    /// übersetzte klaglos. `ChannelLookup` lässt sich ausserhalb von `IPTVEPG` nur über
    /// `LiveProgrammeLayout.channelLookup(tvgID:name:epgName:shiftSeconds:)` erzeugen; ein übersehener Leseweg ist
    /// damit ein Übersetzungsfehler statt eines übersehenen Fehlers.
    typealias Lookup = LiveProgrammeLayout.ChannelLookup

    /// Ein eigenes `@Observable`-Objekt je Sender statt eines beobachteten Dictionaries: Am Gerät
    /// meldete `Self._printChanges()` bei jedem Schreibvorgang für EINEN Sender ein Invalidieren
    /// ALLER sichtbaren Zeilen (95–950 Neuaufbauten/s beim Scrollen), weil `entries` als Ganzes die
    /// beobachtete Eigenschaft war. Das Dictionary selbst ist deshalb `@ObservationIgnored`.
    @ObservationIgnored private var boxes: [Lookup: EntryBox] = [:]
    @ObservationIgnored private var inFlight: Set<Lookup> = []
    /// Sichtbarkeits-Zähler je tvgID (Zähler statt Set: mehrere Zeilen können sich dieselbe
    /// tvgID teilen — Duplikat-Kanäle — und das Verschwinden EINER Zeile darf die Sichtbarkeit
    /// der anderen nicht löschen). Der Minuten-Tick lädt nur sichtbare tvgIDs nach; alles andere
    /// verfällt einfach und wird beim Zurückscrollen vom Zeilen-`.task` frisch geladen —
    /// das hält die „on-demand pro sichtbarer Zeile"-Eigenschaft.
    ///
    /// Die früheren Seitentabellen für Roh-Kennung und Sendername sind entfallen: Der Schlüssel
    /// trägt beides selbst, also kann es auch nicht mehr auseinanderlaufen.
    @ObservationIgnored private var sichtbarkeit = ChannelVisibilityLedger()
    /// Liest abseits des Hauptthreads (B-895, siehe `NowNextBackgroundReader`).
    @ObservationIgnored private let reader: any NowNextReading
    /// Fest je Instanz: Jede Senderliste baut für ihre Quelle einen eigenen Speicher, ein spätes
    /// Ergebnis kann deshalb nie in die Liste einer anderen Quelle schreiben.
    @ObservationIgnored private let sourceID: UUID
    @ObservationIgnored private var isActive = true

    // MARK: Seitenweiser Weg (B-905 PR 5d, nur bei offenem Freigabeschalter)

    /// Der Seitenleser; `nil` bei geschlossenem Schalter und mit Beschreibung (dann Einzellesung, offen mit
    /// Prüfung, V-12). Die eine Verzweigung des Speichers ist `consumerGuard.isEnforced`: geschlossen gilt der
    /// Einzelweg wortgleich wie auf `release/2.0` (V1).
    @ObservationIgnored private let pageReader: (any NowNextPageAnswering)?
    @ObservationIgnored private let consumerGuard: EPGConsumerGuard
    /// Die Nummer der letzten übernommenen Seitenlesung (V-08).
    @ObservationIgnored private var lastReadNumber: UInt64 = 0
    /// Zählt hoch, wenn eine Antwort eine andere Fassung trägt: Einträge älterer Zählung sind veraltet.
    @ObservationIgnored private var versionGeneration = 0
    /// **Die eine Fassungsordnung** (V3, V-23): gemerkte Lesefassung und ihre Ordnung nach Happens-before (`EPGVersionOrder`).
    @ObservationIgnored private var versionOrder = EPGVersionOrder()
    /// So oft wird eine über ein Ereignis hinweg gelesene oder überholte Antwort höchstens neu erfragt.
    private static let maxCheckedAsks = 3

    convenience init(
        container: ModelContainer, sourceID: UUID, includingDescription: Bool = false,
        consumerGuard: EPGConsumerGuard = .current
    ) {
        self.init(
            reader: NowNextBackgroundReader(container: container, includingDescription: includingDescription),
            sourceID: sourceID,
            pageReader: consumerGuard.isEnforced && !includingDescription
                ? NowNextPageReader.reading(from: container, sourceID: sourceID) : nil,
            consumerGuard: consumerGuard
        )
    }

    init(
        reader: any NowNextReading, sourceID: UUID,
        pageReader: (any NowNextPageAnswering)? = nil, consumerGuard: EPGConsumerGuard = .current
    ) {
        self.reader = reader
        self.sourceID = sourceID
        self.pageReader = consumerGuard.isEnforced ? pageReader : nil
        self.consumerGuard = consumerGuard
    }

    /// Pausiert eine im Tab-Stack unsichtbar gewordene Senderliste. SwiftUI kann solche
    /// Navigationsziele behalten; ohne dieses Gate dürften deren Minuten-Ticks und Rückkehrer
    /// aus EPG-Abfragen weiter UI-Zustand schreiben. Pausiert wird das Laden und Schreiben; die
    /// Sichtbarkeitsbuchführung (`rowAppeared`/`rowDisappeared`) läuft weiter (B-878).
    func suspend() {
        isActive = false
    }

    /// Aktiviert den Sichtbarkeits-Pfad wieder, wenn die Senderliste erneut erscheint.
    func resume() {
        guard !isActive else { return }
        isActive = true
        let sichtbare = sichtbarkeit.visible
        if consumerGuard.isEnforced {
            // E-5: Beim Fortsetzen sofort prüfen — was ein Ereignis oder eine andere Fassung veraltet hat,
            // wird gebündelt (ein Fenster, eine Lesung) neu gelesen, nicht Zeile für Zeile.
            Task { [weak self] in await self?.reloadBundled(sichtbare, at: Date.now) }
            return
        }
        Task { [weak self] in
            guard let self else { return }
            let now = Date.now
            for lookup in sichtbare {
                await self.loadIfNeeded(lookup, at: now)
            }
        }
    }

    /// Synchroner Lese-Zugriff für die Zeilen-Darstellung — liefert `nil`, solange noch nichts
    /// geladen wurde (Zeile bleibt dann schlicht, kein Ladezustand).
    func entry(for lookup: Lookup) -> NowNext? {
        box(for: lookup).entry?.value
    }

    /// **Zeile erschienen ODER umgeschlüsselt.** `von` trägt den Schlüssel, unter dem dieselbe
    /// Zeile bisher gemeldet war — beim ersten Erscheinen `nil`.
    ///
    /// **Anmelden und Abmelden sind hier EINE Handlung** (B-707): Benennt ein
    /// Anbieter einen Sender um, bleibt die Zeile dieselbe (ihre Identität ist der Stream), ihr
    /// Schlüssel ändert sich aber. Getrennt aufgerufen bliebe der alte Schlüssel für immer als
    /// sichtbar verbucht, und der Minuten-Tick lüde ihn bei jeder Rückkehr mit.
    ///
    /// **Die Sichtbarkeit wird auch bei pausiertem Store verbucht** (B-878): Die
    /// Zeile setzt ihren Merker („angemeldet") vor diesem Aufruf und meldet sich nie von selbst
    /// erneut an. Würde der Aufruf bei `suspend()` verworfen, wäre die Zeile für den Store
    /// unsichtbar, obwohl sie auf dem Schirm steht — `resume()` lüde sie nie. Pausiert wird nur das
    /// LADEN; `resume()` holt alles nach, was in `sichtbarkeit` steht. Das Verbuchen selbst schreibt
    /// keinen UI-Zustand (`sichtbarkeit` ist `@ObservationIgnored`).
    func rowAppeared(_ lookup: Lookup, replacing von: Lookup? = nil, at: Date) async {
        sichtbarkeit.rebook(from: von, to: lookup)
        guard isActive else { return }
        await loadIfNeeded(lookup, at: at)
    }

    /// Zeile verschwunden: Sichtbarkeit abmelden. Now/Next bleibt gecacht, damit Zurückscrollen
    /// keinen unnötigen Datenbankzugriff auslöst.
    func rowDisappeared(_ lookup: Lookup) {
        sichtbarkeit.unregister(lookup)
    }

    /// Lädt Now/Next für `tvgID`, falls noch nicht geladen oder der vorhandene Eintrag bereits
    /// abgelaufen ist. Dedupliziert parallele Aufrufe derselben tvgID (mehrere Zeilen-`.task`s
    /// können gleichzeitig feuern). Fetch-Fehler bleiben still (EPG ist Komfort, kein Retry-UI).
    ///
    /// Der Sendername im Schlüssel (B-707) ist der letzte Rückfall, wenn die Kennung nichts findet
    /// oder es gar keine gibt.
    func loadIfNeeded(_ lookup: Lookup, at: Date) async {
        guard isActive else { return }
        if consumerGuard.isEnforced {
            await loadChecked(lookup, at: at)
            return
        }
        if let existing = box(for: lookup).entry, existing.expiresAt > at { return }
        guard !inFlight.contains(lookup) else { return }
        inFlight.insert(lookup)
        defer { inFlight.remove(lookup) }

        do {
            let result = try await reader.nowNext(lookup, sourceID: sourceID, at: at)
            // **Der Schutz sitzt an der Mutation** (B-895): Eine pausierte Liste schreibt nichts,
            // egal wie lange die Lesung gedauert hat. Eine eigene Epoche braucht es hier nicht —
            // `inFlight` lässt je Sender nur EINE Lesung zu, also können sich Antworten nicht
            // überholen, und der Wert hängt nur an Sender, Quelle und `at`; sein Alter regelt
            // `expiresAt`. Eine Lesung, die über Pausieren und Fortsetzen hinweg läuft, liefert
            // deshalb einen gültigen Stand und wird geschrieben (Test in
            // `NowNextViewStoreBackgroundHostedTests`).
            guard isActive else { return }
            box(for: lookup).entry = Entry(value: result, expiresAt: expiration(for: result, at: at))
        } catch is CancellationError {
            // View verschwand/Zeile wurde recycelt, bevor der Fetch fertig war — erwartbar, kein Fehlerfall.
        } catch {
            // EPG ist Komfort, kein Kernfeature (siehe Design): Fetch-Fehler führen bewusst zu
            // keinem Retry-UI — die Zeile bleibt einfach ohne Now/Next-Unterzeile.
            //
            // B-599-Diagnose: Bis hierher war dieser Zweig vollständig stumm. Ein dauerhaft
            // scheiternder Lesevorgang sah am Gerät exakt aus wie „es gibt eben kein Programm".
            // Protokolliert wird nur der Fehlertyp — keine Kennung, kein Titel (ADR 0002).
            epgReadLogger.error(
                "epg-read-failed type=\(String(describing: type(of: error)), privacy: .public)"
            )
            // Ein abgelaufener Eintrag bleibt bis zum Nachladen stehen (siehe `tick`). Scheitert
            // das Nachladen, wird er jetzt geleert — sonst zeigte die Zeile eine beendete Sendung.
            guard isActive else { return }
            let box = box(for: lookup)
            if let stale = box.entry, stale.expiresAt <= at { box.entry = nil }
        }
    }

    /// Räumt NUR den EIGENEN Eintrag des Aufrufers, falls abgelaufen (B-410-Folgefix):
    /// seit dem per-Zeilen-Minuten-Tick (`ChannelRow.nowNextSubrow`) ist
    /// jede sichtbare Zeile für ihre eigene tvgID zuständig. Ein geteilter Tick, der ALLE
    /// abgelaufenen Einträge über den ganzen Store räumt, aber nur die eigene tvgID nachlädt,
    /// entfernte dabei auch fremde (andere sichtbare Zeilen gehörende) Einträge, ohne sie
    /// nachzuladen — diese Zeilen zeigten dann bis zu ihrem eigenen nächsten Tick veraltet/leer.
    /// Gibt zurück, ob der Eintrag abgelaufen ist — der Aufrufer lädt in diesem Fall selbst nach. Unsichtbare/fremde Einträge bleiben unangetastet, bis
    /// ihre jeweils eigene Zeile wieder erscheint (`rowAppeared` prüft dort erneut über
    /// `loadIfNeeded`) — dieselbe on-demand-Philosophie wie zuvor, nur ohne Fremdeingriff.
    ///
    /// **Der abgelaufene Eintrag bleibt stehen, bis das Nachladen ihn ersetzt** (B-895): Früher
    /// leerte der Tick ihn sofort. Seit die Lesung im Hintergrund läuft, liegt zwischen Leeren und
    /// Antwort mindestens ein gezeichnetes Bild — die Unterzeile klappte zu und wieder auf, zur
    /// vollen Stunde bei allen sichtbaren Zeilen gleichzeitig. `loadIfNeeded` lädt abgelaufene
    /// Einträge ohnehin neu; geleert wird nur, wenn dieses Nachladen scheitert.
    func tick(_ lookup: Lookup, at: Date) -> Bool {
        guard isActive else { return false }
        guard let entry = box(for: lookup).entry else { return false }
        // E-5: Ein Eintrag aus einer älteren Epoche oder Fassung gilt als abgelaufen — die Zeile lädt
        // spätestens mit dem nächsten Minutentakt neu und zeigt den alten Eintrag bis zum Ersatz.
        return entry.expiresAt <= at || isOutdated(entry)
    }

    // MARK: Seitenweiser Weg

    /// Veraltet heißt: aus einer älteren Veröffentlichungsepoche oder unter einer anderen Fassung gelesen.
    /// Nur der seitenweise Weg prüft das (V1: geschlossen bleibt der Einzelweg ohne jede Prüfung).
    private func isOutdated(_ entry: Entry) -> Bool {
        consumerGuard.isEnforced
            && (entry.epoch != consumerGuard.epoch || entry.versionGeneration != versionGeneration)
    }

    /// Liest alle Zeilen in einem Fenster: Die Fragen laufen nebenläufig, der Seitenleser bündelt sie.
    private func reloadBundled(_ lookups: [Lookup], at: Date) async {
        let tasks = lookups.map { lookup in Task { await self.loadIfNeeded(lookup, at: at) } }
        for task in tasks { await task.value }
    }

    /// Eine Antwort des offenen Wegs: aus dem Seitenleser (mit Lesenummer) oder einer Einzellesung (ohne).
    private struct CheckedAnswer {
        let value: NowNext?
        let version: EPGReadVersion?
        let readNumber: UInt64?
    }

    private func askChecked(_ lookup: Lookup, at: Date) async -> CheckedAnswer {
        if let pageReader {
            let answer = await pageReader.answer(for: lookup, at: at)
            guard case .value(let value) = answer.outcome else {
                return CheckedAnswer(value: nil, version: nil, readNumber: nil)
            }
            return CheckedAnswer(value: value, version: answer.version, readNumber: answer.readNumber)
        }
        do {
            let read = try await reader.nowNextRead(lookup, sourceID: sourceID, at: at)
            return CheckedAnswer(value: read.nowNext, version: read.version, readNumber: nil)
        } catch {
            return CheckedAnswer(value: nil, version: nil, readNumber: nil)
        }
    }

    /// Der Stand beim Fragen beziehungsweise beim Rücklauf (Invariante S).
    private func stamp() -> EPGAskStamp {
        EPGAskStamp(published: consumerGuard.epoch, order: versionOrder.count)
    }

    /// **Die eine Annahme der Liste** (S1, Z L1–L5): abgebrochen → pausiert → Ereignis in fester Reihenfolge.
    private func admission(_ asked: EPGAskStamp) -> EPGStandVerdict {
        EPGStandVerdict.judge(asked: asked, now: stamp(), isCancelled: Task.isCancelled, isActive: isActive)
    }

    /// **Der offene Weg einer Zeile** (V2, V3, V6, V7, V-08, V-09, V-12, Z L1–L8): seitenweise, mit Beschreibung einzeln.
    ///
    /// Jede Wirkung eines Rücklaufs steht hinter genau einer Annahme (`admission`): `current` erlaubt Schreiben, Leeren und
    /// Fassungswechsel; `askAgain` (Ereignis überquert) fragt höchstens zweimal neu; `drop` (abgebrochen, pausiert) ändert
    /// nichts — außer der Bedarfsrückgabe (L4). Ein Lesefehler leert nur einen abgelaufenen oder veralteten Eintrag.
    private func loadChecked(_ lookup: Lookup, at: Date) async {
        let box = box(for: lookup)
        if let existing = box.entry, existing.expiresAt > at, !isOutdated(existing) { return }
        guard !inFlight.contains(lookup) else { return }
        inFlight.insert(lookup)
        defer { inFlight.remove(lookup) }

        for _ in 0..<Self.maxCheckedAsks {
            let asked = stamp()
            let answer = await askChecked(lookup, at: at)
            switch admission(asked) {
            case .drop(.cancelled):
                handBack(lookup, at: at)
                return
            case .drop: return
            case .askAgain: continue
            case .current: break
            }
            guard let value = answer.value else {
                clearAfterFailedRead(box, at: at)
                return
            }
            guard commit(answer, value: value, asked: asked, lookup: lookup, at: at) else { continue }
            return
        }
    }

    /// Schreibt einen angenommenen Wert. `false` heißt Nachzügler oder unvergleichbare Fassung: verwerfen, neu fragen.
    private func commit(
        _ answer: CheckedAnswer, value: NowNext, asked: EPGAskStamp, lookup: Lookup, at: Date
    ) -> Bool {
        // Eine ältere Seitenlesung darf eine neuere nie überschreiben (V-08; die Lesenummer ist die Lesereihenfolge).
        if let number = answer.readNumber, number < lastReadNumber { return false }
        // Die Fassung: Seitenantworten sind über die Lesenummer geordnet; beim Einzelweg entscheidet Happens-before.
        let token = consumerGuard.token(answer.version)
        let judgement = versionOrder.judge(token, askedAt: answer.readNumber == nil ? asked.order : .max)
        if judgement == .unordered { return false }
        if let number = answer.readNumber { lastReadNumber = number }
        let versionChanged = judgement == .newer
        if versionChanged { versionGeneration += 1 }
        versionOrder.remember(token)
        box(for: lookup).entry = Entry(
            value: value, expiresAt: expiration(for: value, at: at),
            epoch: asked.published, versionGeneration: versionGeneration
        )
        if versionChanged { reloadVisibleAfterVersionChange(at: at, except: lookup) }
        return true
    }

    /// **Bedarfsrückgabe** (Z L4): Wird ein Aufrufer abgebrochen, während der Sender von einer anderen Zeile noch gebraucht
    /// wird (er ist sichtbar gemeldet und die Liste aktiv), liest eine eigene, nicht abgebrochene Task ihn mit neuem Stempel.
    /// Sonst geschähe nichts: Die andere Zeile fand `inFlight` vor und kehrte zurück. Ein unsichtbarer Sender löst nichts aus.
    private func handBack(_ lookup: Lookup, at: Date) {
        guard isActive, sichtbarkeit.visible.contains(lookup) else { return }
        Task { [weak self] in await self?.loadIfNeeded(lookup, at: at) }
    }

    /// Keine Antwort (die Annahme hat der Aufrufer getroffen): Ein Lesefehler leert nur einen abgelaufenen oder veralteten
    /// Eintrag, nie einen gültigen (V-05, V7).
    private func clearAfterFailedRead(_ box: EntryBox, at: Date) {
        epgReadLogger.error("epg-read-failed type=checked-read")
        if let stale = box.entry, stale.expiresAt <= at || isOutdated(stale) { box.entry = nil }
    }

    /// Nur für Tests: setzt die Nummer der zuletzt übernommenen Lesung (V-08 ohne vertauschte Ankunft nachzustellen).
    func setLastReadNumberForTesting(_ number: UInt64) { lastReadNumber = number }

    private func reloadVisibleAfterVersionChange(at: Date, except lookup: Lookup) {
        let others = sichtbarkeit.visible.filter { $0 != lookup }
        guard !others.isEmpty else { return }
        Task { [weak self] in await self?.reloadBundled(others, at: at) }
    }

    private func expiration(for result: NowNext, at: Date) -> Date {
        if let now = result.now { return now.stop }
        if let next = result.next { return next.start }
        // Nichts läuft und nichts Bekanntes kommt: in einer Minute (nächster Tick) erneut prüfen.
        return at.addingTimeInterval(60)
    }

    /// Legt bei Bedarf eine `EntryBox` für `lookup` an. Der Aufruf auch aus dem Lesepfad
    /// `entry(for:)` heraus ist unbedenklich, WEIL `boxes` `@ObservationIgnored` ist — eine
    /// Mutation des Dictionaries während der Body-Auswertung löst keine Invalidierung aus.
    private func box(for lookup: Lookup) -> EntryBox {
        if let existing = boxes[lookup] { return existing }
        let box = EntryBox()
        boxes[lookup] = box
        return box
    }
}

/// **Die An- und Abmeldung einer Senderzeile — einmal gebaut statt dreimal** (B-707).
///
/// **Das Problem war nicht die Task-Identität, sondern die Buchführung.** Eine Zeile meldete sich
/// unter dem Schlüssel an, den sie beim Erscheinen hatte, und beim Verschwinden unter dem, den sie
/// gerade hat. Solange sich nichts ändert, ist das dasselbe. Benennt der Anbieter einen Sender aber
/// um, bleibt die Zeile dieselbe (ihre Identität ist der Stream, nicht der Name) — und dann meldet
/// sie einen Schlüssel ab, der nie angemeldet war, während der ursprüngliche für immer als sichtbar
/// verbucht bleibt. Diese Lücke ist ÄLTER als B-707: Sie traf schon Kennungswechsel, nur waren die
/// viel seltener als Namensänderungen.
///
/// **Der Merker ist die Lösung, nicht die erweiterte Task-Identität.** `.task(id:)` bricht bei
/// einem Wechsel nur den alten Task ab — es räumt nichts auf; und `.onDisappear` feuert bei einem
/// Wechsel gar nicht. Nur ein festgehaltener „so war ich angemeldet"-Wert kann das ausgleichen.
///
/// **Genau ein Ort:** Nach diesem Baustein ruft keine Zeile mehr `rowAppeared`/`rowDisappeared`
/// direkt auf. Eine vierte Zeile kann die Lücke damit nicht neu aufreissen — dreimal in diesem
/// Punkt habe ich nur eine von mehreren gleichartigen Stellen repariert.
private struct NowNextRegistration: ViewModifier {
    let lookup: LiveProgrammeLayout.ChannelLookup?
    let store: NowNextViewStore?

    @State private var angemeldet: LiveProgrammeLayout.ChannelLookup?

    /// Der Store entsteht asynchron im `.task` der Liste. Ohne seinen Bereitschaftsanteil verlören
    /// die ersten sichtbaren Zeilen dieses Rennen dauerhaft — der Schlüssel ändert sich ja nicht.
    private struct TaskID: Hashable {
        let lookup: LiveProgrammeLayout.ChannelLookup?
        let storeReady: Bool
    }

    func body(content: Content) -> some View {
        content
            .task(id: TaskID(lookup: lookup, storeReady: store != nil)) {
                guard let store else { return }
                guard let lookup else {
                    if let alt = angemeldet { store.rowDisappeared(alt) }
                    angemeldet = nil
                    return
                }
                guard angemeldet != lookup else { return }
                let vorher = angemeldet
                // **Merker VOR dem Aufruf setzen.** Bricht der Task danach ab, ist er höchstens zu
                // früh gesetzt — ein Abmelden ohne Anmeldung ist folgenlos. Umgekehrt wäre die
                // Anmeldung erfolgt und der Merker fehlte: der Schlüssel bliebe für immer stehen.
                angemeldet = lookup
                await store.rowAppeared(lookup, replacing: vorher, at: Date())
            }
            .onDisappear {
                guard let store, let alt = angemeldet else { return }
                store.rowDisappeared(alt)
                angemeldet = nil
            }
    }
}

extension View {
    /// Meldet die Zeile beim Now/Next-Speicher an, solange sie sichtbar ist — und gleicht einen
    /// Schlüsselwechsel aus. Siehe `NowNextRegistration`.
    func nowNextRegistration(
        _ lookup: LiveProgrammeLayout.ChannelLookup?,
        in store: NowNextViewStore?
    ) -> some View {
        modifier(NowNextRegistration(lookup: lookup, store: store))
    }
}
