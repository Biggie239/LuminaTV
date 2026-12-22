import Foundation
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels
import IPTVSync
import Observation
import SwiftUI

/// Was eine Karte zeigt: Plakatadresse und Wertung als fertige Anzeigewerte (B-972). `nil` heißt: Die Stelle ist leer
/// und darf sich füllen.
struct CardFace: Equatable {
    var poster: String?
    var rating: String?
    /// Wie oft ein gezeigtes Bild nichts geliefert hat. Ein weiterer Ausfall stößt den Nachschlag erneut an.
    var imageFailures = 0
}

/// **Was ein Raster einmal zeigt, bleibt während des Besuchs stehen** (B-972, Nutzerentscheid E2, 2026-12-19).
///
/// Beim ersten Besuch einer Kategorie kennt die App zu den meisten Titeln nur Plakat und Wertung des Anbieters. Der
/// TMDB-Treffer kommt einen Augenblick später; früher tauschte er beides sichtbar aus, oft gegen dasselbe Motiv. Jetzt
/// gilt: Vor dem Anzeigen einer Seite liest das Raster den **lokalen** TMDB-Bestand und hält für jede Karte fest, was
/// sie zeigt. Ein späterer Treffer füllt nur leere Stellen; den Rest sieht man beim nächsten Öffnen.
///
/// **Die Karte zeichnet nur diesen Wert**, auch einen Ersatz; am geteilten Speicher vorbei kann also kein anderer
/// Aufrufer ein gezeigtes Bild austauschen. Geschrieben wird an drei Stellen: `hold` legt an, `settle` füllt Leeres,
/// `replacePoster` tauscht ein totes Bild. Die letzten beiden ändern nur Karten, die `hold` angelegt hat.
///
/// Gehört dem Bildschirm (`@State`) und endet mit ihm. Gebunden an die Karte (Katalogeintrag), nicht an den Titel:
/// Zwei Fassungen desselben Films dürfen verschiedene Anbieterbilder zeigen. Die Größe folgt den geladenen Zeilen.
@MainActor @Observable
final class CardFaceHolds {
    private var faces: [String: CardFace] = [:]
    /// Zählt die Ladeläufe des Rasters. Ein Nachschlag aus einem früheren Lauf schreibt nichts mehr.
    private(set) var run = 0

    subscript(id: String) -> CardFace? { faces[id] }

    /// Ein neuer Ladelauf (Öffnen, Sortierung, Import) beginnt mit frischen Karten.
    func reset() {
        run += 1
        faces = [:]
    }

    /// Karten, die es nicht mehr gibt, geben ihren Wert frei.
    func forget(allExcept ids: Set<String>) {
        guard faces.keys.contains(where: { !ids.contains($0) }) else { return }
        faces = faces.filter { ids.contains($0.key) }
    }

    /// Hält neue Karten fest. Was schon steht, bleibt: Eine Seite kann nach einem Sprung erneut geladen werden.
    private func hold(_ new: [(id: String, face: CardFace)]) {
        faces.merge(new.map { ($0.id, $0.face) }) { kept, _ in kept }
    }

    /// Der Nachschlag einer Karte ist zu Ende: leere Stellen füllen, Vorhandenes nie ersetzen.
    private func settle(id: String, startedIn startRun: Int, with found: CardFace) {
        guard startRun == run, !Task.isCancelled, let current = faces[id] else { return }
        var settled = current
        settled.poster = current.poster ?? found.poster
        settled.rating = current.rating ?? found.rating
        if current != settled { faces[id] = settled }
    }

    /// Das gezeigte Bild liefert nichts (B-753): Der Ersatz wird gezeigt und steht dann ebenso fest. Eine Meldung zu
    /// einem Bild, das die Karte nicht mehr zeigt, ändert nichts.
    private func replacePoster(_ dead: String, id: String, with replacement: String?) {
        guard faces[id]?.poster == dead, replacement != dead else { return }
        faces[id]?.poster = replacement
        faces[id]?.imageFailures += 1
    }
}

// MARK: - Was eine Karte zeigen kann

/// Die Auskunft einer Karte für `CardFaceHolds`: wer sie ist, unter welcher Identität TMDB sie kennt und was sie mit
/// dem jetzigen Bestand zeigen würde.
@MainActor
struct CardSubject {
    let id: String
    let identity: EnrichmentIdentity?
    /// Der Anzeigewert aus dem Speicher, ohne Netz.
    let face: (RailArtworkStore) -> CardFace
    /// Ein Platzhalterbild, das erst nach einem Nachschlag ohne Treffer gezeigt wird.
    var placeholderPoster: String?

    /// Film- und Xtream-Serienkarten. `id` ist die Kennung der Karte auf ihrem Bildschirm.
    static func channel<Channel: CatalogDisplayable>(_ channel: Channel, id: String) -> CardSubject {
        CardSubject(id: id, identity: EnrichmentIdentity(channel: channel), face: { store in
            CardFace(
                poster: store.posterURL(for: channel) ?? store.effectiveProviderPosterURL(for: channel),
                rating: store.ratingText(for: channel)
            )
        })
    }

    /// Karten des M3U-Serienverzeichnisses. Deren `logoURL` ist das Bild der ersten Folge und kein Plakat
    /// (`CachedSeries.logoURL`). Die Karte bleibt deshalb leer, bis der Nachschlag zu Ende ist, und zeigt dann das
    /// Serienplakat oder, ohne Treffer, das Folgenbild. Vorher stand kurz das Folgenbild da und wurde ersetzt.
    static func series(_ series: CachedSeriesSnapshot, id: String) -> CardSubject {
        let title = series.displayTitle
        return CardSubject(
            id: id, identity: EnrichmentIdentity(title: title, mediaType: .tv),
            face: { CardFace(poster: $0.posterURL(seriesTitle: title), rating: $0.ratingText(seriesTitle: title)) },
            placeholderPoster: series.logoURL
        )
    }
}

@MainActor
protocol CardFaceDescribing {
    var cardSubject: CardSubject { get }
}

extension CachedChannelSnapshot: CardFaceDescribing {
    var cardSubject: CardSubject { .channel(self, id: id) }
}

extension CachedSeriesSnapshot: CardFaceDescribing {
    var cardSubject: CardSubject { .series(self, id: id) }
}

// MARK: - Ablauf je Karte

extension CardFaceHolds {
    /// Hält Plakat und Wertung neuer Karten fest, **bevor** sie erscheinen. Liest nur den lokalen Bestand. `isCurrent`
    /// fragt nach dem Lesen, ob die Karten noch gebraucht werden.
    func hold(_ cards: [some CardFaceDescribing], store: RailArtworkStore, isCurrent: () -> Bool) async {
        let subjects = cards.map(\.cardSubject).filter { self[$0.id] == nil }
        guard !subjects.isEmpty else { return }
        await store.hydrateFromCache(subjects.compactMap(\.identity))
        guard isCurrent() else { return }
        hold(subjects.map { ($0.id, $0.face(store)) })
    }

    /// Der Nachschlag einer sichtbaren Karte. Ein Treffer kommt in den Speicher und füllt hier nur leere Stellen.
    /// `isCurrent` steht unmittelbar vor dem Schreiben: Wechselt auf einer Fläche die Liste, ohne dass ein neuer Lauf
    /// beginnt (Suche), gehört die Antwort nur so zu den gezeigten Karten.
    func load(_ card: some CardFaceDescribing, store: RailArtworkStore, isCurrent: () -> Bool = { true }) async {
        let startRun = run
        let subject = card.cardSubject
        if let identity = subject.identity { await store.loadIfNeeded(identity, providerPosterURL: nil) }
        var found = subject.face(store)
        found.poster = found.poster ?? store.effectiveProviderPosterURL(subject.placeholderPoster)
        guard isCurrent() else { return }
        settle(id: subject.id, startedIn: startRun, with: found)
    }

    /// Meldet ein totes Kartenbild an den geteilten Speicher und stellt diese Karte auf den Ersatz um.
    ///
    /// Bewusst ohne Vergleich des Ladelaufs: Die Meldung ist eine Aussage über die Adresse, kein Ergebnis eines Laufs.
    /// Eine abgebaute Karte meldet nichts (`CachedPosterImage`). Meldet sich doch eine aus dem vorigen Lauf, steht sie
    /// noch auf dem Schirm und lädt dieselbe Adresse kein zweites Mal; verworfen bliebe ihre Stelle leer.
    func posterFailed(_ url: String, kind: PosterFailureKind, for card: some CardFaceDescribing, store: RailArtworkStore) {
        store.markPosterUnavailable(url, kind: kind)
        let subject = card.cardSubject
        replacePoster(
            url, id: subject.id,
            with: subject.face(store).poster ?? store.effectiveProviderPosterURL(subject.placeholderPoster)
        )
    }

    /// Kennung des Nachschlags einer Karte. Ein neuer Ladelauf beginnt ihn neu, ebenso ein Bild, das für eine leere
    /// Stelle verfügbar wird (Frist eines toten Bildes abgelaufen, B-753): Die Karte übernimmt es dann fest.
    ///
    /// `isHeld`: Auf Flächen, die ihre Karten erst nach dem Erscheinen vormerken (`holdsCardFaces`), beginnt der
    /// Nachschlag erst danach.
    func loadIdentity(for card: some CardFaceDescribing, store: RailArtworkStore?) -> ArtworkLoadIdentity {
        let subject = card.cardSubject
        let held = self[subject.id]
        return ArtworkLoadIdentity(
            store: store.map(ObjectIdentifier.init), run: run, isHeld: held != nil, imageFailures: held?.imageFailures ?? 0,
            posterForEmptySpot: held != nil && held?.poster == nil ? store.flatMap { subject.face($0).poster } : nil
        )
    }

    /// Eine fertig gebaute Karte mit dem festgehaltenen Plakat; vor dem Vormerken ohne Bild.
    func item(_ base: CatalogItem, id: String) -> CatalogItem {
        let poster = self[id]?.poster
        guard poster != base.posterURLString else { return base }
        guard let poster else {
            var copy = base
            copy.posterURLString = nil
            return copy
        }
        return base.withPoster(poster)
    }

    // Der Anbieter-Rückfall der Abbildung bleibt zu: Er steckt schon im festgehaltenen Wert.

    func item(for channel: CachedChannelSnapshot, sourceName: String) -> CatalogItem {
        CatalogItemMapping.catalogItem(
            for: channel, sourceName: sourceName, posterURL: self[channel.id]?.poster, providerPosterIsUnavailable: true
        )
    }

    func item(for series: CachedSeriesSnapshot, sourceName: String) -> CatalogItem {
        CatalogItemMapping.catalogItem(
            series: series, sourceName: sourceName, posterURL: self[series.id]?.poster, providerPosterIsUnavailable: true
        )
    }
}

/// Siehe `CardFaceHolds.loadIdentity(for:store:)`.
struct ArtworkLoadIdentity: Hashable {
    let store: ObjectIdentifier?
    let run: Int
    let isHeld: Bool
    let imageFailures: Int
    let posterForEmptySpot: String?
}

extension View {
    /// Für Flächen, deren Karten als fertige Liste ankommen (Favoriten, Reihen-Übersicht): hält neue Karten fest und
    /// vergisst verschwundene. Eine entfernte und wieder eingefügte Karte beginnt damit frisch.
    func holdsCardFaces(_ cards: [some CardFaceDescribing], in faces: CardFaceHolds, store: RailArtworkStore) -> some View {
        let ids = cards.map(\.cardSubject.id)
        return task(id: ids) {
            await faces.hold(cards, store: store) { !Task.isCancelled }
            guard !Task.isCancelled else { return }
            faces.forget(allExcept: Set(ids))
        }
    }
}
