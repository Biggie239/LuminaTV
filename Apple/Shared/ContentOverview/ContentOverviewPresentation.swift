import Foundation
import SwiftData
import SwiftUI
import IPTVModels
import IPTVSync

// Reine Darstellungsregeln der Seite „Inhalt“ (B-906 PR D, Plan 5.2/5.4/6). Ohne View, damit Gerät und
// Test dieselben Werte lesen. Die Seite selbst liegt je Plattform (`Apple/iOS/ContentOverview/`).

// MARK: - Bereiche

/// Die drei Bereiche der Seite in der Reihenfolge des Umschalters: Live-TV | Filme | Serien, beschriftet
/// wie die Tabs.
enum ContentOverviewKind {
    static let order: [ChannelKind] = [.live, .vod, .series]

    static func titleKey(_ kind: ChannelKind) -> String {
        switch kind {
        case .live: "Live-TV"
        case .vod: "Filme"
        case .series: "Serien"
        }
    }

    static func title(_ kind: ChannelKind) -> LocalizedStringKey {
        switch kind {
        case .live: "Live-TV"
        case .vod: "Filme"
        case .series: "Serien"
        }
    }

    static func localizedTitle(_ kind: ChannelKind, bundle: Bundle = .main) -> String {
        bundle.localizedString(forKey: titleKey(kind), value: nil, table: nil)
    }

    /// Der Zähltext der Einheit in der Unterzeile (Kanäle, Filme, Serien).
    static func countedText(_ kind: ChannelKind) -> CountedText {
        switch kind {
        case .live: .channels
        case .vod: .movies
        case .series: .series
        }
    }

    /// Der Bereich, mit dem die Seite aus den Einstellungen und der Jugendschutz-Seite öffnet: der erste auf diesem Gerät sichtbare
    /// (B-877), sonst LiveTV. Aus einem Tab vorgewählt wird mit dessen Bereich.
    static func defaultKind(defaults: UserDefaults = .standard) -> ChannelKind {
        let visible = ContentSectionVisibility.visibleKinds(defaults: defaults)
        return order.first(where: visible.contains) ?? .live
    }

    /// Ob der Bereich auf diesem Gerät per B-877 ausgeblendet ist (Hinweis auf der Seite).
    static func isSectionHidden(_ kind: ChannelKind, defaults: UserDefaults = .standard) -> Bool {
        !ContentSectionVisibility.isVisible(ContentSection.section(for: kind), defaults: defaults)
    }
}

// MARK: - Einstiege

/// Die Wege auf die Seite „Inhalt“ (Plan 5.1) und welcher Bereich dabei vorgewählt ist. Eine Stelle für die
/// Vorwahl, damit sie testbar ist und kein Einstieg sie anders rechnet.
enum ContentOverviewEntry: Equatable {
    /// Kachel „Inhalt“ in den Einstellungen.
    case settingsTile
    /// Kopfknopf „Inhalt verwalten“ in Filme, Serien oder LiveTV: vorgewählt mit dem Bereich des Tabs.
    case tabHeader(ChannelKind)
    /// Zeile „Sperren verwalten“ auf der Jugendschutz-Seite.
    case parentalControl

    func initialKind(defaults: UserDefaults = .standard) -> ChannelKind {
        switch self {
        case .tabHeader(let kind): kind
        case .settingsTile, .parentalControl: ContentOverviewKind.defaultKind(defaults: defaults)
        }
    }
}

// MARK: - Zustandsworte

/// Die Worte, die Zustand tragen — Unterzeile und VoiceOver-Wert. Zustand steht nie nur in Farbe oder Symbol.
enum ContentOverviewStateWord: String, CaseIterable {
    case hidden = "Ausgeblendet"
    case visible = "Sichtbar"
    case notLocked = "Nicht gesperrt"
    case locked = "Gesperrt"
    case lockedRecognized = "Gesperrt · erkannt"
    case recognizedReleased = "Erkannt · freigegeben"

    var key: String { rawValue }
    var text: LocalizedStringKey { LocalizedStringKey(rawValue) }

    func localized(bundle: Bundle = .main) -> String {
        bundle.localizedString(forKey: rawValue, value: nil, table: nil)
    }
}

/// Was eine Zeile über ihren Zustand sagt.
enum ContentOverviewRowText {
    /// Ob das Schloss der Zeile geschlossen ist (ausdrücklich gesperrt, oder erkannt und nicht freigegeben).
    static func isLockClosed(_ row: ContentOverviewRow) -> Bool {
        row.lockState == .locked || row.lockState == .recognized
    }

    /// Worte der Unterzeile hinter der Anzahl, in fester Reihenfolge.
    static func stateWords(for row: ContentOverviewRow) -> [ContentOverviewStateWord] {
        var words: [ContentOverviewStateWord] = []
        if row.isHidden { words.append(.hidden) }
        switch row.lockState {
        case .none: break
        case .locked: words.append(.locked)
        case .recognized: words.append(.lockedRecognized)
        case .recognizedReleased: words.append(.recognizedReleased)
        }
        return words
    }

    /// Unterzeile: „212 Kanäle · Ausgeblendet · Gesperrt · erkannt“. **Vor der PIN gibt es keine Zahl**
    /// (`channelCount == nil`): Dann stehen nur die Zustandsworte da, und die Unterzeile kann leer sein.
    static func subtitle(
        for row: ContentOverviewRow, kind: ChannelKind, bundle: Bundle = .main, locale: Locale = .current
    ) -> String {
        let count = row.channelCount.map {
            ContentOverviewKind.countedText(kind).localized($0, bundle: bundle, locale: locale)
        }
        return ([count].compactMap { $0 } + stateWords(for: row).map { $0.localized(bundle: bundle) })
            .joined(separator: " · ")
    }

    /// Wert des Auges für VoiceOver.
    static func eyeValue(for row: ContentOverviewRow) -> ContentOverviewStateWord {
        row.isHidden ? .hidden : .visible
    }

    /// Wert des Schlosses für VoiceOver. Vor der PIN kennt die Liste keinen Sperrzustand und behauptet keinen
    /// (`nil`); ohne PIN ist nichts gesperrt.
    static func lockValue(for row: ContentOverviewRow, mode: ContentOverviewAccess.LockMode) -> ContentOverviewStateWord? {
        switch mode {
        case .notOffered, .pinRequired: nil
        case .noPIN: .notLocked
        case .open, .openListUnreadable:
            switch row.lockState {
            case .none: .notLocked
            case .locked: .locked
            case .recognized: .lockedRecognized
            case .recognizedReleased: .recognizedReleased
            }
        }
    }

    static func eyeSymbol(for row: ContentOverviewRow) -> String { row.isHidden ? "eye.slash" : "eye" }

    static func lockSymbol(for row: ContentOverviewRow, mode: ContentOverviewAccess.LockMode) -> String {
        mode.revealsLockState && isLockClosed(row) ? "lock.fill" : "lock.open"
    }
}

// MARK: - Sammelknöpfe

/// „Alle anzeigen“ und „Alle ausblenden“ (Plan 5.2) mit Rückfrage.
enum ContentOverviewBulkIntent: Equatable, Identifiable {
    case showAll
    case hideAll

    var id: Self { self }

    /// Ziel des Schreibens: `true` = ausblenden.
    var hides: Bool { self == .hideAll }

    var buttonTitle: LocalizedStringKey {
        switch self {
        case .showAll: "Alle anzeigen"
        case .hideAll: "Alle ausblenden"
        }
    }

    /// Ohne Wirkung ausgegraut: „Alle anzeigen“ ohne Ausgeblendetes, „Alle ausblenden“ ohne Sichtbares.
    func isEnabled(totalCount: Int, hiddenCount: Int, allowsWriting: Bool, isBusy: Bool) -> Bool {
        guard allowsWriting, !isBusy else { return false }
        switch self {
        case .showAll: return hiddenCount > 0
        case .hideAll: return totalCount - hiddenCount > 0
        }
    }

    /// „Alle 212 Kategorien ausblenden?“ — `count` ist die Zahl der Schlüssel, die die Bestätigung trägt; genau
    /// diese Kategorien schreibt der Lauf höchstens.
    func confirmationTitle(count: Int, bundle: Bundle = .main, locale: Locale = .current) -> String {
        switch self {
        case .hideAll: CountedText.hideAllCategories.localized(count, bundle: bundle, locale: locale)
        case .showAll: CountedText.showAllCategories.localized(count, bundle: bundle, locale: locale)
        }
    }

    func message(kindTitle: String) -> LocalizedStringKey {
        switch self {
        case .hideAll:
            // swiftlint:disable:next line_length
            "Gilt für den Bereich „\(kindTitle)“ der aktiven Quelle und über iCloud auf deinen anderen Geräten. „Alle anzeigen“ blendet später alle wieder ein, auch Kategorien, die du vorher einzeln ausgeblendet hattest."
        case .showAll:
            "Gilt für den Bereich „\(kindTitle)“ der aktiven Quelle und über iCloud auf deinen anderen Geräten."
        }
    }
}

// MARK: - Meldungen

extension ContentOverviewStore.ActionFailure {
    var alertTitle: LocalizedStringKey {
        switch self {
        case .hiddenNotSaved, .bulkNotSaved: "Änderung nicht gespeichert"
        case .lockListFull, .lockNotSaved: "Sperre nicht gespeichert"
        }
    }

    var message: LocalizedStringKey {
        switch self {
        case .hiddenNotSaved, .bulkNotSaved: "Die Änderung konnte nicht gespeichert werden."
        case .lockListFull: "Die Sperrliste ist voll. Entsperre zuerst eine Kategorie oder einen Sender."
        case .lockNotSaved: "Die Sperre konnte nicht gespeichert werden. Versuche es noch einmal."
        }
    }
}

/// Neutraler Hinweistext für gesperrte Kategorien, die es nicht mehr gibt (zog aus der Verwaltungsliste
/// des Jugendschutzes hierher um).
enum ParentalStaleNotice {
    static func text(count: Int) -> LocalizedStringKey {
        count == 1
            ? "1 gesperrte Kategorie nicht mehr vorhanden"
            : "\(String(count)) gesperrte Kategorien nicht mehr vorhanden"
    }
}

// MARK: - Auftrag und Speicher

enum ContentOverviewJobFactory {
    /// Änderungskennung der Ausblendungen einer Quelle: Anzahl und eine reihenfolgeunabhängige Prüfsumme der
    /// Zeilen-Kennungen. Ein Ein- oder Ausblenden auf einem anderen Gerät ändert sie.
    static func hiddenToken(ids: [UUID]) -> Int {
        ids.reduce(ids.count &* 31) { $0 ^ $1.hashValue }
    }

    @MainActor
    static func job(
        sourceID: UUID?, kind: ChannelKind, epoch: ContentLockEpoch, importVisible: Bool, hiddenIDs: [UUID]
    ) -> ContentOverviewStore.Job {
        ContentOverviewStore.Job(
            sourceID: sourceID, kind: kind, epoch: epoch, importVisible: importVisible,
            hiddenToken: hiddenToken(ids: hiddenIDs)
        )
    }
}

extension ContentOverviewStore {
    /// Der Speicher der Seite mit den Produktivformen von Leser, Schreiber und Sperrseite.
    @MainActor
    static func production(container: ModelContainer, locking: ParentalControlModel) -> ContentOverviewStore {
        ContentOverviewStore(
            reader: ChannelCacheRepository.make(modelContainer: container),
            writer: HiddenGroupRepository.make(modelContainer: container),
            locking: locking
        )
    }
}

// MARK: - Namen der gesperrten Sender

/// Lädt die Namen der einzeln gesperrten Sender für die Unterseite „Gesperrte Sender“ (Plan 5.2, je 50).
/// Eine neuere Anfrage ersetzt die ältere; ein verspätetes Ergebnis wird verworfen.
///
/// **Die Namen gehören zu einem Katalogstand**: Jede Antwort trägt Schlüssel und Katalogzähler
/// (`ParentalControlModel.catalogEpoch`), unter denen sie gelesen wurde. `name(for:in:)` liefert sie nur für
/// genau diesen Stand — nach einer Katalogaktualisierung sind alte Namen **im selben Durchlauf** weg, vor jedem
/// `await` des Neuladens.
@MainActor
@Observable
final class LockedChannelNameLoader {
    /// Anzahl der Zeilen je Seite (Regel 7: nie die ganze Liste auf einmal).
    nonisolated static let pageSize = 50

    /// Wofür gelesen wurde: die Schlüssel der Seite und der Katalogzähler.
    struct Context: Equatable {
        let keys: [LockedChannelKey]
        let catalogEpoch: Int
    }

    private var names: [LockedChannelKey: String] = [:]
    private var loadedContext: Context?
    private var generation = 0

    var didLoad: Bool { loadedContext != nil }

    func reset() {
        generation += 1
        names = [:]
        loadedContext = nil
    }

    /// Der Name nur unter dem Stand, für den er gelesen wurde.
    func name(for key: LockedChannelKey, in context: Context) -> String? {
        loadedContext == context ? names[key] : nil
    }

    func load(container: ModelContainer, context: Context) async {
        generation += 1
        let mine = generation
        var loaded: [LockedChannelKey: String] = [:]
        do {
            if !context.keys.isEmpty {
                loaded = try await CatalogSearcher.make(modelContainer: container).lockedChannelNames(context.keys)
            }
        } catch {
            logQuietFailure(error, "LockedChannelNameLoader.load")
        }
        guard mine == generation, !Task.isCancelled else { return }
        names = loaded
        loadedContext = context
    }
}
