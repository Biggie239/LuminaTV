import Foundation
import Testing
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVProviders
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-753: Die Ersatzkette der Katalog-Kacheln, vollstaendig durchlaufen.
///
/// Der Befund war ein Fleckenmuster in grossen Xtream-Kategorien: Kacheln bleiben dauerhaft auf
/// der Platzhalterflaeche, verteilt zwischen geladenen Postern. Ursache war eine Sackgasse —
/// traegt ein Kanal irgendein Anbieter-Bild, wurde nie ein Nachschlag-Plakat geholt, auch dann nicht,
/// wenn die Anbieter-Adresse ins Leere zeigt. Es gab also weder Bild noch Ersatz.
///
/// Diese Suite haelt beide Haelften der Regel fest: Ein FUNKTIONIERENDES Anbieter-Cover
/// behaelt bei schwacher Zuordnung Vorrang (Nutzerentscheid vom 2026-09-01, seit B-902 nach Guete), ein
/// als unerreichbar gemeldetes gibt dem TMDB-Plakat den Platz — und die Kette endet, statt sich im Kreis
/// zu drehen. Seit B-902 PR 4a ist der Nachschlag TMDB (`TMDBHostedFake`); der Riegel am Anbieter-Cover
/// ist weg (F4): Jede Kachel laedt ihren Treffer, was sie zeigt, entscheidet die Guete.
@Suite struct PosterFallbackChainHostedTests {
    private static let quelle = UUID()
    private static let anbieterCover = "https://anbieter.example/cover.png"

    private static func matrixFake() -> TMDBHostedFake {
        TMDBHostedFake(.init(603, "The Matrix", file: "matrix.jpg"))
    }

    /// Ein Merker fuer den Beobachtungs-Rueckruf, der ausserhalb des MainActors feuern kann.
    private final class Gemeldet: @unchecked Sendable {
        private let sperre = NSLock()
        private var gesetzt = false
        var wert: Bool {
            sperre.lock(); defer { sperre.unlock() }
            return gesetzt
        }
        func setzen() {
            sperre.lock(); gesetzt = true; sperre.unlock()
        }
    }

    /// Eine Uhr, die der Test weiterstellt — sonst waere der Ablauf des Aussetzer-Merkers nur
    /// durch echtes Warten pruefbar.
    @MainActor
    private final class Stelluhr {
        var jetzt = ContinuousClock().now
        func vor(_ dauer: Duration) { jetzt = jetzt.advanced(by: dauer) }
    }

    /// Ein Wecker, den der Test klingeln laesst. Der Speicher wartet darauf wie auf eine echte
    /// Frist; erst `klingeln()` laesst ihn weiterlaufen — so ist der Ablauf ohne reales Warten
    /// pruefbar.
    private final class Handwecker: @unchecked Sendable {
        private let sperre = NSLock()
        private var wartende: [CheckedContinuation<Void, Never>] = []
        private var gestellteFristen: [ContinuousClock.Instant] = []

        var fristen: [ContinuousClock.Instant] {
            sperre.lock(); defer { sperre.unlock() }
            return gestellteFristen
        }

        func warten(bis frist: ContinuousClock.Instant) async {
            await withCheckedContinuation { fortsetzung in
                sperre.lock()
                gestellteFristen.append(frist)
                wartende.append(fortsetzung)
                sperre.unlock()
            }
        }

        func klingeln() {
            sperre.lock()
            let alle = wartende
            wartende = []
            sperre.unlock()
            alle.forEach { $0.resume() }
        }
    }

    @MainActor
    private func store(
        uhr: Stelluhr = Stelluhr(),
        wecker: Handwecker? = nil,
        fake: TMDBHostedFake = PosterFallbackChainHostedTests.matrixFake()
    ) throws -> RailArtworkStore {
        let container = try ModelContainerFactory.makeInMemoryContainer()
        return RailArtworkStore(
            loader: fake.makeLoader(container: container),
            // Ausdruecklich eingeschaltet, damit kein Test still durchlaeuft, nur weil die
            // Anreicherung ohnehin aus waere.
            policy: { EnrichmentPolicy(enrichmentEnabled: true) },
            posterFailures: PosterFailureMemo(transientLifetime: .seconds(300)),
            now: { MainActor.assumeIsolated { uhr.jetzt } },
            sleepUntil: { frist in
                if let wecker {
                    await wecker.warten(bis: frist)
                } else {
                    // Ohne Wecker klingelt in diesem Test nie etwas — der Ablauf spielt dort
                    // keine Rolle. Ein langer Schlaf statt einer nie eingeloesten Fortsetzung:
                    // Der endet mit dem Testlauf, ohne eine offene Continuation zu hinterlassen.
                    try? await Task.sleep(for: .seconds(3_600))
                }
            }
        )
    }

    private func kanal(_ streamID: String, cover: String?) -> CachedChannel {
        CachedChannel(
            streamID: streamID, name: "The Matrix", logoURL: cover, kind: .vod,
            sourceID: Self.quelle
        )
    }

    /// **Der Kern des Fixes.** Seit F4 laedt die Kachel ihren Treffer auch mit Anbieter-Cover; solange
    /// das Cover gilt, bleibt es bei schwacher Zuordnung stehen, nach der Meldung rueckt das bereits
    /// geholte TMDB-Plakat nach — ohne zweiten Abruf.
    @Test @MainActor func einTotesAnbieterCoverGibtDemTmdbPlakatDenPlatz() async throws {
        let netz = Self.matrixFake()
        let speicher = try store(fake: netz)
        let mitCover = kanal("42", cover: Self.anbieterCover)

        #expect(speicher.effectiveProviderPosterURL(for: mitCover) == Self.anbieterCover)
        #expect(speicher.displayKey(for: mitCover) != nil, "Jede Kachel hat einen Nachschlag-Schluessel (F4).")
        await speicher.loadIfNeeded(for: mitCover)
        #expect(speicher.posterURL(for: mitCover) == nil, "Schwache Zuordnung: das gueltige Cover bleibt.")

        speicher.markPosterUnavailable(Self.anbieterCover, kind: .definitive)

        #expect(speicher.effectiveProviderPosterURL(for: mitCover) == nil)
        #expect(speicher.posterURL(for: mitCover)?.contains("matrix.jpg") == true)
        #expect(netz.requestCount == 1, "Ein Abruf — das Plakat lag schon bereit.")
    }

    /// **B-756: Der Detail-Besuch erreicht die Kachel sofort.**
    ///
    /// Vorher holte die Karte ihr Plakat nur ueber `.task(id:)`, und deren Identitaet aendert sich
    /// durch einen Detail-Besuch nicht — das Plakat erschien erst beim naechsten Aufbau des
    /// Bildschirms. Faellt dieser Test um, ist die Verspaetung zurueck.
    @Test @MainActor func einDetailBesuchBringtDasPlakatSofortAnDieKachel() async throws {
        let bed = try rueckweg()
        let speicher = bed.speicher
        let ohneCover = kanal("42", cover: nil)
        // Der Detail-Besuch hat die Zeile samt Namen im Bestand hinterlassen (B-902 PR 5c: Rückweg cache-only).
        try await bed.anreicherung.store(
            detailZeile(603, poster: "matrix.jpg"),
            searchKey: try #require(EnrichmentIdentity(title: ohneCover.name, mediaType: .movie)).searchKey
        )

        #expect(speicher.posterURL(for: ohneCover) == nil, "Vorbedingung: noch kein Treffer im Speicher.")

        await speicher.reloadFromEnrichment(
            title: ohneCover.name, mediaType: .movie, listTMDBID: nil, detailTMDBID: nil
        )
        #expect(bed.netz.paths.isEmpty, "Der Rückweg fragt nie das Netz.")

        #expect(
            speicher.posterURL(for: ohneCover)?.contains("matrix.jpg") == true,
            "Nach der Meldung liegt der Treffer im Speicher — die Kachel liest ihn beim Zeichnen."
        )
    }

    /// **Die Gegenprobe zu B-756: Der neue Weg hebelt „Anbieter zuerst" NICHT aus.**
    ///
    /// `reloadFromEnrichment` liest bewusst ohne den Anbieter-Riegel (aus dem Bestand) — sonst bekaeme eine Karte mit
    /// Cover nie einen Treffer, obwohl ihr Cover gleich sterben koennte. Was die Kachel ZEIGT,
    /// entscheidet aber weiterhin `posterURL(for:)`. Solange das Cover gilt, bleibt es dabei.
    @Test @MainActor func einDetailBesuchUeberholtEinLebendesCoverNicht() async throws {
        let bed = try rueckweg()
        let speicher = bed.speicher
        let mitCover = kanal("42", cover: Self.anbieterCover)
        try await bed.anreicherung.store(
            detailZeile(603, poster: "matrix.jpg"),
            searchKey: try #require(EnrichmentIdentity(title: mitCover.name, mediaType: .movie)).searchKey
        )

        await speicher.reloadFromEnrichment(
            title: mitCover.name, mediaType: .movie, listTMDBID: nil, detailTMDBID: nil
        )

        #expect(
            speicher.posterURL(for: mitCover) == nil,
            "Anbieter zuerst gilt unveraendert — der Treffer liegt hoechstens bereit."
        )

        speicher.markPosterUnavailable(Self.anbieterCover, kind: .definitive)

        #expect(
            speicher.posterURL(for: mitCover)?.contains("matrix.jpg") == true,
            "Stirbt das Cover, steht der bereits geholte Treffer sofort zur Verfuegung."
        )
    }

    /// Der Nutzerentscheid in einem Test: **Bei schwacher Zuordnung Anbieter zuerst.** Ein Cover, das
    /// nichts gemeldet hat, gilt — das TMDB-Plakat liegt hoechstens bereit. Seit B-902 (F4) wird der
    /// Treffer trotzdem geholt: ein Abruf je Kachel, denn Plakat und Wertung haengen an einer Zeile.
    /// Faellt dieser Test um, zeigt die App bei schwacher Zuordnung stillschweigend TMDB vor dem Anbieter.
    @Test @MainActor func einLebendesAnbieterCoverBehaeltVorrangBeiSchwacherZuordnung() async throws {
        let netz = Self.matrixFake()
        let speicher = try store(fake: netz)
        let mitCover = kanal("42", cover: Self.anbieterCover)

        await speicher.loadIfNeeded(for: mitCover)

        #expect(netz.requestCount == 1, "Seit F4 laedt jede Kachel ihren Treffer — genau einen Abruf.")
        #expect(speicher.posterURL(for: mitCover) == nil)
        #expect(speicher.isPosterUnavailable(Self.anbieterCover) == false)
    }

    /// **Die Kette endet.** Scheitert auch das Nachschlag-Plakat, wird es nicht weiter als Anzeigewert
    /// gemeldet — sonst bliebe die Karte in einer Schleife aus Anzeigen und Scheitern haengen.
    /// Einen dritten Kandidaten gibt es nicht, die Kachel bleibt beim Farbverlauf.
    @Test @MainActor func einTotesNachschlagPlakatBeendetDieKette() async throws {
        let speicher = try store()
        let mitCover = kanal("42", cover: Self.anbieterCover)

        speicher.markPosterUnavailable(Self.anbieterCover, kind: .definitive)
        await speicher.loadIfNeeded(for: mitCover)
        let plakat = try #require(speicher.posterURL(for: mitCover))

        speicher.markPosterUnavailable(plakat, kind: .definitive)

        #expect(speicher.posterURL(for: mitCover) == nil)
        let schluessel = try #require(speicher.displayKey(for: mitCover))
        #expect(speicher.posterURL(forKey: schluessel) == nil)
    }

    /// Ein einzelner Netzaussetzer darf ein intaktes
    /// Anbieter-Cover nicht bis zum App-Neustart verdraengen: Nach Ablauf der Sperre hat es
    /// wieder Vorrang, und der Nachschlag-Weg schliesst sich von selbst.
    @Test @MainActor func einAussetzerVerdraengtDasCoverNurVoruebergehend() async throws {
        let uhr = Stelluhr()
        let speicher = try store(uhr: uhr)
        let mitCover = kanal("42", cover: Self.anbieterCover)

        speicher.markPosterUnavailable(Self.anbieterCover, kind: .transient)
        #expect(speicher.effectiveProviderPosterURL(for: mitCover) == nil)
        await speicher.loadIfNeeded(for: mitCover)
        #expect(speicher.posterURL(for: mitCover)?.contains("matrix.jpg") == true)

        uhr.vor(.seconds(301))

        #expect(speicher.effectiveProviderPosterURL(for: mitCover) == Self.anbieterCover)
        #expect(speicher.posterURL(for: mitCover) == nil, "Das Cover gilt wieder, der Nachschlag tritt zurueck.")
    }

    /// Der Ablauf muss von selbst wirken, ohne dass
    /// der Nutzer scrollt oder sonst etwas den Bildschirm neu zeichnet.
    ///
    /// Geprueft wird deshalb nicht nur, was der Speicher nach dem Ablauf antwortet — das tat der
    /// vorige Test schon —, sondern dass er die Aenderung **meldet**. Erst diese Meldung laesst
    /// die Kachel neu zeichnen, das Anbieter-Cover wieder erscheinen und die Lade-Identitaet
    /// wechseln, was den Ladeweg erneut anstoesst.
    @Test @MainActor func derAblaufMeldetSichVonSelbst() async throws {
        let uhr = Stelluhr()
        let wecker = Handwecker()
        let speicher = try store(uhr: uhr, wecker: wecker)
        let mitCover = kanal("42", cover: Self.anbieterCover)

        speicher.markPosterUnavailable(Self.anbieterCover, kind: .transient)
        #expect(speicher.effectiveProviderPosterURL(for: mitCover) == nil)

        // Der Speicher muss auf die Frist gestellt haben — sonst kann der Ablauf nie wirken.
        try await Task.sleep(for: .milliseconds(50))
        #expect(wecker.fristen.count == 1, "Genau ein Wecker fuer die frueheste Frist.")

        // Ein Beobachter, wie ihn eine gerenderte Kachel aufbaut.
        let gemeldet = Gemeldet()
        withObservationTracking {
            _ = speicher.isPosterUnavailable(Self.anbieterCover)
        } onChange: {
            gemeldet.setzen()
        }

        uhr.vor(.seconds(301))
        wecker.klingeln()
        try await Task.sleep(for: .milliseconds(50))

        #expect(gemeldet.wert, "Der Ablauf muss als Aenderung ankommen, nicht nur als Uhrzeit.")
        #expect(speicher.effectiveProviderPosterURL(for: mitCover) == Self.anbieterCover)
    }

    /// Nach dem Wecken wird auf die naechste ausstehende Frist gestellt — sonst bliebe eine
    /// zweite, spaetere Sperre fuer immer liegen.
    @Test @MainActor func nachDemWeckenFolgtDieNaechsteFrist() async throws {
        let uhr = Stelluhr()
        let wecker = Handwecker()
        let speicher = try store(uhr: uhr, wecker: wecker)

        speicher.markPosterUnavailable(Self.anbieterCover, kind: .transient)
        uhr.vor(.seconds(100))
        speicher.markPosterUnavailable("https://anbieter.example/zweites.png", kind: .transient)
        try await Task.sleep(for: .milliseconds(50))
        #expect(wecker.fristen.count == 1, "Die spaetere Frist stellt den Wecker nicht um.")

        uhr.vor(.seconds(201))
        wecker.klingeln()
        try await Task.sleep(for: .milliseconds(50))

        #expect(wecker.fristen.count == 2, "Jetzt steht der Wecker auf der zweiten Frist.")
        #expect(speicher.isPosterUnavailable(Self.anbieterCover) == false)
        #expect(speicher.isPosterUnavailable("https://anbieter.example/zweites.png"))
    }

    /// Ein dauerhaft stummer Server darf nicht alle fuenf Minuten erneut eine leere Kachel
    /// erzeugen — der zweite Aussetzer derselben Adresse gilt als endgueltig.
    @Test @MainActor func zweiAussetzerZaehlenAlsEndgueltig() throws {
        let uhr = Stelluhr()
        let speicher = try store(uhr: uhr)

        speicher.markPosterUnavailable(Self.anbieterCover, kind: .transient)
        uhr.vor(.seconds(301))
        speicher.markPosterUnavailable(Self.anbieterCover, kind: .transient)
        uhr.vor(.seconds(86_400))

        #expect(speicher.isPosterUnavailable(Self.anbieterCover))
    }

    /// Ein Kanal ohne Anbieter-Bild verhaelt sich unveraendert — der Weg war fuer ihn nie zu.
    @Test @MainActor func einKanalOhneCoverBleibtUnveraendert() async throws {
        let speicher = try store()
        let ohneCover = kanal("43", cover: nil)

        #expect(speicher.effectiveProviderPosterURL(for: ohneCover) == nil)
        await speicher.loadIfNeeded(for: ohneCover)
        #expect(speicher.posterURL(for: ohneCover)?.contains("matrix.jpg") == true)
    }

    /// Die leere Zeichenkette ist kein Bild und darf den Speicher nicht fuellen — sonst
    /// verwandelte ein einziger Anbieter mit leerem `stream_icon`-Feld jeden Kanal ohne Bild
    /// in einen gemeldeten Fehlschlag.
    @Test @MainActor func eineLeereAdresseWirdNichtGemerkt() throws {
        let speicher = try store()
        speicher.markPosterUnavailable("", kind: .definitive)
        #expect(speicher.isPosterUnavailable("") == false)
    }

    /// Die Anzeige-Abbildung darf ein totes Cover nicht als Rueckfall unter dem Nachschlag-Treffer
    /// liegen lassen — sonst zeigte die Karte weiter die tote Adresse und meldete bei jedem
    /// Erscheinen erneut.
    @Test @MainActor func einTotesCoverVerschwindetAusDerAnzeige() throws {
        let mitCover = kanal("42", cover: Self.anbieterCover)

        let mitGueltigemCover = CatalogItemMapping.catalogItem(
            for: mitCover, sourceName: "Quelle", posterURL: nil
        )
        #expect(mitGueltigemCover.posterURLString == Self.anbieterCover)

        let mitTotemCover = CatalogItemMapping.catalogItem(
            for: mitCover, sourceName: "Quelle", posterURL: nil,
            providerPosterIsUnavailable: true
        )
        #expect(mitTotemCover.posterURLString == nil)

        // Liegt ein Nachschlag-Treffer vor, gewinnt der — unabhaengig vom Zustand des Covers.
        let mitErsatz = CatalogItemMapping.catalogItem(
            for: mitCover, sourceName: "Quelle", posterURL: "https://image.tmdb.org/t/p/w500/m.jpg",
            providerPosterIsUnavailable: true
        )
        #expect(mitErsatz.posterURLString == "https://image.tmdb.org/t/p/w500/m.jpg")
    }
}

// MARK: - Rückweg-Bausteine (B-902 PR 5c)

extension PosterFallbackChainHostedTests {
    /// Speicher, Roh-Cache und Netzprotokoll für die Rückweg-Tests (B-902 PR 5c: der Detail-Rückweg
    /// liest nur den Bestand, deshalb legt der Test die Zeile selbst an).
    fileprivate struct Rueckweg {
        let speicher: RailArtworkStore
        let anreicherung: TMDBTitleStore
        let netz: TMDBHostedFake
    }

    @MainActor
    private func rueckweg() throws -> Rueckweg {
        let netz = Self.matrixFake()
        let behaelter = try ModelContainerFactory.makeInMemoryContainer()
        let anreicherung = TMDBTitleStore.make(modelContainer: behaelter)
        let speicher = RailArtworkStore(
            loader: netz.makeLoader(container: behaelter, store: anreicherung),
            policy: { EnrichmentPolicy(enrichmentEnabled: true) }
        )
        return Rueckweg(speicher: speicher, anreicherung: anreicherung, netz: netz)
    }

    /// Eine Zeile, wie ein Detail-Besuch sie hinterlässt.
    private func detailZeile(_ tmdbID: Int, poster: String) -> TMDBTitleDetails {
        TMDBTitleDetails(
            tmdbID: tmdbID, mediaType: .movie, posterURL: "https://image.tmdb.org/t/p/w500/\(poster)",
            matchedTitle: "Titel \(tmdbID)", hasFullDetails: true,
            artworkLanguage: MetadataContentLanguage.current.rawValue
        )
    }
}

/// Eine Katalogzeile hat EINE Identität; Anzeige-Speicher, Rückwärts-Index,
/// Rückruf, Bühne und Detail-Rückweg leiten ihre Schlüssel alle aus ihr ab. Die Suite läuft die
/// App-Grenze ab, an der die fünf Befunde entstanden sind. Seit B-902 PR 4a gegen TMDB.
@MainActor
@Suite struct ArtworkIdentityHostedTests {
    /// Speicher, Roh-Cache und Netzprotokoll eines Tests.
    private struct Aufbau {
        let speicher: RailArtworkStore
        let anreicherung: TMDBTitleStore
        let netz: TMDBHostedFake
    }

    private func aufbau(_ netz: TMDBHostedFake) throws -> Aufbau {
        let behaelter = try ModelContainerFactory.makeInMemoryContainer()
        let anreicherung = TMDBTitleStore.make(modelContainer: behaelter)
        let speicher = RailArtworkStore(
            loader: netz.makeLoader(container: behaelter, store: anreicherung),
            policy: { EnrichmentPolicy(enrichmentEnabled: true) }
        )
        return Aufbau(speicher: speicher, anreicherung: anreicherung, netz: netz)
    }

    private func kanal(_ name: String, id: Int?) -> CachedChannel {
        CachedChannel(
            streamID: "\(name)-\(id ?? 0)", name: name, kind: .vod, sourceID: UUID(),
            providerTMDBID: id
        )
    }

    /// Eine Zeile, wie ein Detail-Besuch sie hinterlässt: Poster, Namen und die Kennung des Anbieters.
    private func zeile(_ tmdbID: Int, poster: String) -> TMDBTitleDetails {
        TMDBTitleDetails(
            tmdbID: tmdbID, mediaType: .movie, posterURL: "https://image.tmdb.org/t/p/w500/\(poster)",
            matchedTitle: "Titel \(tmdbID)", hasFullDetails: true,
            artworkLanguage: MetadataContentLanguage.current.rawValue
        )
    }

    /// Der Rückwärts-Index der Startseite (`displayKey(for:)`) und der Rückruf des
    /// Ladens (`resolvedPosterKey`) müssen denselben Wert tragen — sonst findet
    /// `applyResolvedPoster` die Karte nicht. Mit Kennung stimmten sie vorher nicht überein.
    @Test func indexKeyAndResolvedKeyAreTheSameValue() async throws {
        let bed = try aufbau(TMDBHostedFake(.init(603, "The Matrix", file: "matrix.jpg")))
        let karte = kanal("DE - The Matrix", id: 603)
        let indexSchluessel = try #require(bed.speicher.displayKey(for: karte))
        let auftrag = try #require(bed.speicher.posterIdentity(for: karte))

        let gemeldet = await bed.speicher.resolvedPosterKey(anyOf: [auftrag])

        #expect(gemeldet == indexSchluessel)
        #expect(bed.speicher.posterURL(forKey: indexSchluessel)?.contains("matrix.jpg") == true)
    }

    /// Das Szenenbild liegt unter dem Schlüssel, den die Bühne abfragt.
    @Test func backdropKeyFindsTheLoadedBackdrop() async throws {
        let bed = try aufbau(TMDBHostedFake(.init(603, "The Matrix", file: "bg.jpg")))
        let karte = kanal("DE - The Matrix", id: 603)
        let schluessel = try #require(bed.speicher.backdropDisplayKey(for: karte))

        await bed.speicher.loadBackdropIfNeeded(for: karte)

        #expect(bed.speicher.backdropURL(forKey: schluessel)?.contains("bg.jpg") == true)
        #expect(bed.speicher.backdropURL(for: karte) == bed.speicher.backdropURL(forKey: schluessel))
    }

    /// Ein Detail-Besuch erreicht auch eine Karte MIT Anbieter-Kennung. Vorher schrieb
    /// der Rückweg nur unter dem Namen, und die sichtbare Karte las weiter unter Name plus Kennung.
    @Test func aDetailVisitRefreshesACardWithAnID() async throws {
        let bed = try aufbau(TMDBHostedFake())
        let karte = kanal("DE - The Matrix", id: 603)
        let zweite = kanal("DE - Zwei", id: 604)
        for (id, katalogname) in [(603, karte.name), (604, zweite.name)] {
            // Ein Detail-Besuch hinterlässt die Zeile samt Namen (`TMDBLookup` legt den
            // Suchschlüssel mit ab) — Name und Kennung (= TMDB-Nummer) finden sie.
            try await bed.anreicherung.store(
                zeile(id, poster: "\(id).jpg"),
                searchKey: try #require(EnrichmentIdentity(title: katalogname, mediaType: .movie)).searchKey
            )
        }
        #expect(bed.speicher.posterURL(for: karte) == nil, "Vorbedingung: noch nichts im Speicher.")

        // Der Helfer der Detailseiten (einziger Rückweg seit B-902 PR 5c) lädt Name und Name plus Kennung nach.
        await bed.speicher.reloadFromEnrichment(
            title: karte.name, mediaType: .movie, listTMDBID: 603, detailTMDBID: 603
        )
        await bed.speicher.reloadFromEnrichment(
            title: zweite.name, mediaType: .movie, listTMDBID: 604, detailTMDBID: 604
        )

        #expect(bed.speicher.posterURL(for: karte)?.contains("603.jpg") == true)
        #expect(bed.speicher.posterURL(for: zweite)?.contains("604.jpg") == true)
        #expect(bed.netz.paths.isEmpty, "Alles kam aus dem Bestand, nichts aus dem Netz.")
    }

    /// Die Kennung der Katalogliste (424) weicht von der des
    /// Detail-Panels (603) ab. Der Rückweg muss die Identität der KACHEL erreichen — also die
    /// Listen-Kennung — und darf ihr nicht die Detailzeile eines anderen Titels unterschieben.
    @Test func aDetailVisitReachesTheListCardEvenIfTheDetailIDDiffers() async throws {
        let bed = try aufbau(TMDBHostedFake())
        let karte = kanal("DE - Abweichler", id: 424)
        for id in [424, 603] {
            try await bed.anreicherung.store(zeile(id, poster: "\(id).jpg"))
        }
        #expect(bed.speicher.posterURL(for: karte) == nil, "Vorbedingung: noch nichts im Speicher.")

        await bed.speicher.reloadFromEnrichment(
            title: karte.name, mediaType: .movie, listTMDBID: 424, detailTMDBID: 603
        )

        #expect(bed.speicher.posterURL(for: karte)?.contains("424.jpg") == true)
        // Beide Kennungen liegen im Bestand, der rohe Name nicht — trotzdem keine
        // Namenssuche. Nur die Identität der Kachel darf ins Netz, und die war ein Cache-Treffer.
        #expect(bed.netz.paths.isEmpty)
    }

    /// Gegenstück (geändert in B-902 PR 5c): Fehlt die Zeile der Listen-Kennung, holt der Rückweg sie
    /// **nicht** nach — er ist cache-only. Sonst überschritte ein Detailbesuch sein Anfragebudget (Listen-Kennung
    /// ≠ Panel-Kennung). Die Kachel löst ihre Identität über ihren normalen Ladeweg auf.
    @Test func aDetailVisitNeverAsksTheNetworkForTheListID() async throws {
        let bed = try aufbau(TMDBHostedFake(.init(424, "Abweichler", file: "liste.jpg")))
        let karte = kanal("DE - Abweichler", id: 424)

        await bed.speicher.reloadFromEnrichment(
            title: karte.name, mediaType: .movie, listTMDBID: 424, detailTMDBID: 603
        )

        #expect(bed.speicher.posterURL(for: karte) == nil)
        #expect(bed.netz.paths.isEmpty, "Kein Netz aus dem Detail-Rückweg.")
    }

    @Test func namesakesKeepSeparatePosters() async throws {
        let bed = try aufbau(TMDBHostedFake(
            .init(1, "Der Zwilling", file: "alt.jpg"),
            .init(2, "Der Zwilling", file: "neu.jpg")
        ))
        let erster = kanal("Der Zwilling", id: 1)
        let zweiter = kanal("Der Zwilling", id: 2)

        await bed.speicher.loadIfNeeded(for: erster)
        await bed.speicher.loadIfNeeded(for: zweiter)

        #expect(bed.speicher.posterURL(for: erster)?.contains("alt.jpg") == true)
        #expect(bed.speicher.posterURL(for: zweiter)?.contains("neu.jpg") == true)
    }

    /// An der App-Grenze: Nach einer unbekannten Kennung und erfolgreicher Titelsuche hat
    /// die Karte ihr Poster — und TMDB wird für die Kennung nur ein einziges Mal gefragt.
    @Test func aRejectedIDGetsPosterAndOneRequestOnly() async throws {
        let bed = try aufbau(TMDBHostedFake(.init(999, "Ganz anderer Name", file: "search.jpg", year: 2001)))
        let karte = kanal("Ganz anderer Name", id: 424_242)

        await bed.speicher.loadIfNeeded(for: karte)
        await bed.speicher.loadIfNeeded(for: karte)

        #expect(bed.speicher.posterURL(for: karte)?.contains("search.jpg") == true)
        #expect(bed.netz.paths == ["/3/movie/424242", "/3/search/movie"])
    }
}
