import Foundation
import SwiftUI
import SwiftData
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync

/// Karten-/Artwork-relevante Kanal-Felder (B-410 Teil 2 —
/// Grid-Umbau): `RailArtworkStore` und `CatalogItemMapping` werden generisch, damit sowohl
/// `CachedChannel`-`@Query`-Treffer (Home-Rails, bounded) als auch `CachedChannelSnapshot`-Fenster
/// (`CatalogGroupGridScreen`, paginiert) dieselbe Karten-/Cache-Logik nutzen können, ohne sie zu
/// duplizieren — Muster `ChannelRowDisplayable` in `ChannelRow.swift`.
protocol CatalogDisplayable {
    /// TMDB-Kennung laut Anbieter, falls vorhanden — siehe `CachedChannel.providerTMDBID`.
    var providerTMDBID: Int? { get }
    /// Wertung laut Anbieter, kanonisch — siehe `CachedChannel.providerRating`.
    var providerRating: String? { get }
    var streamID: String { get }
    var name: String { get }
    var logoURL: String? { get }
    var groupTitle: String? { get }
    var kind: ChannelKind { get }
    var sourceID: UUID? { get }
}

extension CachedChannel: CatalogDisplayable {}
extension CachedChannelSnapshot: CatalogDisplayable {}

extension CatalogDisplayable {
    /// Das Wertungs-Abzeichen einer Kachel als **fertiger Anzeigetext** — `nil` heißt kein
    /// Abzeichen (B-783, B-822 PR 5a-2).
    ///
    /// Die Wertung kommt aus der Katalogzeile, also ohne Netz und ohne Nachschlag (Invariante I6).
    /// Filme und Xtream-Serien tragen eine (Serien seit B-835); Live-Sender und M3U liefern `nil`.
    /// Was als Wertung durchgeht, entscheidet allein `PosterRatingBadge` — insbesondere ist eine
    /// Null keine (Begründung dort). Der Wert hängt bewusst nicht an den TMDB-Schaltern: Er ist
    /// Anbieterdaten und verlässt das Gerät nie.
    var providerRatingText: String? {
        kind == .live ? nil : PosterRatingBadge.text(for: providerRating)
    }
}

/// App-weiter Besitzer des Artwork-Loaders und des Anzeige-Speichers (B-660). Rails und Raster
/// teilen Drossel, Fehltreffer-Memo und bereits aufgelöste Bildadressen. Der Schlüssel ist der
/// bereinigte Titel, nicht die Zeile — derselbe Film unter zwei Quellen teilt den Eintrag.
@MainActor @Observable
final class ArtworkLoaderProvider {
    let loader: CardArtworkLoader
    /// Der eine Anzeige-Speicher der App. Bildschirme greifen ihn ab, statt einen eigenen zu bauen.
    let sharedArtworkStore: RailArtworkStore

    init(container: ModelContainer) {
        let loader = CardArtworkLoader(
            store: TMDBTitleStore.make(modelContainer: container),
            // Der Poster-Weg ist die Stelle, an der ein zurückgewiesener Schlüssel wirklich weh tut:
            // Er läuft bei jedem Blättern und hält als einziger eine globale Pause. Die
            // Zugangsfabrik meldet eine Ablehnung an den Abholweg (B-902 PR 4a, Plan Abschnitt 4).
            makeAccess: TMDBAccessFactory.makeAccess
        )
        self.loader = loader
        sharedArtworkStore = RailArtworkStore(loader: loader)
    }
}

/// Artwork-Lookup für Rails/Grids — seit B-433 cache-first MIT gedrosseltem Netz-Nachladen
/// pro sichtbarer Karte (`CardArtworkLoader`, IPTVMetadata):
/// vorher war dieser Store cache-only und Poster erschienen erst nach
/// einem Detail-Besuch desselben Titels. Drossel/Fehltreffer-Memo/Cache-Reihenfolge leben
/// getestet im Loader; ohne Treffer bleibt die Karte beim Kanal-Logo (Aufrufer-Fallback).
///
/// Muster `NowNextViewStore`: On-Demand pro sichtbarer Karte, Zusammenschluss gleichzeitiger
/// Nachschläge, Treffer-Cache. Das frühere „Fehltreffer nie merken"
/// ist in den Loader gewandert (15-min-Memo, Cache-Check DAVOR) — ein zwischenzeitlicher
/// Detail-Besuch scheint weiterhin durch, wiederholte No-Match-Suchen entfallen.
///
/// **Seit B-660 app-weit statt je Bildschirm.** Wer `loadIfNeeded` abwartet, darf danach das
/// Ergebnis lesen — auch wenn ein anderer Bildschirm denselben Titel gerade auflöst; vorher kehrte
/// ein solcher Aufruf leer zurück (`ArtworkSingleFlight`).
@MainActor @Observable
final class RailArtworkStore {
    /// Gedeckelt statt nackt (B-660): Der Speicher lebt jetzt so lange wie die App, und ein
    /// Katalog mit 50.000 Titeln könnte ihn sonst über eine lange Sitzung vollständig füllen.
    /// Begründung von Deckel und Verdrängungsregel steht an `ArtworkURLCache`.
    /// B-902 PR 4a: TMDB-Plakate und -Wertungen getrennt nach Güte der Zuordnung (Plan 5.2) —
    /// vertrauenswürdig verdrängt TMDB den Anbieter, schwach füllt TMDB nur Lücken
    /// (`TMDBCardRules`). Werte als Zeichenketten, damit der gedeckelte `ArtworkURLCache` trägt.
    private var posterURLs = ArtworkURLCache<EnrichmentDisplayKey>()
    private var weakPosterURLs = ArtworkURLCache<EnrichmentDisplayKey>()
    private var trustedRatings = ArtworkURLCache<EnrichmentDisplayKey>()
    private var weakRatings = ArtworkURLCache<EnrichmentDisplayKey>()
    /// Schlüssel mit gelesener TMDB-Zeile, auch ohne Plakat und gültige Wertung:
    /// Eine Zeile mit nur einem Jahr ist für die tvOS-Fokuszeile ein Wert und muss ihr Lesen anstoßen.
    /// Der gespeicherte Text ist ein bloßer Merker.
    private var matchedKeys = ArtworkURLCache<EnrichmentDisplayKey>()
    private var backdropURLs = ArtworkURLCache<EnrichmentDisplayKey>()
    /// Titel besuchter Detailseiten (B-975), je Katalogeintrag. Höchstens ein Eintrag je Besuch.
    var detailTitles: [CatalogEntryKey: VisitedDetailTitle] = [:]
    /// **Getrennt für Poster und Szenenbild** (B-660): Vorher teilten sich
    /// beide einen Merker, obwohl sie in verschiedene Speicher schreiben. Ein laufender
    /// Szenenbild-Nachschlag hätte den Poster-Aufrufer warten lassen — und danach fände der
    /// trotzdem nichts, weil die andere Hälfte gefüllt wurde.
    private let posterFlight = ArtworkSingleFlight<EnrichmentDisplayKey>()
    private let backdropFlight = ArtworkSingleFlight<EnrichmentDisplayKey>()
    /// Nicht dateiprivat: `RailArtworkStore+PosterLookup.swift` liest darüber (SE-0169).
    let loader: CardArtworkLoader
    /// Nicht mehr dateiprivat seit B-783: `RailArtworkStore+PosterLookup.swift` baut dort den
    /// cover-unabhängigen Nachschlag und muss dieselben Schalter fragen (SE-0169 — `private`
    /// reicht nur innerhalb einer Datei).
    /// **Standard seit B-902 PR 4b: `EnrichmentPolicy.standard`** (alles offen) — Bühne und tvOS-Weiterschauen
    /// lesen damit TMDB-Szenenbilder ohne Schalter. Tests dürfen eine geschlossene Policy einspeisen.
    let policy: () -> EnrichmentPolicy
    /// Bildadressen, die gerade als unerreichbar gelten (B-753).
    ///
    /// **Das ist der Riegel-Oeffner.** Bis hierher galt: Traegt ein Kanal irgendein
    /// Anbieter-Bild, wird nie ein TMDB-Plakat geholt — auch dann nicht, wenn die
    /// Anbieter-Adresse ins Leere zeigt. Genau das liess in grossen Xtream-Kategorien
    /// dauerhaft Kacheln leer, verteilt zwischen geladenen Postern, weil es ein
    /// Per-Titel-Merkmal der Anbieterdaten ist. Eine gemeldete Adresse zaehlt als „nicht
    /// vorhanden“, und erst dadurch oeffnet sich der Ersatzweg.
    ///
    /// Deckel, Ablauf und die Eskalation wiederholter Aussetzer liegen in `PosterFailureMemo` —
    /// Begruendung dort. Bewusst **prozess-lokal und nicht persistiert**: Ein Anbieter kann ein
    /// Bild jederzeit nachliefern, und der naechste App-Start ist der billigste Weg, das erneut
    /// zu pruefen.
    private var posterFailures = PosterFailureMemo()
    /// Eine Uhr, die nicht mit der Systemzeit springt. Injizierbar, damit Ablauf und Eskalation
    /// ohne Warten pruefbar bleiben.
    private let now: () -> ContinuousClock.Instant
    /// Das Warten bis zu einer Frist — injizierbar aus demselben Grund wie die Uhr.
    private let sleepUntil: @Sendable (ContinuousClock.Instant) async -> Void
    /// **Der eine Wecker fuer den naechsten Ablauf**.
    ///
    /// Ein `@Observable`-Speicher kann Aenderungen melden, aber nicht das Vergehen von Zeit. Ohne
    /// diesen Wecker behielte eine sichtbar bleibende Kachel ihr TMDB-Ersatzbild ueber die
    /// zugesagten fuenf Minuten hinaus — bis sie zufaellig aus einem anderen Grund neu gezeichnet
    /// wird.
    ///
    /// **Ein Wecker fuer alle Karten, nicht einer je Karte.** Ein Zeitgeber je Kachel waere in
    /// einem 50.000-Titel-Katalog genau die Sorte Aufwand, die Architekturregel 7 verbietet.
    /// Geweckt wird immer nur zur fruehesten ausstehenden Frist; danach rechnet der Speicher die
    /// naechste aus.
    ///
    /// **Besitz und Abbruch:** Der Speicher besitzt den Auftrag allein und bricht den vorherigen
    /// ab, bevor er einen neuen stellt. Der Auftrag haelt `self` nur schwach — ein bereits
    /// gestellter Wecker haelt den Speicher also nicht am Leben und findet nach dessen Ende
    /// nichts mehr vor, das er melden koennte.
    private var expiryTask: Task<Void, Never>?
    /// Die Frist, auf die der Wecker gerade gestellt ist.
    private var scheduledExpiry: ContinuousClock.Instant?

    init(
        loader: CardArtworkLoader,
        policy: @escaping () -> EnrichmentPolicy = { EnrichmentPolicy.standard },
        posterFailures: PosterFailureMemo = PosterFailureMemo(),
        now: @escaping () -> ContinuousClock.Instant = { ContinuousClock().now },
        sleepUntil: @escaping @Sendable (ContinuousClock.Instant) async -> Void = { deadline in
            try? await ContinuousClock().sleep(until: deadline)
        }
    ) {
        self.loader = loader
        self.policy = policy
        self.posterFailures = posterFailures
        self.now = now
        self.sleepUntil = sleepUntil
    }

    convenience init(loader: CardArtworkLoader, isEnabled: @escaping () -> Bool) {
        self.init(loader: loader, policy: { EnrichmentPolicy(enrichmentEnabled: isEnabled()) })
    }

    /// Meldet einen gescheiterten Bildabruf (B-753). Aufrufer ist die Karte selbst, sobald ihr
    /// Ladeversuch endgueltig gescheitert ist — Abbrueche zaehlen ausdruecklich nicht (siehe
    /// `CachedPosterImage.onUnavailable`). Wie lange die Meldung nachwirkt, entscheidet die
    /// Fehlerart, nicht diese Stelle.
    func markPosterUnavailable(_ urlString: String, kind: PosterFailureKind) {
        let expiry = posterFailures.record(urlString, kind: kind, now: now())
        // Nur umstellen, wenn diese Frist frueher ist als die, auf die der Wecker steht — der
        // haeufige Fall kostet damit keinen Durchlauf durch den Speicher.
        guard let expiry, scheduledExpiry.map({ expiry < $0 }) ?? true else { return }
        scheduleExpiry(at: expiry)
    }

    private func scheduleExpiry(at deadline: ContinuousClock.Instant) {
        expiryTask?.cancel()
        scheduledExpiry = deadline
        let sleepUntil = sleepUntil
        expiryTask = Task { [weak self] in
            await sleepUntil(deadline)
            guard !Task.isCancelled else { return }
            self?.handleExpiryElapsed()
        }
    }

    /// Eine Frist ist abgelaufen: Der Speicher meldet die Aenderung — dadurch zeichnen die Karten
    /// neu, das wieder gueltige Anbieter-Cover erscheint, und die Lade-Identitaet der Karte
    /// wechselt, was den Ladeweg von selbst erneut anstoesst. Danach wird auf die naechste
    /// ausstehende Frist gestellt.
    private func handleExpiryElapsed() {
        posterFailures.noteExpiryElapsed()
        scheduledExpiry = nil
        guard let next = posterFailures.nextExpiry(after: now()) else { return }
        scheduleExpiry(at: next)
    }

    /// Gilt diese Adresse gerade als unerreichbar? Die Karten-Abbildung fragt danach, damit ein
    /// totes Anbieter-Cover nicht weiter als Rueckfall unter dem TMDB-Treffer liegen bleibt.
    func isPosterUnavailable(_ urlString: String?) -> Bool {
        posterFailures.isUnavailable(urlString, now: now())
    }

    /// Das Anbieter-Bild, das fuer diese Karte noch zaehlt — `nil`, wenn keines vorliegt ODER
    /// das vorhandene sich als unerreichbar erwiesen hat.
    ///
    /// **Diese eine Funktion ersetzt die drei Kopien der Bedingung `logoURL?.isEmpty != false`
    /// in diesem Typ** (Lesen, Suchschluessel, Laden). Drei Kopien einer Regel laufen frueher
    /// oder spaeter auseinander, und genau hier musste sich die Regel aendern.
    ///
    /// Eine **vierte** Kopie steht unveraendert in `CardArtworkLoader.posterURL` und bleibt
    /// bewusst stehen: Sie ist der Riegel des Paket-Codes gegen jeden kuenftigen Aufrufer, der
    /// diesen Speicher gar nicht kennt. Von hier aus bekommt sie schlicht `nil` gereicht, sobald
    /// die Adresse als unerreichbar gilt — sie muss also nichts von dieser Liste wissen.
    func effectiveProviderPosterURL<Channel: CatalogDisplayable>(for channel: Channel) -> String? {
        effectiveProviderPosterURL(channel.logoURL)
    }

    /// Wirksame Anbieter-Poster-URL oder `nil` (leer / als unerreichbar gemerkt).
    /// Nicht `private`: `RailArtworkStore+PosterLookup` braucht dieselbe Regel.
    func effectiveProviderPosterURL(_ providerPosterURL: String?) -> String? {
        guard let providerPosterURL, !providerPosterURL.isEmpty,
              !isPosterUnavailable(providerPosterURL) else { return nil }
        return providerPosterURL
    }

    /// Ein Treffer zaehlt nur, solange er sich nicht selbst als unerreichbar erwiesen hat
    /// (B-753). Ohne diese Pruefung endete die Ersatzkette in einer Schleife: Ein totes
    /// TMDB-Plakat bliebe der gemeldete Anzeigewert, die Karte versuchte es endlos erneut.
    private func availablePoster(_ key: EnrichmentDisplayKey, providerPoster: String? = nil) -> String? {
        if let trusted = posterURLs[key], !isPosterUnavailable(trusted) { return trusted }
        // Schwache Zuordnung: TMDB nur, wenn der Anbieter kein (wirksames) Cover hat.
        guard effectiveProviderPosterURL(providerPoster) == nil,
              let weak = weakPosterURLs[key], !isPosterUnavailable(weak) else { return nil }
        return weak
    }

    /// Die Wertung einer Kachel als **fertiger Anzeigetext** (B-902 PR 4a, Plan 5.3): vertrauenswürdige
    /// TMDB-Wertung (ab der Mindeststimmenzahl) vor dem Anbieter, sonst der Anbieter, sonst eine
    /// TMDB-Wertung aus schwacher Zuordnung als Lückenfüller. Live-Sender haben keine.
    func ratingText<Channel: CatalogDisplayable>(for channel: Channel) -> String? {
        guard channel.kind != .live else { return nil }
        let key = EnrichmentIdentity(channel: channel)?.displayKey
        let raw = key.flatMap { trustedRatings[$0] } ?? channel.providerRating ?? key.flatMap { weakRatings[$0] }
        return PosterRatingBadge.text(for: raw)
    }

    /// Serien-Fassung von `ratingText(for:)`: M3U-Serien haben keine
    /// Anbieter-Wertung, ihre Zuordnung über den Titel ist meist schwach — eine TMDB-Wertung mit
    /// ausreichend Stimmen füllt dann die Lücke, wie bei Kanälen ohne Anbieter-Wertung.
    func ratingText(seriesTitle: String) -> String? {
        guard let key = displayKey(seriesTitle: seriesTitle) else { return nil }
        return PosterRatingBadge.text(for: trustedRatings[key] ?? weakRatings[key])
    }

    /// Synchroner Lese-Zugriff für die Karten-Darstellung — `nil`, solange (noch) kein
    /// Cache-Treffer geladen wurde oder der Kanal keinen Suchschlüssel hat (z.B. Live-Kanal).
    /// Auch hier Opt-in-gebunden: nach dem Abschalten liefern bereits geladene Treffer `nil`.
    func posterURL<Channel: CatalogDisplayable>(for channel: Channel) -> String? {
        posterIdentity(for: channel).flatMap { availablePoster($0.displayKey, providerPoster: channel.logoURL) }
    }

    /// Synchroner Lese-Zugriff für die Hero-Bühne — `nil`, solange (noch) kein Cache-Treffer
    /// geladen wurde. Bewusst OHNE `channel.logoURL`-Guard: Ein Sender-Logo ersetzt kein
    /// Szenenbild. Opt-in-gebunden wie Poster (B-474).
    func backdropURL<Channel: CatalogDisplayable>(for channel: Channel) -> String? {
        backdropDisplayKey(for: channel).flatMap { backdropURLs[$0] }
    }

    /// Direkter Cache-Zugriff über den Anzeige-Schlüssel (gezielter Backdrop-Refresh) —
    /// Opt-in-gebunden wie `posterURL(forKey:)`.
    func backdropURL(forKey key: EnrichmentDisplayKey) -> String? {
        guard policy().allowsArtwork else { return nil }
        return backdropURLs[key]
    }

    /// Direkter Cache-Zugriff über den Anzeige-Schlüssel (B-481, gezielter Poster-Refresh) —
    /// an die aktuelle Artwork-Policy gebunden wie `posterURL(for:)`.
    /// - Parameter providerPoster: das Anbieter-Cover der Karte, an die zugestellt wird. Ein Plakat aus
    ///   **schwacher** Zuordnung verdrängt es nicht (Plan 5.2) — ohne Angabe gilt die Karte als
    ///   coverlos.
    func posterURL(forKey key: EnrichmentDisplayKey, providerPoster: String? = nil) -> String? {
        availablePoster(key, providerPoster: providerPoster)
    }

    /// Lädt den Cache-Treffer für `channel`, falls noch keiner vorliegt. Live-Kanäle und Kanäle
    /// ohne brauchbaren Titel überspringen sich selbst (kein Suchschlüssel). Die injizierte
    /// Artwork-Policy gilt auch für Cache-Treffer: Ist sie in einem Test oder Spezialpfad aus,
    /// dürfen Rails/Grids keine gecachten TMDB-Poster-URLs an `AsyncImage` weitergeben.
    func loadIfNeeded<Channel: CatalogDisplayable>(
        for channel: Channel,
        isStillAllowed: @escaping @Sendable () -> Bool = { true }
    ) async {
        guard let identity = EnrichmentIdentity(channel: channel) else { return }
        await loadIfNeeded(
            identity,
            providerPosterURL: effectiveProviderPosterURL(for: channel),
            isStillAllowed: isStillAllowed
        )
    }

    /// Lädt den Backdrop-Cache-Treffer für `channel`, falls noch keiner vorliegt — gleicher
    /// Suchschlüssel wie Poster, eigenes Dictionary. Kein `logoURL`-Guard (siehe `backdropURL(for:)`):
    /// B-809 sucht auch mit Anbieterposter; die Eindeutigkeit liegt in `bestMatch`.
    func loadBackdropIfNeeded<Channel: CatalogDisplayable>(for channel: Channel) async {
        guard let identity = EnrichmentIdentity(channel: channel) else { return }
        await loadBackdropIfNeeded(identity)
    }

    /// Episoden-Fassung (B-213): Weiterschauen-Karten für Serien-Episoden haben KEINEN
    /// `CatalogDisplayable`-Kanal (Episoden werden nicht gecacht, siehe Architecture.md) — der
    /// Lookup läuft stattdessen direkt über den am `WatchProgress` gesnapshotteten Serientitel
    /// (`episodeSeriesTitle`, IMMER `.tv`, da eine Episode nur zu einer Serie gehören kann).
    /// Seit B-425 nutzen auch die Serien-Karten des M3U-Verzeichnisses (`CachedSeriesSnapshot`,
    /// `displayTitle`) diesen Titel-basierten Weg.
    ///
    /// **B-809 / DisplayArtworkPriority:** Beim *Laden* wird `providerPosterURL` absichtlich oft
    /// weggelassen, damit ein Episoden-Still die TMDB-Suche nicht blockiert. Die *Anzeige* fällt
    /// fehlendes TMDB-Cover über `CatalogItemMapping.catalogItem(series:)` auf `series.logoURL`
    /// zurück — das ist die bewusste Aufhebung der alten B-544-Anzeigesperre, nicht ein Lade-Verbot.
    ///
    /// **B-902 PR 4a:** Die Serien-Karten des M3U-Verzeichnisses reichen
    /// `series.logoURL` bewusst NICHT als Anbieter-Cover herein, obwohl ihre Zuordnung ohne Kennung
    /// und Jahr immer schwach ist. Das Feld ist laut `CachedSeries.logoURL` das Logo der ersten
    /// Episode — ein Platzhalter, oft ein Folgen-Still (B-584), kein Cover. Als Cover gezählt, zeigte
    /// jede M3U-Serie wieder das Still statt des Serienplakats; die Vorrangregel 5.2 schützt echte
    /// Anbieter-Cover, keine Platzhalter.
    func posterURL(seriesTitle: String, providerPosterURL: String? = nil) -> String? {
        posterIdentity(seriesTitle: seriesTitle, providerPosterURL: providerPosterURL)
            .flatMap { availablePoster($0.displayKey, providerPoster: providerPosterURL) }
    }

    /// Episoden-Fassung von `loadIfNeeded(for:)` — siehe `posterURL(seriesTitle:)`-Doku.
    func loadIfNeeded(
        seriesTitle: String,
        providerPosterURL: String? = nil,
        isStillAllowed: @escaping @Sendable () -> Bool = { true }
    ) async {
        guard let identity = EnrichmentIdentity(title: seriesTitle, mediaType: .tv) else { return }
        await loadIfNeeded(
            identity,
            providerPosterURL: effectiveProviderPosterURL(providerPosterURL),
            isStillAllowed: isStillAllowed
        )
    }

    /// Das Poster einer Identität **nur aus dem Bestand** in den Anzeige-Speicher holen —
    /// kein Netz. Alle Adressen des Detail-Rückwegs (`reloadFromEnrichment(title:…)`, B-902 PR 5c): Er hat
    /// keinen Netzweg mehr; eine zweite, netzfähige Fassung für eine einzelne Identität gibt es bewusst nicht.
    func hydrateFromCache(_ identity: EnrichmentIdentity) async {
        let key = identity.displayKey
        if posterURLs[key] == nil, weakPosterURLs[key] == nil, let match = await loader.cachedMatch(identity) {
            remember(match, forKey: key)
        }
    }

    /// Der lokale Bestand für eine ganze Seite, **ohne Netz** (B-972): Danach stehen Plakat und Wertung bekannter Titel
    /// schon fest, bevor die Karten erscheinen. Die Werte gehören dem Titel, nicht der Seite: Auch das Ergebnis einer
    /// inzwischen abgelösten Seite ist richtig und darf bleiben.
    func hydrateFromCache(_ identities: [EnrichmentIdentity]) async {
        let missing = identities.filter { !hasCardValue($0.displayKey) }
        guard !missing.isEmpty else { return }
        for (identity, match) in await loader.cachedMatches(missing) where !hasCardValue(identity.displayKey) {
            remember(match, forKey: identity.displayKey)
        }
    }

    /// Nicht mehr dateiprivat seit B-775: `RailArtworkStore+PosterLookup.swift` ist der eine
    /// weitere Aufrufer, und der braucht genau diesen Trichter — nicht eine zweite Kopie davon.
    /// B-902 (F4): **Ohne Riegel am Anbieter-Cover** — jede sichtbare Kachel holt ihren TMDB-Treffer,
    /// Plakat und Wertung in einem Abruf. Was angezeigt wird, entscheidet die Güte beim Lesen.
    func loadIfNeeded(
        _ identity: EnrichmentIdentity,
        providerPosterURL: String?,
        isStillAllowed: @escaping @Sendable () -> Bool = { true }
    ) async {
        guard !Task.isCancelled, isStillAllowed() else { return }
        let key = identity.displayKey
        await posterFlight.runMeasured(
            key,
            hasStoredValue: { hasCardValue(key) },
            work: { [self] in
                guard !Task.isCancelled, isStillAllowed(), !hasCardValue(key) else { return }
                if let match = await loader.cardMatch(identity) {
                    guard !Task.isCancelled, isStillAllowed() else { return }
                    remember(match, forKey: key)
                }
            }
        )
    }

    /// Kanal-Fassung von `hasCardValue(_:)` — die tvOS-Fokuszeile hängt ihren Lesevorgang daran, damit
    /// ein später eintreffender Treffer sie ohne Scrollen nachzieht.
    func hasCardValue<Channel: CatalogDisplayable>(for channel: Channel) -> Bool {
        displayKey(for: channel).map(hasCardValue) ?? false
    }

    /// Serien-Fassung von `hasCardValue(for:)`.
    func hasCardValue(seriesTitle: String) -> Bool {
        displayKey(seriesTitle: seriesTitle).map(hasCardValue) ?? false
    }

    /// Liegt für diesen Schlüssel schon ein Kartenwert (eine gelesene TMDB-Zeile, gleich welcher Güte
    /// und ob mit Plakat oder Wertung)? Nicht `private`: `resolvedPosterKey` meldet genau den Übergang
    /// von „nein" zu „ja".
    func hasCardValue(_ key: EnrichmentDisplayKey) -> Bool {
        matchedKeys[key] != nil || posterURLs[key] != nil || weakPosterURLs[key] != nil
            || trustedRatings[key] != nil || weakRatings[key] != nil
    }

    /// Legt Plakat und Wertung eines Treffers nach Güte ab.
    private func remember(_ match: TMDBMatch, forKey key: EnrichmentDisplayKey) {
        let rating = TMDBCardRules.rating(match: match, providerRating: nil)
        matchedKeys.insert("1", forKey: key)
        switch match.quality {
        case .trusted:
            if let poster = match.details.posterURL { posterURLs.insert(poster, forKey: key) }
            if let rating { trustedRatings.insert(rating, forKey: key) }
        case .weak:
            if let poster = match.details.posterURL { weakPosterURLs.insert(poster, forKey: key) }
            if let rating { weakRatings.insert(rating, forKey: key) }
        }
    }

    /// **Reiner Leseweg für das Szenenbild** (B-979 PR 2): holt ein gespeichertes Szenenbild in den
    /// Anzeige-Speicher — aus der lokalen TMDB-Zeile, **nie** über das Netz (kein Lader mit Nachschlag). Wer danach
    /// noch nachschlagen will, braucht den Vorrat (`loadBackdropWithinBudget`).
    func loadBackdropFromStoreOnly(_ identity: EnrichmentIdentity) async {
        guard policy().allowsArtwork else { return }
        let key = identity.displayKey
        guard backdropURLs[key] == nil, let details = await loader.cachedDetails(identity),
              let path = DisplayArtworkPriority.usable(details.backdropURL) else { return }
        // Nach dem Lesen erneut prüfen: Ein paralleler Lauf kann denselben Schlüssel inzwischen gefüllt haben, und ein
        // abgebrochener Aufruf legt nichts mehr ab.
        guard !Task.isCancelled, backdropURLs[key] == nil else { return }
        backdropURLs.insert(path, forKey: key)
    }

    /// **Das Szenenbild einer Bühnen-Identität: erst der Bestand, dann — und nur dann — der Vorrat.** Der Bestand wird
    /// ausschließlich lesend befragt (`loadBackdropFromStoreOnly`); **jeder** Netzversuch (`loadBackdropIfNeeded`)
    /// folgt erst auf ein erfolgreiches `budget.take()`. Es gibt keine Vorprüfung mehr, auf die ein Netzversuch folgen
    /// könnte, ohne den Vorrat zu verbrauchen. `true`, wenn danach ein Szenenbild vorliegt.
    func loadBackdropWithinBudget(_ identity: EnrichmentIdentity, budget: HeroLookupBudget?) async -> Bool {
        let key = identity.displayKey
        if backdropURL(forKey: key) != nil { return true }
        await loadBackdropFromStoreOnly(identity)
        if backdropURL(forKey: key) != nil { return true }
        // Erst nach dem Lesen des Bestands prüfen: Ein inzwischen abgebrochener Aufbau verbraucht nichts.
        guard !Task.isCancelled, budget?.take() == true else { return false }
        await loadBackdropIfNeeded(identity)
        return backdropURL(forKey: key) != nil
    }

    /// Nicht dateiprivat: Die Weiterschauen-Reihe lädt über die Identität (Episoden haben keinen
    /// Kanal, `HomeScreen+PosterRefresh.swift`).
    func loadBackdropIfNeeded(_ identity: EnrichmentIdentity) async {
        guard policy().allowsArtwork else { return }
        let key = identity.displayKey
        await backdropFlight.runMeasured(
            key,
            hasStoredValue: { backdropURLs[key] != nil },
            work: { [self] in
                guard backdropURLs[key] == nil else { return }
                if let backdropPath = await loader.backdropURL(identity) {
                    backdropURLs.insert(backdropPath, forKey: key)
                }
            }
        )
    }
}

extension TitleMediaType {
    /// Live-Kanäle haben keine TMDB-Entsprechung (Design-Doc) — `nil` statt eines Falls, den es
    /// bei TMDB gar nicht gibt. Modulweit statt dateiprivat, seit `StagePosterStore` (B-747)
    /// dieselbe Zuordnung braucht: zwei Kopien dieser Regel liefen unweigerlich auseinander.
    init?(channelKind: ChannelKind) {
        switch channelKind {
        case .vod: self = .movie
        case .series: self = .tv
        case .live: return nil
        }
    }
}
