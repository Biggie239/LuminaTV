import Foundation
import SwiftData

/// Geräte-lokaler Zeitstempel der letzten erfolgreich abgeschlossenen Aktualisierung EINER Quelle
/// (B-409). Bewusst GETRENNT von `Source.lastRefreshedAt`: der
/// Kanal-/EPG-Cache (`CachedChannel`/`CachedProgramme`) ist nie über CloudKit synchronisiert
/// (Projektregel) — ein per CloudKit verteilter Zeitstempel würde auf Gerät B „gerade
/// eben" anzeigen, obwohl SEIN lokaler Cache leer oder veraltet ist. Dieses Modell lebt deshalb in
/// derselben lokalen Configuration wie `CachedChannel` (siehe `ModelContainerFactory.localTypes`)
/// und bildet die tatsächliche Cache-Frische DIESES Geräts ab — ein Datensatz je `sourceID`.
///
/// Bewusst KEIN `@Attribute(.unique)` auf `sourceID` (Muster: kein anderes `IPTVModels`-Cache-
/// Modell nutzt Unique-Constraints) — die Eindeutigkeit hält `ChannelCacheRepository.markRefreshed`
/// selbst per Fetch-dann-Update/Insert ein, analog zum Replace-Muster der übrigen Cache-Tabellen.
@Model
public final class CachedSourceMeta {
    /// Platzhalter für „auf diesem Gerät noch nie erfolgreich aktualisiert".
    ///
    /// **Wozu es ihn gibt:** Der EPG-Umschwenk (B-600) legt die Meta-Zeile bei Bedarf selbst an —
    /// sie ist das Zuhause des Generations-Markers. Zu diesem Zeitpunkt gibt es aber noch keinen
    /// echten Aktualisierungszeitpunkt; der kommt erst, wenn der ganze Import durch ist.
    ///
    /// **Er darf die Oberfläche nie erreichen**: Ungefiltert
    /// durchgereicht zeigte die Quellenliste „vor 2.025 Jahren", sobald ein erster Import umschwenkt
    /// und der abschließende Zeitstempel ausbleibt — etwa bei einem Abbruch. `lastRefreshed` bildet
    /// den Wert deshalb auf `nil` ab, was genau die dort dokumentierte Bedeutung hat.
    ///
    /// **Zwei erfreuliche Nebeneigenschaften:** Der Platzhalter ist der älteste denkbare Wert, eine
    /// echte Zeitstempel-Zeile gewinnt bei der Duplikat-Konsolidierung also immer; und der erste
    /// erfolgreiche Refresh überschreibt ihn ohnehin.
    public static let neverRefreshed = Date.distantPast

    public var sourceID: UUID = UUID()
    public var lastRefreshedAt: Date = Date()

    /// Die derzeit SICHTBARE EPG-Generation dieser Quelle (B-600) — siehe
    /// `CachedProgramme.generation`.
    ///
    /// **Warum dieser Marker hier liegt und nicht in `UserDefaults`:** Er liegt in demselben Store
    /// wie die Sendungszeilen. Der Umschwenk ist damit ein einziger, unteilbarer Schreibvorgang und
    /// übersteht einen App-Abbruch zu jedem Zeitpunkt — davor gilt der alte Stand, danach der neue,
    /// niemals etwas dazwischen. `UserDefaults` wäre eine eigene Persistenz-Domäne ohne diese
    /// Zusage: Nach einem Abbruch könnten Marker und Daten auseinanderfallen.
    ///
    /// **Präzisierung, die wichtig ist:** Umgeschaltet wird **ausschließlich dieser Marker**, mit
    /// einem eigenen `save()` — das Räumen des alten Bestands folgt erst danach. Ein früherer
    /// Entwurf legte beides in einen `save()`; das sah atomar aus, war es aber nicht, weil ein
    /// Massen-Löschvorgang sofort auf Store-Ebene wirkt und nicht zurückgenommen werden kann
    /// (gemessen). An dieser Reihenfolge hängt außerdem die Nachprüfung beim Lesen.
    ///
    /// `nil` bedeutet „noch nie umgeschaltet" — dann sind genau die Zeilen ohne Generation sichtbar
    /// (Altbestand). Nach dem ersten Import kommt der Wert nicht mehr vor; jeder Umschwenk schreibt
    /// eine frische Generation, damit Markerwerte sich nie wiederholen. Additiv, Migration bleibt
    /// lightweight.
    public var activeProgrammeGeneration: UUID?

    /// Die derzeit sichtbare Katalog-Generation **je Art** (B-612) — siehe `CachedChannel.generation`.
    /// Semantik identisch zum EPG-Marker darüber, inklusive der `nil`-Bedeutung „noch nie
    /// umgeschaltet".
    ///
    /// **Warum drei Felder und nicht eines je Quelle.** Der Xtream-Import läuft in drei getrennten
    /// Stufen, und `replaceChannels(sourceID:kind:)` sagt zu, dass eine vorübergehend scheiternde
    /// Stufe die anderen nicht verliert. Ein einziger Marker bricht diese Zusage in beide
    /// Richtungen: Nach der Live-Stufe umzuschalten machte Filme und Serien (noch alte Generation)
    /// unsichtbar; erst am Ende umzuschalten verwürfe bei einem Fehler in der Filme-Stufe die
    /// bereits fertige Live-Stufe. Der einzige Ausweg mit einem Marker wäre ein Massen-Update der
    /// Generation auf den unberührten Arten — ein Schreiblauf über zehntausende Zeilen und damit
    /// das Gegenteil des Rezepts, das gerade solche Läufe vermeidet.
    ///
    /// Der M3U-Pfad importiert ungescopt und setzt alle drei Marker in **einem** `save()`. Drei
    /// Felder derselben Zeile sind genauso unteilbar wie eines — die Atomarität bleibt.
    public var activeLiveChannelGeneration: UUID?
    public var activeVodChannelGeneration: UUID?
    public var activeSeriesChannelGeneration: UUID?

    /// **Mit welcher Fassung des Anzeigenamens der Sortiertitel dieser Art geschrieben wurde**
    /// (B-724). `0` heißt: gar nicht — der Bestand stammt von vor B-724.
    ///
    /// **Wozu der Stempel da ist.** Seit B-724 sortiert der Katalog nach `sortTitle` statt nach dem
    /// Rohnamen. Diese Spalte ist bei Bestandsinstallationen aber leer, bis die Quelle das nächste
    /// Mal aktualisiert wird — und eine leere Sortierspalte ordnet den Katalog nicht etwa
    /// unbereinigt, sondern **zufällig**. Der Stempel schaltet die Sortierung deshalb erst um, wenn
    /// der Import die Spalte tatsächlich gefüllt hat. Bis dahin gilt die Sortierung nach dem
    /// Rohnamen, also exakt das Verhalten von vor B-724 — kein Rückschritt, nur der vorherige Stand.
    ///
    /// **Drei Felder aus demselben Grund wie die Generationen darüber:** Der Xtream-Import schreibt
    /// je Art getrennt. Ein einziger Stempel für die ganze Quelle wäre nach der Live-Stufe gesetzt,
    /// während Filme und Serien noch leer sind — genau der halbgefüllte Zustand, den er verhindern
    /// soll. Das Raster fragt ohnehin je Art (`channels(sourceID:kind:…)`), die Granularität passt.
    ///
    /// **Verglichen wird gegen `TitleSanitizer.displayTitleVersion`, nicht gegen `0`.** Ändert sich
    /// die Bereinigungsregel, ist ein alter Stempel automatisch veraltet und die Quelle fällt bis
    /// zur nächsten Aktualisierung auf den Rohnamen zurück. Ohne diesen Vergleich zeigte das Raster
    /// den neuen Titel und sortierte nach dem alten — dauerhaft und ohne jedes Anzeichen.
    public var liveSortTitleVersion: Int = 0
    /// **Trägt der sichtbare Live-Bestand Sendernummern?** (B-893 PR 3) Gesetzt bei JEDEM
    /// Live-Umschwenk im selben `save()` wie die Marker — auch zurück auf `false`, wenn die neue
    /// Playlist keine Nummern mehr hat; ein abgebrochener Import ändert nichts. Erst damit
    /// sortiert die Live-Liste nach `CachedChannel.channelSortNumber`. Bestand ohne Flagge
    /// (`false`) sortiert wie bisher. Additiv, lokal, nicht über CloudKit.
    public var liveHasChannelNumbers: Bool = false
    public var vodSortTitleVersion: Int = 0
    public var seriesSortTitleVersion: Int = 0

    /// Der Stempel dieser Art — Lese- und Schreibzugriff an einer Stelle, damit die Zuordnung
    /// Art → Feld nicht an drei Orten getrennt gepflegt wird.
    public func sortTitleVersion(for kind: ChannelKind) -> Int {
        switch kind {
        case .live: liveSortTitleVersion
        case .vod: vodSortTitleVersion
        case .series: seriesSortTitleVersion
        }
    }

    public func setSortTitleVersion(_ version: Int, for kind: ChannelKind) {
        switch kind {
        case .live: liveSortTitleVersion = version
        case .vod: vodSortTitleVersion = version
        case .series: seriesSortTitleVersion = version
        }
    }

    /// **Mit welcher Fassung der Titel-Kennung die Spalte `titleKey` dieser Art geschrieben wurde**
    /// (B-908, Plan 3.3) — Muster `sortTitleVersion`. `0` heißt: gar nicht (Bestand von vor B-908).
    /// Solange der Stempel nicht auf `TitleIdentity.ruleVersion` steht, gilt die Quelle für diese
    /// Art als **nicht zusammengefasst**: Die Lesewege liefern dann „keine Fassungsgruppe", und die
    /// Spalte wird nie halb gelesen.
    ///
    /// Drei Felder aus demselben Grund wie die Generationen: Der Xtream-Import schreibt je Art
    /// getrennt. Es gibt sie für Film und Serie (Xtream-Serien sind eine Zeile je Serie; M3U-Serien
    /// tragen dort nur Folgenzeilen, also leere Kennungen), und für das M3U-Serienverzeichnis
    /// (`CachedSeries`), das mit der Art `.series` umschwenkt. Live wird nie zusammengefasst.
    /// Geschrieben im selben `save()` wie der Generationsmarker (Umschwenk) oder, für Bestand, erst
    /// nach dem letzten Stapel von `TitleKeyReheal`. Additiv, lokal, nicht über CloudKit.
    public var vodTitleKeyVersion: Int = 0
    public var seriesTitleKeyVersion: Int = 0
    public var seriesDirectoryTitleKeyVersion: Int = 0

    /// Der Kennungs-Stempel einer Art — `.live` wird nie zusammengefasst und trägt keinen (immer 0).
    public func titleKeyVersion(for kind: ChannelKind) -> Int {
        switch kind {
        case .live: 0
        case .vod: vodTitleKeyVersion
        case .series: seriesTitleKeyVersion
        }
    }

    public func setTitleKeyVersion(_ version: Int, for kind: ChannelKind) {
        switch kind {
        case .live: break
        case .vod: vodTitleKeyVersion = version
        case .series: seriesTitleKeyVersion = version
        }
    }

    /// Ist die Kennung dieser Art gültig, also mit der aktuellen Regelfassung geschrieben?
    public func hasCurrentTitleKeys(for kind: ChannelKind) -> Bool {
        kind != .live && titleKeyVersion(for: kind) == TitleIdentity.ruleVersion
    }

    /// Dasselbe für das M3U-Serienverzeichnis.
    public var hasCurrentSeriesDirectoryTitleKeys: Bool {
        seriesDirectoryTitleKeyVersion == TitleIdentity.ruleVersion
    }

    /// **Woher der Katalog stammt** — ein Fingerabdruck der Playlist-Adresse (B-708).
    ///
    /// Nur dafür da, einen **Wechsel** zu erkennen: Stellt der Nutzer seine Quelle auf eine andere
    /// Playlist um, ist der neue Bestand mit dem alten nicht mehr vergleichbar. Jeder Vergleich
    /// zwischen zwei Importen — heute der einzige verbliebene Kunde ist das „NEU"-Abzeichen der
    /// M3U-Titel — muss diesen Fall zuerst ausschließen, sonst sähe nach einem Wechsel der
    /// **gesamte** Katalog neu aus.
    ///
    /// **Ein Abgleich, keine Vermutung.** Eine Heuristik („alles fremd, also ausgetauscht")
    /// verwechselte eine frisch angelegte Kategorie mit einem Wechsel und übersähe einen Wechsel
    /// auf lauter kleine Kategorien. Der Abdruck beantwortet genau die Frage, um die es geht.
    ///
    /// **Nur der Abdruck, nie die Adresse.** Die Playlist-Adresse trägt Zugangsdaten und gehört
    /// nach ADR 0002 nicht in den
    /// Cache; ihr SHA-256 dagegen schon — dieselbe Unterscheidung, die `CachedChannel.streamID`
    /// seit jeher trifft. Aus dem Abdruck lässt sich die Adresse nicht zurückgewinnen, und für die
    /// einzige Frage, die hier zählt („ist das dieselbe wie letztes Mal?"), reicht er vollständig.
    public var playlistIdentityDigest: String?

    /// **Der Zugang hinter dieser Quelle** (B-859): SHA-256 über `host:port:username`, ohne
    /// Passwort. Playlist- und Xtream-Fassung desselben Kontos tragen denselben Wert — die
    /// Verbindungsgrenze gilt je Konto, nicht je Quelle. `nil`: kein Panel-Zugang (reine Playlist).
    /// Nur der Abdruck, nie Zugangsdaten (ADR 0002). Additiv, lokal, nicht über CloudKit.
    public var accountDigest: String?

    /// Die zuletzt gelesene Verbindungsgrenze des Anbieters (`max_connections`). `nil`: nie
    /// gelesen oder keine brauchbare Angabe — beides heißt „unbekannt", nie „unbegrenzt".
    public var maxConnections: Int?

    /// Wann die Grenze zuletzt gelesen wurde (auch ein Lesen ohne brauchbare Angabe zählt). `nil`:
    /// noch nie versucht — dann holt der erste Download- oder Wiedergabestart sie einmal nach.
    public var connectionLimitCheckedAt: Date?

    /// **Ablaufdatum des Zugangs laut Anbieter** (B-892, `exp_date`). `nil`: unbekannt,
    /// unbefristet oder nie gelesen — dann zeigt die App nichts. Geschrieben mit derselben
    /// Anmeldeantwort wie `maxConnections`. Additiv, lokal, nicht über CloudKit.
    public var subscriptionExpiresAt: Date?

    /// **Testzugang laut Anbieter** (B-892, `is_trial`). Additiv, lokal, nicht über CloudKit.
    public var subscriptionIsTrial: Bool = false

    /// **Ab wann die Episoden-Erinnerung dieser Quelle geführt wird** (B-726 PR2, Nutzerentscheid
    /// 2026-08-23 „strenge Lesart"). `nil` heißt: noch nie unter der neuen Regel importiert.
    ///
    /// Gesetzt in Phase ③ des Katalog-Umschwenks (`withCatalogGenerationSwap`), im selben `save()`
    /// wie die Marker — **einmalig, wenn er noch fehlt, sonst unangetastet.**
    ///
    /// **Ausnahme, und zwar bewusst (Korrektur):** Ein
    /// Playlist-Wechsel setzt diesen Zeitpunkt auf den Moment des Umschwenks — nicht auf `nil`.
    /// Gesetzt in Phase ③ (`applyCatalogSwapMetaUpdate`, `ChannelCacheRepository
    /// +SeriesEpisodeMemory.swift`), im selben `save()` wie der Umschwenk selbst, unteilbar mit
    /// ihm. Bliebe der alte Zeitpunkt stehen, GÄLTE die Anlaufzeit der ALTEN Playlist sofort weiter
    /// — eine Episode, die im Moment des Wechsels gerade fehlte, hübe ihre Serie beim nächsten
    /// Auftauchen fälschlich hervor (Produktregel 4). Die Anlaufzeit gilt deshalb je PLAYLIST,
    /// nicht je Quelle. Die Episoden-Erinnerung selbst wird beim Wechsel NICHT geräumt (Begründung
    /// an `ChannelCacheRepository.pruneExpiredSeriesEpisodeMemory`) — das ist unabhängig von diesem
    /// Feld: Eine Erinnerungszeile kann nur einen Stempel verhindern, nie einen erzeugen, also
    /// richten Zeilen der alten Playlist keinen Schaden an, während die Anlaufzeit trotzdem neu
    /// beginnt.
    ///
    /// **Wozu es ihn gibt:** Der Playlist-Fingerabdruck (`playlistIdentityDigest`) allein belegt
    /// nicht, seit wann die Episoden-Erinnerung VOLLSTÄNDIG ist — er existiert bereits bei
    /// Bestandsnutzern. Ein Neuzugang an einer BEKANNTEN Serie wird deshalb erst gestempelt, wenn
    /// dieser Zeitpunkt mindestens 3 Tage zurückliegt: Erst dann deckt die Erinnerung das volle
    /// Toleranzfenster aus Produktregel 3 ab, und ein Falsch-Hervorheber (Produktregel 4) ist per
    /// Konstruktion ausgeschlossen. Eine wirklich NEUE Serie ist davon unberührt — sie wird über
    /// das Serien-Verzeichnis erkannt und auch während der Anlaufzeit sofort gestempelt.
    ///
    /// Additiv, lokal, nicht über CloudKit (dasselbe Modell wie die übrigen Cache-Felder).
    public var episodeMemoryTrackedSinceDate: Date?

    /// Herkunft der zuletzt erfolgreich importierten Programmdaten (B-733). Nur Statusworte
    /// `custom` / `header` / `derived` — nie eine Adresse, nie Zugangsdaten. Additiv, lokal,
    /// nicht über CloudKit (dasselbe Modell wie die übrigen Cache-Felder).
    ///
    /// **VERLAUF, kein ZUSTAND (B-733 PR 3, Punkt 5 — bewusste Entscheidung, gilt auch für PR 4/5).**
    /// Das Feld beantwortet „woher kam der zuletzt erfolgreich importierte Programmführer", nicht
    /// „funktioniert die EPG-Aktualisierung gerade". Scheitert ein Abruf, bleibt der Wert deshalb
    /// unverändert stehen — exakt wie `CachedProgramme` selbst beim gleichen Fehlschlag (B-600:
    /// der alte Bestand bleibt vollständig sichtbar). Eine Anzeige, die dieses Feld als
    /// Live-Status liest, würde einen veralteten Erfolg als aktuellen Erfolg missverstehen; sie
    /// muss es zusammen mit `lastRefreshedAt`/dem jüngsten Fehlschlag interpretieren, nicht allein.
    /// `SourceImporterM3UEPGResolutionTests` hält diese Entscheidung fest (T3).
    public var epgOriginRaw: String?

    /// Wann zuletzt ein Programmstand dieser Quelle sichtbar wurde (B-858), gleich ob durch den
    /// vollen Import oder die stille Erneuerung. Getrennt von `lastRefreshedAt`, denn die stille
    /// Erneuerung fasst den Katalog nicht an: „Zuletzt aktualisiert" muss die Katalog-Frische
    /// behalten. `nil` heißt: seit dieser Spalte noch nie, also fällig.
    public var lastProgrammeRefreshAt: Date?

    /// **Status des letzten Abrufs einer externen EPG-Quelle** (B-905, Plan §3.4). Alle drei
    /// Felder sind gerätelokal, additiv und optional; bestehende Playlists lassen sie leer.
    ///
    /// Wann der letzte Versuch angemeldet wurde. Gesetzt unter dem Quellen-Tor, **bevor** die
    /// Adresse gelesen wird (Plan §7.2 Punkt 1).
    public var lastProgrammeAttemptAt: Date?
    /// Die Auftragskennung des letzten Versuchs. Nur der Lauf mit der eigenen Kennung darf
    /// Marker oder Fehlerwort schreiben (Plan §7.2, Fehlerklasse B).
    public var lastProgrammeAttemptID: UUID?
    /// Das feste Statuswort des letzten Abrufs (`download`, `blocked`, `tooLarge`, `unpack`,
    /// `notXMLTV`, `insecureRedirect`, `write`, `addressMissing`, `truncated`) — nie eine Adresse,
    /// nie ein Fehlertext. Als Rohwert gespeichert; die Wortliste liegt in
    /// `EPGProgrammeFailureWord` (IPTVSync). Ein unbekannter Rohwert wird dort zu `nil`.
    public var lastProgrammeFailureRaw: String?

    /// **IANA-Kennung der Serverzeit des Anbieters** (B-891, `server_info.timezone`), in der
    /// Archiv-Startzeiten gelesen werden. Geschrieben mit derselben Anmeldeantwort wie
    /// `maxConnections`; nur eine Kennung, die `TimeZone(identifier:)` kennt, wird gespeichert.
    /// `nil`: nie gelesen oder vom Anbieter nicht (mehr) geliefert — dann gibt es kein Archiv-
    /// Angebot. Additiv, Default `nil`, lokal, nicht über CloudKit.
    public var serverTimeZoneID: String?

    /// **Die Listenmarke der Kennungsliste** (B-905 Stufe 2, Plan §21.2/§21.3): die Generation, für
    /// die im Store eine vollständige `CachedEPGChannelList` steht. Gültig ist die Liste genau dann,
    /// wenn die Marke gleich `activeProgrammeGeneration` derselben gewählten Meta-Zeile ist; sonst
    /// ist sie unsichtbar. Gesetzt wird sie erst vom Umschwenk (Phase ③, im selben Speichervorgang
    /// wie der Marker) und nur, wenn die Listenzeile existiert; geleert wird sie, sobald die
    /// Sendungen einer Generation anders als durch den Import verändert werden. Eine geleerte Marke
    /// kehrt für dieselbe Generation nie zurück. Additiv, Default `nil`, lokal, nicht über CloudKit.
    public var programmeChannelListGeneration: UUID?

    public init(sourceID: UUID, lastRefreshedAt: Date, activeProgrammeGeneration: UUID? = nil) {
        self.sourceID = sourceID
        self.lastRefreshedAt = lastRefreshedAt
        self.activeProgrammeGeneration = activeProgrammeGeneration
    }

    /// Marker der angefragten Art. Bewusst als Funktion statt als Wörterbuch: Die drei Felder sind
    /// SwiftData-Attribute und müssen einzeln existieren; eine Abbildung darüber hält die
    /// Aufrufstellen trotzdem frei von `switch`-Wiederholungen.
    public func activeChannelGeneration(for kind: ChannelKind) -> UUID? {
        switch kind {
        case .live: activeLiveChannelGeneration
        case .vod: activeVodChannelGeneration
        case .series: activeSeriesChannelGeneration
        }
    }

    /// Gegenstück zum Lesen — die einzige Stelle, die einen Katalog-Marker schreibt.
    public func setActiveChannelGeneration(_ generation: UUID?, for kind: ChannelKind) {
        switch kind {
        case .live: activeLiveChannelGeneration = generation
        case .vod: activeVodChannelGeneration = generation
        case .series: activeSeriesChannelGeneration = generation
        }
    }

}
