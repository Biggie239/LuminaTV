import CoreGraphics
import Foundation
import IPTVModels

/// **Anbieterlogo oder EPG-Icon** (B-904 PR 2, Plan §3 und §4, Nachträge A und B).
///
/// Ohne Schlüssel, ohne Leser oder ohne Icon-Weg läuft wörtlich der bisherige Ladeweg
/// (`snapshot`/`resolve` fallen auf `cachedLogo`, `isKnownUnavailable` und `load` zurück).
///
/// **Schreibstellen** — jede prüft im selben synchronen Abschnitt, in dem sie schreibt:
/// - **W1 `ingest`:** Epoche gleich; `.noAnswer` schreibt nie; je Quelle wird eine Antwort aus einer
///   älteren Lesung als der zuletzt gemerkten verworfen (die Ankunftsreihenfolge ist nicht
///   garantiert); eine andere Generation räumt zuerst die ganze Quelle; unsaubere Adressen werden
///   „kein Icon“. Der Aufrufer prüft vorher auf Abbruch: ein abgebrochener Frager schreibt nichts.
/// - **W2 `remember`:** Epoche gleich und der beurteilte Adress-Merker ist **dieselbe Fassung**.
///   Jede Wahl (auch „Anbieter bleibt“) gehört zu genau der Fassung, die sie beurteilt hat; jede
///   neue Zeile — neue Generation, Deckel, Neulesung — macht sie ungültig (R1).
/// - **W3 `forget`:** Epoche gleich und es liegt noch **genau** die gelesene Wahl vor (gleiche
///   Schreibfassung, nicht nur gleicher Inhalt).
/// - **W4 `invalidate`:** erhöht immer die Epoche.
extension ChannelLogoStore {
    /// Fragt die Programmdatei nach dem Icon eines Senders (in der App: `EPGIconBatchReader`).
    public typealias IconReader = @MainActor @Sendable (EPGIconKey) async -> EPGIconAnswer

    /// Deckel jedes Icon-Merkers; ist er voll, wird der Merker geleert.
    static let iconMemoCapacity = 20_000

    /// **Die Epoche, unter der eine Frage gestellt wurde** (B-905 PR 5d): lokaler Zähler plus
    /// Veröffentlichungsepoche. Jede Schreibstelle und jede Folgeentscheidung vergleicht beide.
    struct IconEpoch: Equatable {
        let local: UInt64
        let published: UInt64
    }

    /// Die aktuelle Epoche; die Veröffentlichungsepoche wird bei jedem Zugriff frisch gelesen.
    var iconEpoch: IconEpoch {
        IconEpoch(local: iconLocalEpoch, published: publicationEpoch())
    }

    struct IconEntry: Equatable {
        /// `nil` heißt „die Programmdatei nennt kein (sauberes) Icon“ — ausdrücklich gemerkt.
        let address: URL?
        let version: UInt64
        /// Die Veröffentlichungsepoche, unter der die Antwort gelesen wurde: Ein Eintrag aus einer
        /// älteren Epoche gilt auch beim Lesen nicht mehr (positiv wie negativ).
        let published: UInt64
    }

    struct IconSourceRead: Equatable {
        let readNumber: UInt64
        let generation: UUID?
        /// Die Lesefassung der letzten gemerkten Antwort (W1): Eine andere Fassung räumt die Quelle.
        let version: EPGReadVersion?
    }

    /// Feldgröße in Gerätepixeln (aufgerundet): Teil des Wahl-Schlüssels, weil das Urteil je Fläche
    /// fällt (E11).
    struct LogoFieldPixels: Hashable {
        let width: Int
        let height: Int

        init(slot: ChannelLogoSlot, displayScale: CGFloat) {
            width = Int((slot.width * displayScale).rounded(.up))
            height = Int((slot.height * displayScale).rounded(.up))
        }
    }

    struct IconChoiceKey: Hashable {
        let provider: URL
        let icon: EPGIconKey
        let field: LogoFieldPixels
    }

    enum IconChoiceCause: Equatable {
        /// Das Anbieterlogo war deutlich zu klein — die Wahl bleibt.
        case tooSmall
        /// Das Anbieterlogo lud nicht — nach Ablauf seines Merkers ein neuer Versuch (Regel 6).
        case providerUnavailable
    }

    enum IconChoiceKind: Equatable {
        case providerStays
        case icon(URL, cause: IconChoiceCause)
    }

    /// Eine Wahl samt ihrer **Schreibfassung**: Jedes `remember` bekommt eine neue, auch wenn es
    /// denselben Inhalt noch einmal schreibt. W3 löscht nur genau die gelesene Schreibung.
    struct IconChoice: Equatable {
        let kind: IconChoiceKind
        let entryVersion: UInt64
        let serial: UInt64
    }

    /// Eine Anfrage der Logo-Ansicht.
    struct LogoRequest {
        let url: URL?
        let epgIcon: EPGIconKey?
        let slot: ChannelLogoSlot
        let displayScale: CGFloat

        var requiredPixelSize: Int {
            posterImageRequestPixelSize(targetSize: slot.contentSize, displayScale: displayScale)
        }

        func choiceKey() -> IconChoiceKey? {
            guard let url, let epgIcon else { return nil }
            return IconChoiceKey(
                provider: url, icon: epgIcon,
                field: LogoFieldPixels(slot: slot, displayScale: displayScale)
            )
        }
    }

    enum LogoOrigin: Equatable {
        case provider, icon
    }

    enum LogoSnapshot {
        case logo(Logo, LogoOrigin)
        case fallback
        /// Noch nicht entschieden: das Feld bleibt leer.
        case pending
        /// Noch nicht entschieden, aber das Anbieterlogo liegt vor und steht schon (Nutzerentscheid
        /// 2026-11-30, B-904 PR 3): Ist das Icon danach deutlich besser, wechselt die Kachel einmal.
        /// Ohne das bliebe das Feld bei jedem „zu kleinen“ Anbieterlogo leer, bis der Sammelleser
        /// antwortet — bei Testanbieter A fast jede Zeile beim ersten Erscheinen.
        case provisional(Logo)
    }

    enum LogoResolution {
        case show(Logo, LogoOrigin, followUp: LogoFollowUp?)
        case fallback
        case cancelled
    }

    /// Arbeit nach dem ersten Bild, im selben `.task` der Ansicht.
    enum LogoFollowUp {
        /// Das Anbieterlogo steht, ist aber deutlich zu klein; das Icon liegt nicht lokal.
        case loadIcon(IconCandidate)
        /// Das Icon steht, weil der Anbieter tot war; dessen Merker ist abgelaufen.
        case retryProvider(IconChoiceKey, expected: IconChoice, epoch: IconEpoch)
    }

    /// Der Stand der Quelle, aus dem eine Icon-Entscheidung stammt: Generation und Lesefassung der zuletzt gemerkten Lesung.
    struct SourceStand: Equatable {
        let source: UUID
        let generation: UUID?
        let version: EPGReadVersion?
    }

    /// **Der Nachweis einer Entscheidung** (B-905 PR 5d): die Epoche, unter der sie fiel, und — offen — der Stand der Quelle.
    /// Ein Fassungswechsel der Quelle zwischen Entscheidung und Anzeige ändert keine Epoche, macht den Nachweis aber ungültig.
    struct IconProof: Equatable {
        let epoch: IconEpoch
        let source: SourceStand?
    }

    /// Das Ergebnis einer Entscheidung samt dem Nachweis, unter dem sie fiel.
    struct ProvedResolution {
        let resolution: LogoResolution
        let proof: IconProof?
    }

    /// Was die Ansicht schreibt — über genau eine Funktion der Ansicht.
    enum DisplayWrite {
        case show(Logo, LogoOrigin)
        case upgrade(Logo)
        case fail
    }

    struct IconCandidate {
        let url: URL
        let choiceKey: IconChoiceKey
        let providerUpscale: CGFloat
        let epoch: IconEpoch
        let entryVersion: UInt64
    }

    // MARK: Verdrahtung

    /// Setzt den Leser (in PR 3 beim Start). Jeder Wechsel räumt alle Icon-Merker.
    public func setIconReader(_ reader: IconReader?) {
        iconReader = reader
        invalidate(sourceID: nil)
    }

    /// Setzt die Quelle der Veröffentlichungsepoche (in der App: `EPGConsumerGuard.current.epoch`).
    /// Ohne sie bleibt die Epoche 0 und nichts ändert sich gegenüber `release/2.0`.
    /// `enforced`: offen prüft die Ansicht auch die zugestellte Invalidierung (`admits`); geschlossen nur die Veröffentlichung.
    public func setPublicationEpoch(_ source: @escaping @MainActor @Sendable () -> UInt64, enforced: Bool = false) {
        publicationEpoch = source
        publicationIsEnforced = enforced
    }

    /// **W4:** Der Programmführer einer Quelle hat sich geändert (`nil` = jede Quelle; Nachtrag A1).
    /// Wirkt ab dem nächsten Erscheinen; Töne und Fehlermerker bleiben.
    public func invalidate(sourceID: UUID?) {
        iconLocalEpoch &+= 1
        guard let sourceID else {
            iconEntries.removeAll()
            iconChoices.removeAll()
            iconSourceReads.removeAll()
            return
        }
        forgetSource(sourceID)
        iconSourceReads[sourceID] = nil
    }

    // MARK: Merker (W1–W3, R1)

    /// **W1.** Der Aufrufer prüft vorher `Task.isCancelled`.
    func ingest(_ answer: EPGIconAnswer, for key: EPGIconKey, askedEpoch: IconEpoch) {
        guard askedEpoch == iconEpoch else { return }
        let address: URL?
        switch answer.outcome {
        case .noAnswer:
            return
        case .none:
            address = nil
        case let .address(raw):
            address = CleanHTTPAddress.sanitized(raw).flatMap { URL(string: $0) }
        }
        let source = key.sourceID
        if let seen = iconSourceReads[source] {
            if answer.readNumber < seen.readNumber { return }
            // W1 (B-905 PR 5d): Auch eine andere Lesefassung bei gleicher Generation räumt die Quelle —
            // Reihenfolge oder Auswahl der Bestände kann sich geändert haben, ohne dass eine Generation umschwenkt.
            if answer.generation != seen.generation || answer.version != seen.version { forgetSource(source) }
        }
        iconSourceReads[source] = IconSourceRead(
            readNumber: answer.readNumber, generation: answer.generation, version: answer.version
        )
        // Dieselbe Aussage noch einmal (zwei Zeilen, eine Lesung): die Fassung bleibt, sonst
        // verlöre die erste Zeile ihre gerade getroffene Wahl.
        if let existing = currentEntry(for: key), existing.address == address { return }
        if iconEntries[key] == nil, iconEntries.count >= Self.iconMemoCapacity { iconEntries.removeAll() }
        iconEntries[key] = IconEntry(address: address, version: nextIconEntryVersion, published: askedEpoch.published)
        nextIconEntryVersion += 1
    }

    /// **R1:** Eine Wahl gilt nur für die Fassung des Adress-Merkers, die sie beurteilt hat.
    func validChoice(for choiceKey: IconChoiceKey) -> IconChoice? {
        guard let choice = iconChoices[choiceKey],
              currentEntry(for: choiceKey.icon)?.version == choice.entryVersion
        else { return nil }
        return choice
    }

    /// **Der Adress-Merker, wenn er noch zur aktuellen Veröffentlichungsepoche gehört** (B-905 PR 5d):
    /// Die eine Lesestelle des Merkers. Ein Eintrag aus einer älteren Epoche — das Ereignis ist schon
    /// gesendet, aber noch nicht zugestellt — zählt als nicht vorhanden, positiv wie negativ.
    func currentEntry(for key: EPGIconKey) -> IconEntry? {
        guard let entry = iconEntries[key], entry.published == publicationEpoch() else { return nil }
        return entry
    }

    /// **W2.**
    func remember(_ kind: IconChoiceKind, for choiceKey: IconChoiceKey, epoch: IconEpoch, entryVersion: UInt64) {
        guard epoch == iconEpoch, currentEntry(for: choiceKey.icon)?.version == entryVersion else { return }
        if iconChoices[choiceKey] == nil, iconChoices.count >= Self.iconMemoCapacity { iconChoices.removeAll() }
        iconChoices[choiceKey] = IconChoice(kind: kind, entryVersion: entryVersion, serial: nextIconChoiceSerial)
        nextIconChoiceSerial += 1
    }

    /// **W3.**
    func forget(_ choiceKey: IconChoiceKey, expected: IconChoice, epoch: IconEpoch) {
        guard epoch == iconEpoch, iconChoices[choiceKey] == expected else { return }
        iconChoices[choiceKey] = nil
    }

    private func forgetSource(_ sourceID: UUID) {
        iconEntries = iconEntries.filter { $0.key.sourceID != sourceID }
        iconChoices = iconChoices.filter { $0.key.icon.sourceID != sourceID }
    }

    // MARK: Entscheiden

    private func usesIconPath(_ request: LogoRequest) -> Bool {
        request.epgIcon != nil && iconReader != nil && iconPreheater != nil
    }

    func upscale(_ logo: Logo, in request: LogoRequest) -> CGFloat {
        ChannelLogoLayout.requiredUpscale(
            pixelSize: CGSize(width: logo.image.width, height: logo.image.height),
            slot: request.slot, displayScale: request.displayScale
        )
    }

    private func isIconKnownUnavailable(_ url: URL) -> Bool {
        guard let remembered = iconPreheater?.failedUntil[url] else { return false }
        return preheater.clock.now < remembered.expiry
    }

    /// Synchron für den ersten Aufbau der Zeile; liest nur.
    func snapshot(for request: LogoRequest) -> LogoSnapshot {
        guard usesIconPath(request) else { return legacySnapshot(request) }
        return decideLocally(request)
    }

    private func legacySnapshot(_ request: LogoRequest) -> LogoSnapshot {
        guard let url = request.url else { return .fallback }
        if let logo = cachedLogo(for: url, requiredPixelSize: request.requiredPixelSize) {
            return .logo(logo, .provider)
        }
        return isKnownUnavailable(url) ? .fallback : .pending
    }

    /// Sichtregel 1: erst lokal entscheiden, dann zeigen. `pending`, solange ein Teil der
    /// Entscheidung nicht lokal vorliegt.
    func decideLocally(_ request: LogoRequest) -> LogoSnapshot {
        guard let key = request.epgIcon else { return legacySnapshot(request) }
        let providerLogo = request.url.flatMap { cachedLogo(for: $0, requiredPixelSize: request.requiredPixelSize) }
        if let choiceKey = request.choiceKey(), let choice = validChoice(for: choiceKey) {
            switch choice.kind {
            case let .icon(iconURL, _):
                return cachedLogo(for: iconURL, requiredPixelSize: request.requiredPixelSize)
                    .map { .logo($0, .icon) } ?? .pending
            case .providerStays:
                if let providerLogo { return .logo(providerLogo, .provider) }
            }
        }
        if let providerLogo { return decide(with: providerLogo, key: key, request: request) }
        return decideWithoutProvider(key: key, request: request)
    }

    private func decide(with providerLogo: Logo, key: EPGIconKey, request: LogoRequest) -> LogoSnapshot {
        let providerUpscale = upscale(providerLogo, in: request)
        guard ChannelLogoChoice.needsIcon(.loaded(upscale: providerUpscale)) else {
            return .logo(providerLogo, .provider)
        }
        guard let entry = currentEntry(for: key) else { return .provisional(providerLogo) }
        guard let iconURL = entry.address, iconURL != request.url else { return .logo(providerLogo, .provider) }
        guard let iconLogo = cachedLogo(for: iconURL, requiredPixelSize: request.requiredPixelSize) else {
            return .provisional(providerLogo)
        }
        let verdict = ChannelLogoChoice.verdict(
            provider: .loaded(upscale: providerUpscale), icon: .loaded(upscale: upscale(iconLogo, in: request))
        )
        return verdict == .icon ? .logo(iconLogo, .icon) : .logo(providerLogo, .provider)
    }

    private func decideWithoutProvider(key: EPGIconKey, request: LogoRequest) -> LogoSnapshot {
        if let url = request.url, !isKnownUnavailable(url) { return .pending }
        guard let entry = currentEntry(for: key) else { return .pending }
        guard let iconURL = entry.address, iconURL != request.url, !isIconKnownUnavailable(iconURL) else {
            return .fallback
        }
        return cachedLogo(for: iconURL, requiredPixelSize: request.requiredPixelSize).map { .logo($0, .icon) } ?? .pending
    }
}
