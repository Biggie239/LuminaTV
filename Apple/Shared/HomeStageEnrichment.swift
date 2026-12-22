import Foundation
import IPTVMetadata
import IPTVModels
import IPTVSync
import SwiftUI

// **Nachladen für die gezeigte Folie der Start-Bühne** (B-974 Teil 2).
//
// Laufzeit, FSK und Fremdwertungen kommen sonst erst mit dem Besuch der Detailseite. Die Bühne holt sie für
// **die Folie, die gerade zu sehen ist**, und im Voraus (B-972, Nutzerentscheid E4 vom 2026-12-19) für die erste Folie unter
// der Startanimation und danach für die jeweils nächste — nur, solange die Bühne laden darf (`HomeStageGate`) und höchstens
// sechs Titel je App-Start (`HomeStageFetchLedger.preloadLimit`). Vorwärmen, Top Shelf und die Apple-TV-Bühne rufen diesen
// Weg nicht auf; die einzige Aufrufstelle ist der Banner der gezeigten Folie auf iPhone und iPad.
//
// **Asynchrone Rückläufe:** Vor jedem Abruf steht die Prüfung „Bühne aktiv“; ein Folienwechsel oder eine inaktive
// Bühne bricht den Lauf über die Auslöse-Identität ab. Abbruch und Fehler schreiben nichts. Geschrieben wird an einer
// Stelle (`reresolveHeroSlide`), die selbst noch einmal Aufbau, Sperre, Folie, Anbieterwerte und Schlüsselgeneration
// prüft.

/// **Wann die Bühne nachladen darf.** Jedes Feld ist eine Voraussetzung; der Grundzustand ist „inaktiv“, ein
/// vergessenes Feld kann also nie ein Nachladen erlauben.
struct HomeStageGate: Equatable {
    /// Die Bühne ist im Bild (`onScrollVisibilityChange`).
    var isOnScreen = false
    /// Die Startseite ist erschienen: kein anderer Tab, keine darübergeschobene Seite.
    var isAppeared = false
    /// Die App ist im Vordergrund (`scenePhase == .active`).
    var isForeground = false
    /// Die Startseite ist bedienbar (`isHomeInteractive`).
    var isInteractive = false
    /// Über der fertigen Startseite liegt **nur** die Startanimation (`isUnderLaunchAnimationOnly`): keine Einführung, kein
    /// Import, kein Quellenwechsel, kein Zurücksetzen.
    var isUnderLaunchAnimationOnly = false
    /// Nichts liegt darüber: kein Player, keine Detailseite, kein Blatt, keine Auswahl, kein Import.
    var isUncovered = false
    /// Die Daten der Bühne gelten unter der aktuellen Sperre (`isRailDataPermitted`).
    var isDataPermitted = false

    var isActive: Bool { isInteractive && isReady }

    /// Darf die Bühne laden? Wie `isActive`, dazu unter der Startanimation.
    var mayLoad: Bool { (isInteractive || isUnderLaunchAnimationOnly) && isReady }

    private var isReady: Bool { isOnScreen && isAppeared && isForeground && isUncovered && isDataPermitted }
}

extension EnvironmentValues {
    /// Verdeckt allein die Startanimation die App? Gesetzt in `AppEntryView`, eingeschränkt in `AppRootView`.
    @Entry var isUnderLaunchAnimationOnly = false
}

extension View {
    /// Macht den Baum unter einem Vollbild (Import, Quellenwechsel) inert: Bedienung, Tippen und VoiceOver. Unter ihm
    /// verdeckt auch nicht mehr **nur** die Startanimation die Startseite.
    func inert(under isCovered: Bool) -> some View {
        disabled(isCovered)
            .allowsHitTesting(!isCovered)
            .accessibilityHidden(isCovered)
            .transformEnvironment(\.isUnderLaunchAnimationOnly) { $0 = $0 && !isCovered }
    }
}

/// Wofür ein Lauf lädt.
enum HomeStageLoadOccasion {
    /// Die sichtbare Folie.
    case shown
    /// Die erste Folie, noch unter der Startanimation.
    case underLaunchAnimation
    /// Die nächste Folie, während die jetzige steht.
    case next

    var isPreload: Bool { self != .shown }
}

/// Was die Ansicht über die Bühne weiß, ohne Ableitung aus anderen Zuständen.
struct HomeStageActivity: Equatable {
    /// Liegt die dunkle Bühne unter der Statusleiste? Dann stehen Uhrzeit und Akku hell (Kinobühne).
    var isUnderStatusBar = false
    var isOnScreen = false
    var isAppeared = false

    /// Nur die gezeigte Startseite bestimmt die Statusleiste, nicht eine verdeckte (anderer Tab, darübergeschobene Seite).
    var lightensStatusBar: Bool { isAppeared && isUnderStatusBar }
}

/// **Höchstens ein Lauf je Folie und Sitzung.** Ein Platz ist frei, läuft gerade oder ist verbraucht. Wer einen
/// laufenden Platz antrifft, wartet auf dessen Ende und fragt dann neu: Ein abgebrochener Vorgänger gibt seinen Platz
/// zurück (er hat nichts geholt), ein beendeter hinterlässt den Stand im Speicher.
@MainActor
final class HomeStageFetchLedger {
    static let shared = HomeStageFetchLedger()

    enum Claim: Equatable {
        /// Der Platz gehört jetzt diesem Lauf; `finish` oder `release` mit dieser Marke beenden ihn.
        case granted(UUID)
        /// Ein früherer Lauf hat geholt; nichts zu tun.
        case done
    }

    /// Höchstens so viele Titel lädt die Bühne je App-Start im Voraus (Nutzerentscheid E4). Gezählt wird ein Titel, sobald
    /// sein erster Abruf beginnt — auch wenn ihn ein Folienwechsel danach abbricht. Gespeicherte Titel kosten nichts.
    static let preloadLimit = 6

    private enum State {
        case running(UUID)
        case done
    }

    private var states: [String: State] = [:]
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private(set) var preloadedSlides: Set<String> = []
    /// Im Voraus gescheiterte Abrufe: kein zweiter Vorausversuch, aber die sichtbare Folie darf es noch einmal.
    private var failedPreloads: Set<String> = []

    /// Dürfte die Bühne diese Folie noch im Voraus laden?
    func admitsPreload(of slideID: String) -> Bool {
        preloadedSlides.contains(slideID) || preloadedSlides.count < Self.preloadLimit
    }

    /// **Die Buchung eines Vorausabrufs** — synchron und unmittelbar vor dem Abruf. `false`: Deckel erreicht oder schon
    /// gescheitert.
    func bookPreload(_ key: String, of slideID: String) -> Bool {
        guard !failedPreloads.contains(key), admitsPreload(of: slideID) else { return false }
        preloadedSlides.insert(slideID)
        return true
    }

    /// Der Vorausabruf hat nichts gebracht: Der Platz ist für die sichtbare Folie wieder frei.
    func failPreload(_ key: String, token: UUID) {
        failedPreloads.insert(key)
        release(key, token: token)
    }

    /// Wartet, solange ein anderer Lauf den Platz hält, und liefert dann den Platz oder „verbraucht“.
    func claim(_ key: String) async -> Claim {
        while true {
            switch states[key] {
            case .none:
                let token = UUID()
                states[key] = .running(token)
                return .granted(token)
            case .done:
                return .done
            case .running:
                await withCheckedContinuation { waiters[key, default: []].append($0) }
            }
        }
    }

    /// Wartet, solange ein anderer Lauf den Platz hält, ohne ihn selbst zu nehmen.
    func waitWhileRunning(_ key: String) async {
        while case .running = states[key] {
            await withCheckedContinuation { waiters[key, default: []].append($0) }
        }
    }

    /// Der Lauf hat geholt (oder ist an der Basis gescheitert): verbraucht.
    func finish(_ key: String, token: UUID) { settle(key, token: token, to: .done) }

    /// Der Lauf wurde abgebrochen und hat nichts geholt: der Platz ist wieder frei.
    func release(_ key: String, token: UUID) { settle(key, token: token, to: nil) }

    private func settle(_ key: String, token: UUID, to state: State?) {
        guard case .running(let owner) = states[key], owner == token else { return }
        states[key] = state
        waiters.removeValue(forKey: key)?.forEach { $0.resume() }
    }
}

/// Der Ablauf für eine Folie: fehlende reiche Angaben über denselben Weg wie die Detailseite
/// (`MovieEnrichmentFlow`), danach bei vertrauenswürdiger Zuordnung die MDBList-Wertungen, zuletzt eine
/// Neuauswertung der Folie.
@MainActor
struct HomeStageEnrichment {
    let slideID: String
    var occasion = HomeStageLoadOccasion.shown
    let keyGeneration: Int
    let flow: MovieEnrichmentFlow
    /// `nil`, wo es keine Fremdwertungen gibt (Apple TV) — dann wird nie abgerufen.
    let ratings: MDBListService?
    let ledger: HomeStageFetchLedger
    /// Die gespeicherte Zuordnung, mit der die Bühne die Folie auswertet (`HeroStageFields.stageMatch`) — dieselbe,
    /// unter der sie danach die Wertungen liest.
    let knownMatch: () async -> TMDBMatch?
    /// Die Prüfung „die Bühne darf laden“, frisch gelesen vor jedem Abruf — samt Sperre und Verbleib der Folie.
    let isActive: @MainActor () -> Bool
    /// Liegen zur Zuordnung schon reiche Angaben (Laufzeit, FSK) im Speicher?
    let hasRichDetail: (TMDBMatch) async -> Bool
    /// Nach einem Anreicherungslauf: den Kartenspeicher aus dem lokalen Bestand nachladen.
    let didEnrich: (MovieEnrichmentFlow.Outcome) async -> Void
    /// Die eine Schreibstelle: die Folie neu auswerten. Sie bekommt die Prüfung „gilt dieser Lauf noch?“ mit und wertet
    /// sie unmittelbar vor der Zuweisung aus.
    let deliver: @MainActor (_ isCurrent: @escaping @MainActor () -> Bool) async -> Void

    /// Der Lauf unter der Startanimation hält für seine ganze Dauer einen eigenen Platz; der Lauf der sichtbaren Folie
    /// wartet auf ihn. So übernimmt er ein fertiges Ergebnis oder holt nach, statt sich dazwischenzudrängen.
    func run() async {
        let launchKey = "launch:\(slideID):\(keyGeneration)"
        switch occasion {
        case .underLaunchAnimation:
            guard case .granted(let token) = await ledger.claim(launchKey) else { return }
            await load()
            ledger.release(launchKey, token: token)
        case .shown:
            await ledger.waitWhileRunning(launchKey)
            await load()
        case .next:
            await load()
        }
    }

    private func load() async {
        guard isActive(), !Task.isCancelled else { return }
        var match = await knownMatch()
        if await needsRichDetail(match) {
            switch await loadRichDetail(known: match) {
            case .cancelled: return
            case .loaded(let loaded): match = loaded
            // Ein anderer Lauf kann inzwischen geholt haben (auf ihn wurde gewartet): seinen Stand lesen.
            case .unchanged: match = await knownMatch()
            }
        }
        if let match, match.quality == .trusted {
            guard await loadRatings(for: match) else { return }
        }
        // Auch ohne eigenen Abruf: Was ein früherer, vor dem Schreiben unterbrochener Lauf geholt hat, erscheint jetzt.
        // Die Neuauswertung ist rein lokal.
        guard isActive(), !Task.isCancelled else { return }
        let isActive = isActive
        await deliver { !Task.isCancelled && isActive() }
    }

    private enum RichStep {
        case cancelled
        /// Der endgültige Treffer des Ablaufs; ein bestätigter Fehltreffer ist `nil`.
        case loaded(TMDBMatch?)
        /// Nicht gelaufen (schon verbraucht, inaktiv) oder an der Basis gescheitert.
        case unchanged
    }

    private func needsRichDetail(_ match: TMDBMatch?) async -> Bool {
        guard let match else { return true }
        return await !hasRichDetail(match)
    }

    private func loadRichDetail(known: TMDBMatch?) async -> RichStep {
        let key = "tmdb:\(slideID)"
        guard isActive(), !Task.isCancelled else { return .cancelled }
        guard case .granted(let token) = await ledger.claim(key) else { return .unchanged }
        // Nach dem Warten auf einen Vorgänger gilt die Prüfung neu — vor dem Abruf, nicht nur vor dem Warten.
        guard isActive(), !Task.isCancelled else {
            ledger.release(key, token: token)
            return .cancelled
        }
        guard !occasion.isPreload || ledger.bookPreload(key, of: slideID) else {
            ledger.release(key, token: token)
            return .unchanged
        }
        // Steht das Werk schon fest, wartet die Folie nicht auf den Anbieter (gemessen: einmal 4,6 s).
        let flow = known.flatMap { $0.quality == .trusted ? flow.knowing($0) : nil } ?? flow
        do {
            // Die Folie, die man gleich sieht, geht vor; die nächste hat Zeit und reiht sich ein.
            let outcome = try await TMDBRequestGate.$hasPrecedence.withValue(occasion != .next) {
                try await flow.run(held: nil, onBase: { _, _ in })
            }
            // Ein unvollständiger Vorausabruf ist keiner: Die sichtbare Folie darf es noch einmal.
            settle(key, token: token, hasFetched: outcome.isComplete)
            // Rein lokal: der Kartenspeicher folgt dem gespeicherten Stand, auch wenn der Lauf gerade abbricht.
            await didEnrich(outcome)
            return Task.isCancelled ? .cancelled : .loaded(outcome.match)
        } catch {
            // Abgebrochen: nichts geholt, der Platz geht zurück. Ein Fehler der Basis lässt die Folie, wie sie ist.
            guard Task.isCancelled else {
                settle(key, token: token, hasFetched: false)
                return .unchanged
            }
            ledger.release(key, token: token)
            return .cancelled
        }
    }

    /// `false`, wenn der Lauf hier endet (Bühne inaktiv, abgebrochen).
    private func loadRatings(for match: TMDBMatch) async -> Bool {
        guard let ratings else { return true }
        let key = "mdblist:\(slideID):\(keyGeneration)"
        // Was gespeichert und frisch ist, kostet keinen Vorausplatz; ohne Verbindung gibt es nichts zu holen.
        if occasion.isPreload, await !needsFetch(match, from: ratings) { return true }
        guard isActive(), !Task.isCancelled else { return false }
        guard case .granted(let token) = await ledger.claim(key) else { return true }
        guard isActive(), !Task.isCancelled else {
            ledger.release(key, token: token)
            return false
        }
        guard !occasion.isPreload || ledger.bookPreload(key, of: slideID) else {
            ledger.release(key, token: token)
            return true
        }
        do {
            // Ein Vorauslauf wartet nicht: Unter der Startanimation zählt jede Zehntelsekunde, und vor der nächsten Folie
            // stand die Wartezeit schon (`HomeContent.enrichNextSlide`).
            _ = try await ratings.refreshed(
                tmdbID: match.details.tmdbID, mediaType: match.details.mediaType,
                releaseYear: match.details.year, quality: match.quality,
                dwell: occasion.isPreload ? 0 : MDBListService.dwellTime
            )
            // Verbraucht ist der Platz nur mit einem Beleg: Es liegt ein frischer Stand. Sonst (Fehler, Pause, Tagesgrenze,
            // Schlüsselbund gerade nicht lesbar, Aufräumen steht aus) bleibt er der sichtbaren Folie offen; wann wieder
            // gefragt werden darf, entscheidet allein der Dienst — nach einem Fehler je Titel frühestens nach 15 min.
            let isSettled = await ratings.hasFreshEntry(
                tmdbID: match.details.tmdbID, mediaType: match.details.mediaType, releaseYear: match.details.year,
                quality: match.quality
            )
            if isSettled {
                ledger.finish(key, token: token)
            } else if occasion.isPreload {
                ledger.failPreload(key, token: token)
            } else {
                ledger.release(key, token: token)
            }
            return true
        } catch {
            // Nur `CancellationError`: nichts geholt (ein aufgegebener Abruf geht nicht mehr hinaus), der Platz geht
            // zurück.
            ledger.release(key, token: token)
            return false
        }
    }

    /// Beendet den Abruf von Anbieter und TMDB. Für die sichtbare Folie ist der Platz danach verbraucht, auch nach einem
    /// Fehler; ein gescheiterter Vorausabruf gibt ihn für genau einen sichtbaren Versuch frei.
    private func settle(_ key: String, token: UUID, hasFetched: Bool) {
        if occasion.isPreload, !hasFetched {
            ledger.failPreload(key, token: token)
        } else {
            ledger.finish(key, token: token)
        }
    }

    private func needsFetch(_ match: TMDBMatch, from ratings: MDBListService) async -> Bool {
        await ratings.needsFetch(
            tmdbID: match.details.tmdbID, mediaType: match.details.mediaType, releaseYear: match.details.year,
            quality: match.quality
        )
    }
}
