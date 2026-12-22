import Foundation
import IPTVModels

/// **Die volle Betriebsart der Sterne, einmal abgeleitet** (B-908 G1b, Plan §30.r.2.1; ersetzt den losen Parameter `includeGone`):
/// das Lese-Tor samt Nutzerschalter (`mode`) und das Schreib-Tor mit Generation (`writeGate`). Eine Fläche liest beides **einmal je
/// Lauf**; die Gruppenlesung leitet daraus `bundles` und `titleWide` an genau einer Stelle ab.
public struct TitleStarMode: Sendable, Equatable {
    /// Lese-Tor und Nutzerschalter (`TitleListMode.isGrouping`).
    public let mode: TitleListMode
    /// Schreib-Tor: `isOpen` **und** `generation` (Debug-Öffner), aus derselben Lesung.
    public let writeGate: TitleGroupingReleaseGate.Snapshot
    /// Nur für die Hülle `favoriteTitleListing` (bis die Flächen die Gruppenlesung direkt rufen): ihr Parameter `includeGone` ersetzt
    /// das Schreib-Tor. Ein Schreib-Tor-Snapshot lässt sich außerhalb des Moduls `IPTVModels` nicht bauen.
    let titleWideOverride: Bool?

    public init(mode: TitleListMode, writeGate: TitleGroupingReleaseGate.Snapshot) {
        self.init(mode: mode, writeGate: writeGate, titleWideOverride: nil)
    }

    init(mode: TitleListMode, writeGate: TitleGroupingReleaseGate.Snapshot, titleWideOverride: Bool?) {
        self.mode = mode
        self.writeGate = writeGate
        self.titleWideOverride = titleWideOverride
    }

    /// Ob die Liste je Titel bündelt (Lese-Tor und Schalter).
    public var bundles: Bool { mode.isGrouping }
    /// Ob auch entfernte Fassungen zählen: gebündelt **und** Schreib-Tor offen. Die einzige Ableitung.
    public var titleWide: Bool { mode.isGrouping && (titleWideOverride ?? writeGate.isOpen) }

    /// Ohne Betriebsart: nichts wird gebündelt, nichts gelesen außer den Basislesern.
    public static func base(_ gate: TitleGroupingReleaseGate.Snapshot) -> TitleStarMode {
        TitleStarMode(mode: TitleListMode(isGrouping: false, gate: .init(isOpen: false, generation: 0)), writeGate: gate)
    }
}

/// Der Stand der **einen** Klammer einer (Quelle, Art): Generation und die in ihr gelesene Menge ausgeblendeter Kategorien. Die App
/// vergleicht die Marke mit einer frischen Lesung.
public struct TitleFavoriteStand: Sendable, Equatable {
    public let sourceID: UUID
    public let kind: ChannelKind
    public let generation: UUID?
    public let hiddenMark: Set<HiddenGroupKey>
}

/// Was die Fläche braucht (Plan §30.r.2.1, P2-12). Die Rechnung (Mitgliedschaft, Datum, Plätze) ist für alle gleich; nur die Ausgabe
/// unterscheidet sich.
public enum TitleFavoriteGroupDemand: Sendable, Equatable {
    /// Zähler: die Einträge; keine Schnappschüsse.
    case count
    /// Raster: `(Kennung, Form)` der Favoriten-Titel und die Kennungen der geladenen Karten; keine Schnappschüsse.
    case titles
    /// Tab: alle Schnappschüsse (`nil`); Startseite: Schnappschüsse der Vertreter nur für die ersten `limit` Plätze der Liste.
    case cards(limit: Int?)
}

extension TitleListAnchors {
    /// Die geladenen Karten eines Rasters, deren Kennung die Lesung mitliefern soll (nur Typen, keine Regel).
    public struct CardRequest: Sendable, Equatable {
        public let streams: [Row]
        public let directories: [SeriesDirectoryRef]

        public init(streams: [Row], directories: [SeriesDirectoryRef]) {
            self.streams = streams
            self.directories = directories
        }
    }

    /// Die Kennungen der Karten aus `CardRequest`, aus derselben Klammer wie die Favoriten.
    public struct CardIdentities: Sendable, Equatable {
        public let byStream: [String: TitleListIdentity]
        public let byDirectory: [SeriesDirectoryRef: TitleListIdentity]
    }
}

public struct TitleFavoriteGroupRequest: Sendable {
    public let sourceID: UUID
    public let kind: ChannelKind
    public let locks: ContentLockSnapshot
    public let star: TitleStarMode
    public let demand: TitleFavoriteGroupDemand
    /// Nur Raster: Stream-Zeilen und Verzeichnis-Refs der geladenen Karten.
    public var cards: TitleListAnchors.CardRequest?

    public init(
        sourceID: UUID, kind: ChannelKind, locks: ContentLockSnapshot, star: TitleStarMode,
        demand: TitleFavoriteGroupDemand, cards: TitleListAnchors.CardRequest? = nil
    ) {
        self.sourceID = sourceID
        self.kind = kind
        self.locks = locks
        self.star = star
        self.demand = demand
        self.cards = cards
    }
}

/// Identität einer Raster-Karte je Form (Stream: Film, Xtream-Serie; Verzeichnis: M3U-Serie). Eine Karte leuchtet nie über Mitglieder der
/// anderen Form, weil ihr Deck nur die der eigenen Form enthält.
public struct GridFormIdentity: Hashable, Sendable {
    public let identity: TitleListIdentity
    public let form: TitleFavoriteListing.EntryForm

    public init(identity: TitleListIdentity, form: TitleFavoriteListing.EntryForm) {
        self.identity = identity
        self.form = form
    }
}

/// **Das Ergebnis der einen Gruppenlesung** (B-908 G1b, Plan §30.r.2.1): Einträge, Stand und, wo verlangt, Identitäten, Titelmarken und
/// Vertreterzeilen — alles aus **einer** Klammer. Ein reiner Wert (`Sendable`), also über die Aktorgrenze reichbar.
public struct TitleFavoriteGroupReading: Sendable, Equatable {
    /// **Der Zustand der entfernten Fassungen**, eindeutig (Plan §30.r.2.2 Regeln 3 und 7):
    /// - `stand == nil` (ungebündelt): Ein Stempel einer fachlich beteiligten Favoritenform ist nicht aktuell oder wich während der Lesung ab,
    ///   oder die Verzeichnis-Heilung ist bei entfernten Fassungen offen (auch wenn sie erst während des Beweises aufging). Dann ist `gone`
    ///   immer `.notRead`; es gibt keine Identitäten, keine Titelmarken, keinen Gone-Anteil.
    /// - `stand != nil` (gebündelt): `gone` ist `.notRead` (Wächter), `.included` oder `.failed(…)` (Gruppenfehler: Lesefehler oder Budget
    ///   **im Gone-Teil**; die Identitäten der eigenen Favoriten bleiben).
    public enum Gone: Sendable, Equatable {
        /// Wächter: ohne `titleWide`, unter greifender Sperre, ungebündelt (auch bei abweichendem Stempel). Es wurde nichts gelesen.
        case notRead
        /// Beide Formen vollständig gelesen und gefaltet.
        case included
        /// **Gruppenfehler** (E46): Es zählt nur der eigene Stand; `removed` ist leer, die Ausgabe gleicht der Lesung ohne Schreib-Tor.
        case failed(FailReason)
    }

    public enum FailReason: Sendable, Equatable {
        /// Ein Lesefehler im Gone-Teil einer der beiden Formen.
        case read
        /// Das Budget (`TitleGoneBudget`) war verbraucht oder der Einzelweg überlaufen.
        case budget
    }

    public let star: TitleStarMode
    /// `nil` = ungebündelt: dann nie Identitäten, nie Gone, nie Titelmarken.
    public let stand: TitleFavoriteStand?
    /// Die Einträge; Schnappschüsse nur bei `.cards`.
    public let listing: TitleFavoriteListing.Reading
    /// Je gezeigter Favoritenzeile die Identität (Startseite).
    public let rowIdentities: [UUID: TitleListIdentity]
    /// Je Kennung „nur entfernt“ die Vertreterzeile (Stream-Form); nur bei `.cards`, bei `limit` nur für Plätze darunter.
    public let representatives: [String: CatalogRowKey]
    /// Nur bei `.titles`: die Favoriten-Titel je Form.
    public let titles: Set<GridFormIdentity>
    /// Nur bei `.titles` mit `request.cards`.
    public let cardIdentities: TitleListAnchors.CardIdentities?
    public let gone: Gone

    /// Die Zahl der Einträge (Zähler). Ungebündelt ist jede Zeile ein Eintrag (`TitleFavoriteListing.Reading.unbundled`).
    public var count: Int { listing.entries.count }
}
