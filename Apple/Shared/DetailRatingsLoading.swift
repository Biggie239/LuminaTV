import SwiftUI
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels

// **Der eine Helfer für die Fremdwertungen aller drei Detailseiten** (B-909 PR 3, Plan 6 und 17): Film,
// Xtream-Serie und M3U-Serie lesen den MDBList-Speicher, rufen bei Bedarf ab und reichen die Wertungen an die
// Wertungsreihe — mit **einer** Logik und **einer** Instanz des Dienstes (`mdblistService` aus der Umgebung).
//
// Der einzige Netzpfad ist `MDBListService.refreshed`: Der Lauf hängt am Ladelauf des Screens und damit hinter
// dem Jugendschutz-Tor (`ParentalTargetGate`); Plakate, Top Shelf und Downloads rufen nichts auf (Plan 17
// Punkt 13).

/// **Wofür** Wertungen gelesen werden: der für diesen Titel gültige TMDB-Treffer samt Besitzer. Der Besitzer
/// ist die Titelkennung des Screens (`item.id`, Serien-Schlüssel); ein Wert eines anderen Titels zählt als leer.
struct DetailRatingsSubject: Equatable, Sendable {
    let owner: String
    let tmdbID: Int
    let mediaType: TitleMediaType
    let quality: TMDBMatchQuality
    let releaseYear: Int?
    /// Die Schlüssel-Generation (`mdblistKeyGeneration`), unter der der Gegenstand zuletzt bedient wurde. Weicht
    /// sie von der aktuellen ab, braucht es einen eigenen Wertungslauf.
    let keyGeneration: Int

    /// Der Treffer ohne Schlüsselgeneration — Teil der Auslöse-Identität des eigenen Wertungslaufs.
    struct MatchIdentity: Equatable, Sendable {
        let tmdbID: Int
        let mediaType: TitleMediaType
        let quality: TMDBMatchQuality
    }

    var matchIdentity: MatchIdentity { MatchIdentity(tmdbID: tmdbID, mediaType: mediaType, quality: quality) }

    /// Die Identität, unter der ein Treffer Wertungen trägt — `nil`, wo es keine gibt (dieselbe Regel, nach der `DetailRatingsRunID` einen Treffer führt).
    static func identity(of match: TMDBMatch?) -> MatchIdentity? {
        guard let match, match.quality == .trusted, match.details.tmdbID > 0 else { return nil }
        return MatchIdentity(tmdbID: match.details.tmdbID, mediaType: match.details.mediaType, quality: match.quality)
    }

    /// `nil` ohne Treffer, ohne Nummer oder bei schwacher Zuordnung — dann gibt es nichts zu lesen oder abzurufen.
    init?(run: DetailRatingsRunID, releaseYear: Int?) {
        guard let match = run.match else { return nil }
        owner = run.owner
        tmdbID = match.tmdbID
        mediaType = match.mediaType
        quality = match.quality
        keyGeneration = run.keyGeneration
        self.releaseYear = releaseYear
    }
}

/// **Der Zustand eines Screens: Gegenstand und Wertungen, beide mit Besitzer** (B-608, B-702). Gehört der
/// Wert zu einem anderen Titel als dem aktuellen, zählt er als leer — eine wiederverwendete Ansicht zeigt nie
/// die Kapseln des vorigen Titels.
struct DetailRatingsState: Equatable {
    private var subject: DetailRatingsSubject?
    private var ratings: ExternalRatings?
    private var ratingsOwner: String?
    /// Der zuletzt **beantwortete** Wertungslauf (B-972): frisch, gespeichert, unbekannt, gescheitert oder gar nicht
    /// verbunden — gleich, ob es etwas zu zeigen gibt.
    private var settledRun: DetailRatingsRunID?

    static let empty = DetailRatingsState()

    func subject(for owner: String) -> DetailRatingsSubject? {
        subject?.owner == owner ? subject : nil
    }

    func ratings(for owner: String) -> ExternalRatings? {
        ratingsOwner == owner ? ratings : nil
    }

    /// **Die Lesestelle der Screens**: Wertungen nur, wenn sie zu dem Treffer **und** dem Schlüssel gehören,
    /// die der Screen **jetzt** hält. Sein Auftrag ist damit die einzige Wahrheit — gleich, auf welchem Weg (Frühzuordnung,
    /// Panel, Sitzung, Abschluss) der Treffer gesetzt wurde und ob der Nachweis schon nachgezogen ist.
    func ratings(for run: DetailRatingsRunID) -> ExternalRatings? {
        guard let match = run.match, let subject = subject(for: run.owner), subject.matchIdentity == match,
              subject.keyGeneration == run.keyGeneration else { return nil }
        return ratings(for: run.owner)
    }

    /// Ist auf MDBList nicht (mehr) zu warten (B-972)? Ohne vertrauenswürdigen Treffer gibt es nichts abzurufen; sonst
    /// zählt die Antwort genau dieses Laufs oder ein schon gespeicherter Stand unter demselben Schlüssel.
    func isReady(for run: DetailRatingsRunID) -> Bool {
        run.match == nil || settledRun == run || ratings(for: run) != nil
    }

    mutating func settle(_ run: DetailRatingsRunID) { settledRun = run }

    /// Übernimmt den Gegenstand des Titels. **Ändert sich dabei der Treffer oder fällt er weg, verschwinden die
    /// angezeigten Kapseln dieses Titels sofort**: Zahlen eines verworfenen oder anderen Treffers
    /// bleiben nie stehen, bis eine Antwort für den neuen kommt. Dasselbe gilt für einen neuen Schlüssel: Was unter dem alten
    /// kam, ist keine Antwort für ihn; sichtbar überbrückt der festgehaltene Kopf (`DetailHeadReveal`).
    mutating func adopt(_ newSubject: DetailRatingsSubject?, owner: String) {
        let previous = subject(for: owner)
        if let newSubject { subject = newSubject } else if subject?.owner == owner { subject = nil }
        if ratingsOwner == owner, newSubject == nil || newSubject?.matchIdentity != previous?.matchIdentity
            || newSubject?.keyGeneration != previous?.keyGeneration {
            ratings = nil
        }
    }

    mutating func show(_ newRatings: ExternalRatings?, owner: String) {
        ratings = newRatings
        ratingsOwner = owner
    }
}

/// **Der Auslöser des Wertungslaufs** (B-972): Titel, Ladeauslöser, Schlüssel-Generation und der aktuelle Treffer. Ändert
/// sich eines davon — auch ein verworfener Treffer —, endet der laufende Abruf und ein neuer beginnt; der Hauptlauf bleibt
/// davon unberührt. Ohne vertrauenswürdigen Treffer (`match == nil`) ruft der Lauf nichts ab.
struct DetailRatingsRunID: Equatable {
    let owner: String
    let loadKey: String
    let keyGeneration: Int
    let match: DetailRatingsSubject.MatchIdentity?
    /// `false`: nur der gespeicherte Stand, nie das Netz (Offline-Kopf der Xtream-Serie).
    let mayFetch: Bool

    init(owner: String, loadKey: String, keyGeneration: Int, match: TMDBMatch?, mayFetch: Bool = true) {
        self.owner = owner
        self.loadKey = loadKey
        self.keyGeneration = keyGeneration
        self.match = DetailRatingsSubject.identity(of: match)
        self.mayFetch = mayFetch
    }
}

/// Was ein Screen dem Helfer reicht: den Dienst, seinen Zustand und seinen Wertungsauftrag **von jetzt**.
@MainActor
struct DetailRatingsContext {
    let service: MDBListService?
    let state: Binding<DetailRatingsState>
    /// Der zuletzt gezeichnete Titel der Ansicht — dieselbe Instanz für jede ihrer Kopien.
    let drawn: DetailDrawnTitle
    /// Der Titel der Kopie, zu der dieser Kontext gehört.
    let owner: String
    /// Der Auftrag aus dem Zustand von jetzt (Ladeauslöser, Schlüssel-Generation, Treffer), bei jedem Aufruf frisch gelesen.
    let readRun: () -> DetailRatingsRunID

    /// Die eine Wahrheit, gegen die jeder Schritt vor dem Versand und vor jedem Schreiben prüft. `nil`: Die Ansicht zeigt schon
    /// einen anderen Titel.
    var currentRun: DetailRatingsRunID? { drawn.owner == owner ? readRun() : nil }
}

/// **Welchen Titel zeigt die Ansicht?** Ein laufender Task behält die Eingaben der Ansicht seines Beginns —
/// Film, Serie, Quelle. Wird die Ansicht für einen anderen Titel wiederverwendet (B-608), hält er sich deshalb weiter für
/// aktuell, bis SwiftUI ihn abbricht. Diese Instanz liegt im Zustand der Ansicht, also für alle ihre Kopien dieselbe, und
/// wird bei jeder Zeichnung gesetzt: Ab der ersten Zeichnung von B gilt kein Auftrag von A mehr. Bewusst nicht beobachtbar —
/// sie zeichnet nichts neu.
@MainActor
final class DetailDrawnTitle {
    private(set) var owner: String?

    nonisolated init() {}

    func note(_ newOwner: String) { owner = newOwner }
}

@MainActor
enum DetailRatingsLoading {
    // MARK: - Die Schritte der Screens

    /// **Früh, ohne Netz:** Sobald der für den Titel gültige Treffer da ist — frisch zugeordnet oder aus Sitzung
    /// und Speicher wiederhergestellt —, steht der gespeicherte Stand gleich (Plan 17 Punkt 3).
    static func adoptStored(_ context: DetailRatingsContext, releaseYear: Int?) async {
        // Ein abgelöster Lauf (etwa nach einer abgebrochenen lokalen Lesung) beschreibt den Nachweis nicht mehr.
        guard !Task.isCancelled, let run = context.currentRun else { return }
        let subject = DetailRatingsSubject(run: run, releaseYear: releaseYear)
        context.state.wrappedValue.adopt(subject, owner: run.owner)
        guard let subject else { return }
        // Nur in die leere Reihe: Der Wertungslauf liest und fragt daneben und kann schon weiter sein.
        guard let kept = await stored(service: context.service, subject: subject),
              context.state.wrappedValue.ratings(for: run.owner) == nil else { return }
        show(kept, of: run, in: context)
    }

    /// **Synchron, im selben Schritt wie die Zuordnung des Screens**: Der neue Treffer ersetzt den
    /// Nachweis sofort — ein laufender Abruf zum alten Treffer gilt damit nicht mehr, der eigene Wertungslauf startet
    /// über seine Auslöse-Identität neu, und Kapseln eines geänderten oder verworfenen Treffers verschwinden.
    static func rebind(_ context: DetailRatingsContext, releaseYear: Int?) {
        guard !Task.isCancelled, let run = context.currentRun else { return }
        context.state.wrappedValue.adopt(DetailRatingsSubject(run: run, releaseYear: releaseYear), owner: run.owner)
    }

    /// **Der Wertungslauf** (B-972): neben dem Hauptlauf, sobald der Screen den ersten vertrauenswürdigen Treffer hält —
    /// ohne Verweildauer, denn der Titel ist geöffnet. Was er bringt, zeigt der Kopf erst, wenn er ohnehin erscheint
    /// (`DetailHeadReveal`); eine spätere Antwort liegt dann nur im Speicher.
    ///
    /// Gefragt, angezeigt und als beantwortet vermerkt wird nur unter dem Auftrag **von jetzt** (`isCurrent`); ein Abbruch
    /// hinterlässt nichts — der Nachfolger läuft unter seiner eigenen Auslöse-Identität.
    static func load(_ run: DetailRatingsRunID, in context: DetailRatingsContext, releaseYear: Int?) async {
        guard isCurrent(run, in: context), let subject = DetailRatingsSubject(run: run, releaseYear: releaseYear) else { return }
        context.state.wrappedValue.adopt(subject, owner: run.owner)
        if let service = context.service {
            await fetch(context, run: run, service: service, subject: subject)
        } else {
            show(nil, of: run, in: context)
        }
        guard isCurrent(run, in: context) else { return }
        context.state.wrappedValue.settle(run)
    }

    // MARK: - Bausteine

    /// **Besteht eine MDBList-Verbindung (Schlüssel vorhanden)?** Nur dann darf der Offline-Kopf der Xtream-Serie einen
    /// lokalen Treffer übernehmen: Ohne Verbindung sieht der Offline-Kopf aus wie vor PR 3 — ohne
    /// TMDB-Bild, -Metadaten und -Basiswertung. Ein abgelehnter oder gerade nicht lesbarer Schlüssel zählt als
    /// vorhanden (der gespeicherte Stand gilt).
    static func hasConnection(_ service: MDBListService?) async -> Bool {
        guard let service else { return false }
        if case .notConnected = await service.status() { return false }
        return true
    }

    /// Der gespeicherte Stand — ohne Netz, sofort. `nil`, wenn nicht verbunden, nichts gespeichert ist oder die
    /// Zuordnung schwach ist.
    static func stored(service: MDBListService?, subject: DetailRatingsSubject?) async -> ExternalRatings? {
        guard let service, let subject else { return nil }
        return await service.stored(tmdbID: subject.tmdbID, mediaType: subject.mediaType, quality: subject.quality)
    }

    /// Gespeicherter Stand zuerst, dann bei Bedarf der Abruf. Ist der Dienst nicht verbunden, gibt es keinen Abruf, und
    /// alte Wertungen verschwinden.
    private static func fetch(
        _ context: DetailRatingsContext, run: DetailRatingsRunID, service: MDBListService, subject: DetailRatingsSubject
    ) async {
        if let kept = await stored(service: service, subject: subject) { show(kept, of: run, in: context) }
        guard run.mayFetch, await allowsFetch(service: service, subject: subject, run: run, context: context),
              isCurrent(run, in: context) else { return }
        do {
            let fresh = try await service.refreshed(
                tmdbID: subject.tmdbID, mediaType: subject.mediaType, releaseYear: subject.releaseYear,
                quality: subject.quality, dwell: 0
            )
            show(fresh, of: run, in: context)
        } catch {
            // Nur `CancellationError`: nichts anzeigen.
        }
    }

    /// Soll abgerufen werden? Nicht verbunden: alte Wertungen verschwinden. Abgelehnter Schlüssel oder nicht
    /// lesbarer Schlüsselbund: kein Abruf, der gespeicherte Stand gilt.
    private static func allowsFetch(
        service: MDBListService, subject: DetailRatingsSubject, run: DetailRatingsRunID, context: DetailRatingsContext
    ) async -> Bool {
        switch await service.status() {
        case .connected:
            return true
        case .notConnected:
            show(nil, of: run, in: context)
        case .unavailable, .rejected:
            show(await stored(service: service, subject: subject), of: run, in: context)
        }
        return false
    }

    /// **Die eine Schreibstelle für Wertungen:** Nur der Auftrag von jetzt setzt einen Wert.
    private static func show(_ ratings: ExternalRatings?, of run: DetailRatingsRunID, in context: DetailRatingsContext) {
        guard isCurrent(run, in: context) else { return }
        context.state.wrappedValue.show(ratings, owner: run.owner)
    }

    /// Ist dieser Auftrag noch der des Screens? Anderer Titel, Neuversuch, Schlüsselwechsel, anderer oder verworfener
    /// Treffer und Abbruch entwerten ihn — auch bevor SwiftUI den Lauf ersetzt hat.
    private static func isCurrent(_ run: DetailRatingsRunID, in context: DetailRatingsContext) -> Bool {
        !Task.isCancelled && context.currentRun == run
    }
}

extension DetailRatingComposer {
    /// Die Kapselliste der Detailköpfe aus dem Anzeigewert (heutige Wertung samt Herkunft) und den Fremdwerten.
    static func chips(
        ratingText: String?, origin: TMDBCardRules.RatingOrigin?, external: ExternalRatings?
    ) -> [RatingChip] {
        chips(base: ratingText.flatMap { $0.isEmpty ? nil : Base(value: $0, origin: origin) }, external: external)
    }
}

extension DetailRatingComposer {
    /// Die Kapseln als `DetailRating` — die Liste der Wertungsreihe auf **allen** Plattformen (iPhone, iPad und
    /// Apple TV; B-909 PR 5). Eine Stelle für die Abbildung, damit die Plattformen nicht auseinanderlaufen.
    static func ratings(
        ratingText: String?, origin: TMDBCardRules.RatingOrigin?, external: ExternalRatings?
    ) -> [DetailRating] {
        chips(ratingText: ratingText, origin: origin, external: external).map(DetailRating.init)
    }
}

extension DetailRating {
    /// Die Kapsel der Wertungsreihe — für iPhone, iPad und Apple TV dieselbe Abbildung (B-909 PR 5).
    init(_ chip: RatingChip) {
        self.init(id: chip.id, value: chip.value, source: chip.source, logo: chip.logo, spoken: chip.spoken)
    }
}
