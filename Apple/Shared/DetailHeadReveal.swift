import IPTVDesignSystem
import IPTVMetadata
import SwiftUI

/// **Was eine Detailseite an Text und Wertungen zeigt** (Film, Xtream- und M3U-Serie; B-972) — die Werte der einen
/// Auswertung (`MetadataPriority.Fields`) plus die fertige Wertungsreihe, als **ein** vergleichbarer Wert, den
/// `DetailHeadReveal` festhalten kann.
struct DetailHeadContent: Equatable {
    /// Der Anzeigetitel, noch mit Sprachpräfix und Marken (die Köpfe bereinigen ihn über `DetailHeroTitle`).
    var title: String
    var meta = DetailMetaRow.Content()
    var ratings: [DetailRating] = []
    /// Dieselbe Reihe ohne Fremdwertungen (TMDB beziehungsweise Anbieter): was bleibt, wenn diese nicht mehr gelten.
    var baseRatings: [DetailRating] = []
    /// Die Grundwertung als Text (Info-Blatt des Apple TV).
    var ratingText: String?
    var plot: String?
    var cast: [CastMember] = []
    var director: String?
    var writers: [String] = []

    /// Der neue Stand nach der Frist eines erneuten Öffnens: Was er noch nicht kennt, bleibt vom alten desselben Werks stehen —
    /// **außer den Wertungen.** Sie stammen nur aus dem jetzigen Öffnen; eine Reihe des alten Schlüssels kehrte sonst zurück.
    func keepingDetails(of old: DetailHeadContent) -> DetailHeadContent {
        var renewed = filled(from: old)
        renewed.ratings = ratings
        renewed.baseRatings = baseRatings
        return renewed
    }

    /// Steht unter dem Filmkopf etwas (Beschreibung, Besetzung, Stab)?
    var hasDetailsBelow: Bool { plot?.isEmpty == false || !cast.isEmpty || director?.isEmpty == false || !writers.isEmpty }

    /// Titel ohne Sprachpräfix, Qualitäts- und Herkunftsmarken (B-841).
    var heroTitle: String { DetailHeroTitle.display(title) }

    /// **Nur Leeres füllen:** Was hier schon steht, bleibt; was fehlt, kommt aus `live`.
    func filled(from live: DetailHeadContent) -> DetailHeadContent {
        DetailHeadContent(
            title: title,
            meta: DetailMetaRow.Content(
                year: meta.year ?? live.meta.year, runtimeMinutes: meta.runtimeMinutes ?? live.meta.runtimeMinutes,
                ageRating: meta.ageRating ?? live.meta.ageRating, genre: meta.genre ?? live.meta.genre
            ),
            // Die Reihe erscheint einmal vollständig: Steht schon eine Kapsel da, kommt keine hinzu.
            ratings: ratings.isEmpty ? live.ratings : ratings,
            baseRatings: ratings.isEmpty ? live.baseRatings : baseRatings,
            ratingText: ratingText ?? live.ratingText,
            plot: DisplayArtworkPriority.usable(plot) ?? live.plot,
            cast: cast.isEmpty ? live.cast : cast,
            director: director ?? live.director,
            writers: writers.isEmpty ? live.writers : writers
        )
    }
}

extension DetailHeadContent {
    init(
        title: String, fields: MetadataPriority.Fields, ratingText: String?, writers: [String], external: ExternalRatings?
    ) {
        self.init(
            title: title,
            meta: DetailMetaRow.Content(
                year: fields.year, runtimeMinutes: fields.runtimeMinutes, ageRating: fields.ageRatingText, genre: fields.genre
            ),
            ratings: DetailRatingComposer.ratings(ratingText: ratingText, origin: fields.ratingOrigin, external: external),
            baseRatings: DetailRatingComposer.ratings(ratingText: ratingText, origin: fields.ratingOrigin, external: nil),
            ratingText: ratingText, plot: fields.plot, cast: fields.cast, director: fields.director, writers: writers
        )
    }
}

/// Szenenbild und Plakat des Kopfes — **ein** Paar: Steht eines von beiden, ist die Fläche belegt. Ein später
/// eintreffendes Szenenbild würde im Szenenbild-Aufbau ein schon gezeigtes Plakat ersetzen.
struct DetailHeadImages: Equatable {
    var sceneURL: String?
    var posterURL: String?

    var isEmpty: Bool { sceneURL == nil && posterURL == nil }
}

/// **Wann der Kopf einer Detailseite erscheint und was danach noch dazukommen darf** (B-972, Nutzerentscheid
/// 2026-12-19): Er erscheint **einmal vollständig**, sobald TMDB und — bei bestehender Verbindung — MDBList geantwortet
/// haben, spätestens `deadline` nach dem Öffnen. Danach füllen spätere Werte nur noch **leere** Stellen.
///
/// Der Zustand hält nur fest, was der Screen nicht ableiten kann: welcher Ladelauf läuft, ob die Frist um ist und was
/// schon gezeigt wurde. Alles Übrige steht in `Input`, und `frame(for:)` ist eine reine Auswertung — auch die Zeichnung,
/// in der ein Wert eintrifft, zeigt schon das Ergebnis; `adopt` schreibt es nur fest.
///
/// **Lagen:**
/// - *gehalten:* Nichts ist festgehalten und weder die Antworten noch die Frist sind da. Nur der Titel ist (unsichtbar)
///   bekannt, jede Zeile hält ihren Platz.
/// - *gezeigt:* Der festgehaltene Stand, ergänzt um Leeres.
/// - *erneut geöffnet* (Neuversuch, Netzrückkehr, Schlüssel- oder Sprachwechsel am selben Titel): Der alte Stand wird in
///   einem Zug ersetzt, sobald die neuen Antworten vollständig sind, spätestens mit der neuen Frist. Ist das Werk dann noch
///   nicht wieder zugeordnet, gibt es keinen neuen Stand zu zeigen: Der alte bleibt, bis es zugeordnet oder der Lauf
///   entschieden ist — statt einer vollständigen Seite stünde sonst nur der Katalogtitel da.
///
/// **Einzige Ausnahme vom Festhalten:** Wechselt das zugeordnete Werk oder wird es verworfen, gilt sofort der aktuelle
/// Stand. Angaben und Zahlen eines anderen Werks bleiben nie stehen.
struct DetailHeadReveal: Equatable {
    /// Spätestens so lange nach dem Öffnen steht der Kopf.
    static let deadline: Duration = .milliseconds(600)

    /// Ein Öffnen: Titel, Auslöser des Ladelaufs und Generation des MDBList-Schlüssels.
    struct Opening: Hashable {
        let owner: String
        let loadKey: String
        let ratingsKeyGeneration: Int
    }

    /// Ein Ladelauf; der Screen reicht ihn an `finish` zurück.
    struct Run: Equatable { fileprivate let id: Int }

    /// Das zugeordnete Werk, gleich welcher Güte.
    struct Work: Equatable {
        let tmdbID: Int
        let mediaType: TitleMediaType

        init?(_ match: TMDBMatch?) {
            guard let match else { return nil }
            tmdbID = match.details.tmdbID
            mediaType = match.details.mediaType
        }
    }

    /// Der Stand des Screens **von jetzt**.
    struct Input: Equatable {
        let opening: Opening
        let work: Work?
        let content: DetailHeadContent
        let images: DetailHeadImages
        /// Die Bilder sind schon die endgültige Wahl (vertrauenswürdiger, lokal bekannter Treffer mit beiden Bildern):
        /// Sie müssen nicht auf die Antworten warten.
        let hasFinalImages: Bool
        /// Auf eine MDBList-Antwort ist nicht (mehr) zu warten.
        let ratingsReady: Bool
    }

    /// Was der Screen jetzt zeichnet.
    struct Frame: Equatable {
        /// Solange `isHeld` gilt, trägt er nur den Titel; die Köpfe zeichnen ihn unsichtbar.
        var content: DetailHeadContent
        var images: DetailHeadImages
        var isHeld: Bool
        fileprivate var shown: Shown<DetailHeadContent>?
        fileprivate var shownImages: Shown<DetailHeadImages>?
    }

    fileprivate struct Shown<Value: Equatable>: Equatable {
        var opening: Opening
        var work: Work?
        var value: Value
    }

    private var loadKey: String?
    private var runID = 0
    private var isFinished = false
    /// Das Öffnen, dessen Frist um ist.
    private var expired: Opening?
    private var shown: Shown<DetailHeadContent>?
    private var shownImages: Shown<DetailHeadImages>?

    // MARK: - Schreiber

    /// Ein Ladelauf beginnt — **synchron, vor dem ersten `await`**. Derselbe Auslöser (die Seite erscheint nach einem
    /// Tab-Wechsel wieder) behält die abgelaufene Frist: Es ist dasselbe Öffnen.
    mutating func begin(_ newLoadKey: String) -> Run {
        if loadKey != newLoadKey {
            loadKey = newLoadKey
            expired = nil
        }
        isFinished = false
        runID += 1
        return Run(id: runID)
    }

    /// Der Ladelauf ist entschieden (Treffer endgültig, gescheitert oder leer). Ein abgelöster Lauf setzt nichts.
    mutating func finish(_ run: Run) {
        guard run.id == runID else { return }
        isFinished = true
    }

    /// Die Frist ist um. Die Frist eines anderen Öffnens setzt nichts: Sie gilt nur für ihr eigenes (`frame`).
    mutating func passDeadline(of opening: Opening) {
        guard opening.loadKey == loadKey, opening.ratingsKeyGeneration >= expired?.ratingsKeyGeneration ?? .min else { return }
        expired = opening
    }

    /// **Der Stand des Screens, aber nur, wenn er zu diesem Titel gehört.** In einer wiederverwendeten Ansicht (B-608) hält
    /// der Screen bis zum Beginn des neuen Ladelaufs noch den Treffer des vorigen Titels; er darf weder angezeigt noch bei
    /// MDBList abgefragt werden — gleich, in welcher Reihenfolge SwiftUI die Läufe startet. Beginn und Zurücksetzen liegen in
    /// einem synchronen Zug.
    func current<State>(_ state: State?, for key: String) -> State? { key == loadKey ? state : nil }

    /// Hält fest, was `frame` gezeigt hat.
    mutating func adopt(_ frame: Frame) {
        shown = frame.shown
        shownImages = frame.shownImages
    }

    // MARK: - Auswertung

    func frame(for input: Input, isUnavailable: (String) -> Bool = { _ in false }) -> Frame {
        let isCurrent = input.opening.loadKey == loadKey
        let isAnswered = isCurrent && isFinished
        let isFinal = isAnswered && input.ratingsReady
        var moment = Moment(isAnswered: isAnswered, isFinal: isFinal, mayShow: isFinal || (isCurrent && expired == input.opening))

        var text = next(
            after: shown, live: Shown(opening: input.opening, work: input.work, value: input.content), moment: moment,
            renew: { $0.keepingDetails(of: $1) }, fill: { $0.filled(from: $1) }
        )
        // **Die eine Regel für Fremdwertungen eines alten Schlüssels**: Sie überbrücken höchstens bis zur Frist
        // des jetzigen Öffnens — auf welchem Weg der Kopf bis hierher auch gehalten wurde. Alles Übrige bleibt stehen.
        if moment.mayShow, let held = text, held.opening.ratingsKeyGeneration != input.opening.ratingsKeyGeneration {
            text?.value.ratings = held.value.baseRatings
        }
        moment.mayShow = (moment.mayShow || input.hasFinalImages) && !input.images.isEmpty
        var images = next(
            after: shownImages, live: Shown(opening: input.opening, work: input.work, value: input.images), moment: moment,
            renew: { live, _ in live },
            fill: { old, live in
                // Ein totes Bild (B-753) macht seinen Platz frei; sonst bleibt das Paar, wie es steht.
                let kept = DetailHeadImages(
                    sceneURL: old.sceneURL.flatMap { isUnavailable($0) ? nil : $0 },
                    posterURL: old.posterURL.flatMap { isUnavailable($0) ? nil : $0 }
                )
                guard kept != old else { return old }
                return DetailHeadImages(sceneURL: kept.sceneURL ?? live.sceneURL, posterURL: kept.posterURL ?? live.posterURL)
            }
        )
        if images?.value.isEmpty == true { images = nil }
        return Frame(
            content: text?.value ?? DetailHeadContent(title: input.content.title),
            images: images?.value ?? DetailHeadImages(),
            isHeld: text == nil,
            shown: text, shownImages: images
        )
    }

    /// Wie weit das Öffnen ist.
    private struct Moment {
        /// Der Ladelauf ist entschieden.
        let isAnswered: Bool
        /// Dazu steht auch keine Wertung mehr aus.
        let isFinal: Bool
        /// Ein noch leerer Platz darf belegt werden.
        var mayShow: Bool
    }

    /// Die eine Übergangsregel für Text und Bilder.
    private func next<Value: Equatable>(
        after old: Shown<Value>?, live: Shown<Value>, moment: Moment,
        renew: (_ live: Value, _ old: Value) -> Value, fill: (_ old: Value, _ live: Value) -> Value
    ) -> Shown<Value>? {
        // Ein anderer Titel in derselben Ansicht (B-608) sieht nie den Stand des vorigen.
        guard var kept = old, kept.opening.owner == live.opening.owner else { return moment.mayShow ? live : nil }
        // Verworfen ist ein Werk erst mit dem Ergebnis des Laufs: Zu Beginn ist der Stand nur noch nicht gelesen.
        let isOtherWork = kept.work != nil && kept.work != live.work && (live.work != nil || moment.isAnswered)
        if isOtherWork { return live }
        if kept.opening != live.opening {
            if moment.isFinal { return live }
            guard moment.mayShow, live.work != nil || kept.work == nil else { return kept }
            return Shown(opening: live.opening, work: live.work, value: renew(live.value, kept.value))
        }
        kept.value = fill(kept.value, live.value)
        kept.work = kept.work ?? live.work
        return kept
    }
}

extension DetailHeadReveal.Opening {
    init(_ run: DetailRatingsRunID) {
        self.init(owner: run.owner, loadKey: run.loadKey, ratingsKeyGeneration: run.keyGeneration)
    }
}

extension DetailHeadReveal.Input {
    /// Der Stand eines Screens — für Film, Xtream- und M3U-Serie auf dieselbe Weise zusammengesetzt. Die Fremdwertungen
    /// zählen nur zu Treffer und Schlüssel, die der Screen jetzt hält (`DetailRatingsState.ratings(for:)`).
    init(
        run: DetailRatingsRunID, match: TMDBMatch?, ratings: DetailRatingsState, images: DetailHeadImages,
        content: (ExternalRatings?) -> DetailHeadContent
    ) {
        self.init(
            opening: .init(run),
            work: .init(match), content: content(ratings.ratings(for: run)), images: images,
            hasFinalImages: match?.quality == .trusted
                && DisplayArtworkPriority.usable(match?.details.backdropURL) != nil
                && DisplayArtworkPriority.usable(match?.details.posterURL) != nil,
            ratingsReady: ratings.isReady(for: run)
        )
    }
}

extension View {
    /// Verbindet eine Detailseite mit ihrem `DetailHeadReveal`: die Frist des Öffnens und das Festhalten des Gezeigten.
    func detailHeadReveal(
        _ reveal: Binding<DetailHeadReveal>, frame: DetailHeadReveal.Frame, opening: DetailHeadReveal.Opening,
        drawn: DetailDrawnTitle
    ) -> some View {
        // Beim Zeichnen, nicht danach: Ab hier gilt kein Auftrag eines vorigen Titels mehr.
        drawn.note(opening.owner)
        // Die Frist gehört zum ganzen Öffnen, auch zum Schlüsselwechsel ohne neuen Ladelauf: Ein neues Öffnen bricht sie ab und
        // startet seine eigene.
        return task(id: opening) {
            do { try await Task.sleep(for: DetailHeadReveal.deadline) } catch { return }
            reveal.wrappedValue.passDeadline(of: opening)
        }
        .onChange(of: frame, initial: true) { _, shown in reveal.wrappedValue.adopt(shown) }
    }
}
