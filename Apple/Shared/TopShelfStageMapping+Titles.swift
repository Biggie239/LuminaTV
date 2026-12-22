import Foundation
import IPTVMetadata
import IPTVModels
import IPTVSync
import IPTVTopShelf

// B-908 P6-5-2a (Plan §30.b F): Die Titel-Regeln der Top-Shelf-Bühne. Wie `TopShelfStageMapping` bewusst NICHT
// `#if os(tvOS)`, damit das gehostete Testziel (iOS) sie prüft. Das Schreiben bleibt im tvOS-Publisher.

/// Die gewählten Entdecken-Karten und die Titel-Identitäten **dieser** Karten (kein zweiter Ankerabruf nötig).
struct DiscoverSelection {
    let cards: [HomeCard]
    let identities: [TopShelfDeepLink: TitleListIdentity]
}

/// Die gezeigten Karten der Startseite, aus denen ein Bühnen-Auftrag den Rückfall ohne Bündelung bildet.
struct TopShelfStageBasis {
    let continueCards: [HomeCard]
    let discoverCards: [HomeCard]
}

extension TopShelfStageMapping {
    /// **Der Auftrag eines Bühnenlaufs:** die Karten, die auf die Bühne sollen, die Titel-Identität je Sprungziel und die
    /// Erfassung samt Ausblendungsmarke, unter der der Auftrag entstanden ist. Ohne Betriebsart (`capture == nil`) sind es
    /// die gezeigten Karten wie heute, ohne Identitäten.
    ///
    /// `basis` ist der Rückfall: dieselben Karten **ohne Bündelung** (die gezeigten der Startseite). Er gilt, wenn sich die
    /// frische Ausblendungsmarke nicht lesen lässt (`effective`).
    struct Order {
        let continueCards: [HomeCard]
        let discoverCards: [HomeCard]
        let identities: [TopShelfDeepLink: TitleListIdentity]
        let capture: TitleListCapture?
        /// Die Menge, aus der die Karten gebildet wurden; `nil` heißt „keine Bündelung, nichts zu vergleichen“.
        let hiddenMark: Set<HiddenGroupKey>?
        let basis: TopShelfStageBasis

        /// Ohne Betriebsart: genau die gezeigten Karten, ohne Erfassung.
        static func plain(continueCards: [HomeCard], discoverCards: [HomeCard]) -> Order {
            Order(
                continueCards: continueCards, discoverCards: discoverCards, identities: [:], capture: nil, hiddenMark: nil,
                basis: TopShelfStageBasis(continueCards: continueCards, discoverCards: discoverCards)
            )
        }

        /// Derselbe Auftrag ohne Bündelung: die Karten der Basis, keine Identitäten, keine Marke; die Erfassung bleibt, damit
        /// Sperre und Auslöser weiter gegen den Stand von jetzt geprüft werden.
        var unbundled: Order {
            Order(
                continueCards: basis.continueCards, discoverCards: basis.discoverCards, identities: [:], capture: capture,
                hiddenMark: nil, basis: basis
            )
        }
    }

    /// Braucht die Bühne einen eigenen Durchlauf der Weiterschauen-Regel? Nur in Betriebsart und nur, wenn der Sperrstand der
    /// gezeigten Reihen vom Sperrstand der Bühne abweicht (die Bühne kennt keinen offenen Zustand, `topShelfLocks`). Ohne
    /// Betriebsart nie, bei gleichen Ständen nie (kein zweiter Durchlauf, keine Abfrage).
    static func needsOwnPass(mode: TitleListMode, shown: ContentLockSnapshot?, stage: ContentLockSnapshot) -> Bool {
        guard mode.isGrouping else { return false }
        return shown != stage
    }

    /// Die Karten für „Entdecken“: bühnentauglich (`imageSource`), **ein Titel einmal**, bis `limit` neue Titel stehen.
    /// `taken` sind die Titel, die Weiterschauen schon trägt (Weiterschauen hat Vorrang). Die Kandidaten werden in **Blöcken
    /// zu 50** über den Identitäts-Rückruf aufgelöst, der nächste Block nur, solange das Kontingent nicht voll ist. Ein
    /// Sprungziel ohne Identität ist ein eigener Titel (Dubletten dann nur über das Sprungziel selbst).
    static func selectDiscover(
        _ cards: [HomeCard], taken: Set<TitleListIdentity>, limit: Int, policy: EnrichmentPolicy,
        identities: ([HomeCard]) -> [TopShelfDeepLink: TitleListIdentity]
    ) -> DiscoverSelection {
        var seenIdentities = taken
        var seenLinks = Set<TopShelfDeepLink>()
        var selected: [HomeCard] = []
        var chosen: [TopShelfDeepLink: TitleListIdentity] = [:]
        var index = 0
        while index < cards.count, selected.count < limit {
            let block = Array(cards[index..<min(index + titleBlockSize, cards.count)])
            index += titleBlockSize
            let resolved = identities(block.filter { imageSource(for: $0, policy: policy) != nil })
            for card in block where selected.count < limit {
                guard imageSource(for: card, policy: policy) != nil, let link = deepLink(for: card.target),
                      seenLinks.insert(link).inserted
                else { continue }
                if let identity = resolved[link] {
                    guard seenIdentities.insert(identity).inserted else { continue }
                    chosen[link] = identity
                }
                selected.append(card)
            }
        }
        return DiscoverSelection(cards: selected, identities: chosen)
    }

    /// Blockgröße des Identitäts-Rückrufs (= `TitleListAnchors.blockSize`).
    static let titleBlockSize = 50

    /// Darf der Auftrag geschrieben werden? Ohne Erfassung (kein Betriebsart-Auftrag) immer. Sonst nur, wenn die Erfassung
    /// **von jetzt** gleich ist und die Marke (falls der Auftrag eine trägt) gleich der frisch gelesenen ist. Eine nicht
    /// lesbare frische Marke (`nil`) ist nie gleich; den Rückfall regelt `effective`.
    static func mayWrite(order: Order, captureNow: TitleListCapture?, markNow: Set<HiddenGroupKey>?) -> Bool {
        guard let capture = order.capture else { return true }
        guard captureNow == capture else { return false }
        guard let mark = order.hiddenMark else { return true }
        return markNow == mark
    }

    /// **Der Auftrag, der zu schreiben ist** (Nutzerentscheid P6-5): Lässt sich die frische Marke nicht lesen (`markNow == nil`),
    /// gilt „nur der eigene Stand“, also der Rückfall ohne Bündelung; sonst der Auftrag selbst. Die Erfassung bleibt in beiden
    /// Fällen, damit Sperre und Auslöser weiter geprüft werden.
    static func effective(order: Order, markNow: Set<HiddenGroupKey>?) -> Order {
        guard order.hiddenMark != nil, markNow == nil else { return order }
        return order.unbundled
    }
}
