import CoreGraphics
import Foundation
import IPTVModels

/// Der Ladeweg der Auswahl (B-904 PR 2, Sichtregeln 1–6 aus Plan §3). Zustand und Schreibstellen
/// stehen in `ChannelLogoStore+Icon.swift`; hier wird gelesen, geladen und über W1–W3 geschrieben.
///
/// **Fehlerklasse „ein Ergebnis gehört nicht mehr zum aktuellen Stand“:** Jedes
/// Icon-Ergebnis, das nach einem Wartepunkt sichtbar werden oder eine Wahl schreiben soll, geht
/// durch genau eine Prüfung (`isCurrent`: Epoche und Fassung des Adress-Merkers; bei einer gelesenen
/// Wahl zusätzlich deren Schreibfassung). Die Wege:
/// 1. gemerkte Icon-Wahl, Icon aus Speicher, Platte oder Netz (`resolveFromIconChoice`);
/// 2. Icon lokal vorhanden beim ersten Urteil (`resolveKnownIcon` → `accept`);
/// 3. Icon aus dem Netz bei fehlendem oder totem Anbieter (`resolveKnownIcon` → `accept`);
/// 4. Aufwärtswechsel nach dem Anbieterbild (`follow(.loadIcon)`);
/// 5. Anbieter-Neuversuch (`follow(.retryProvider)` → W3 mit Schreibfassung);
/// 6. Schreiben in die Ansicht (Laufnummer und Abbruch, `ChannelLogoView`).
/// Ist ein Ergebnis veraltet, beginnt die Entscheidung einmal neu; ein Folgeergebnis wird verworfen.
///
/// **Dieselbe Prüfung vor jedem Start neuer Arbeit nach einem Wartepunkt:** Leserfrage
/// nach dem Anbieterabruf (`resolveIcon`), Icon-Abruf einer gemerkten Wahl (`resolveFromIconChoice`),
/// Icon-Abruf ohne Anbieter nach der Lokalsuche (`resolveKnownIcon`), Aufwärtswechsel und
/// Anbieter-Neuversuch (`follow`). Ein veralteter Auftrag fragt keinen Leser und lädt nichts mehr.
extension ChannelLogoStore {
    private enum ProviderState {
        case missing
        case unavailable
        case loaded(Logo, upscale: CGFloat, judged: Bool)
    }

    private enum IconLoad {
        case loaded(Logo)
        case unavailable
        case cancelled
    }

    /// Was über das Icon einer Anfrage feststeht, sobald seine Adresse gelesen ist.
    private struct IconContext {
        let key: EPGIconKey
        let url: URL
        let choiceKey: IconChoiceKey?
        let epoch: IconEpoch
        let entryVersion: UInt64
    }

    /// Ergebnis eines Durchgangs: entschieden, oder ein Wartepunkt hat den Stand überholt.
    private enum Pass {
        case decided(LogoResolution)
        case stale
    }

    /// So oft beginnt eine Entscheidung neu, wenn ein Wartepunkt sie überholt hat; danach gilt der
    /// Anbieterweg allein.
    private static let maxResolvePasses = 2

    /// Entscheidet und lädt für eine Anfrage. Ohne Icon-Weg wörtlich der bisherige Ablauf.
    func resolve(_ request: LogoRequest) async -> LogoResolution {
        await resolveProved(request).resolution
    }

    /// **Die Entscheidung samt Nachweis** (B-905 PR 5d, Z I3): Der Nachweis ist die Epoche, unter der das Urteil fiel
    /// (`nil` auf dem Altweg ohne Icon). Wer das Ergebnis später anzeigt, fragt unmittelbar davor `admits(_:)` — eine
    /// Veröffentlichung nach der Entscheidung im Store, aber vor der Zuweisung in der Ansicht macht den Nachweis ungültig.
    func resolveProved(_ request: LogoRequest) async -> ProvedResolution {
        for _ in 0..<Self.maxResolvePasses {
            // Leser und Epoche je Durchgang frisch und gemeinsam: Ein Leserwechsel erhöht die
            // Epoche, der nächste Durchgang fragt also nie den abgelösten Leser.
            guard let key = request.epgIcon, let reader = iconReader, iconPreheater != nil else {
                return ProvedResolution(resolution: await resolveLegacy(request), proof: nil)
            }
            let epoch = iconEpoch
            switch await resolvePass(key, reader: reader, request: request, epoch: epoch) {
            case let .decided(resolution): return ProvedResolution(resolution: resolution, proof: proof(epoch, key))
            case .stale: if Task.isCancelled { return ProvedResolution(resolution: .cancelled, proof: nil) }
            }
        }
        return ProvedResolution(resolution: await resolveLegacy(request), proof: nil)
    }

    /// Der Nachweis zu einer Entscheidung unter `epoch`: offen mit dem Stand der Quelle des Schlüssels.
    private func proof(_ epoch: IconEpoch, _ key: EPGIconKey) -> IconProof {
        let stand = publicationIsEnforced ? iconSourceReads[key.sourceID].map {
            SourceStand(source: key.sourceID, generation: $0.generation, version: $0.version)
        } : nil
        return IconProof(epoch: epoch, source: stand)
    }

    /// Hat sich seit der Entscheidung im Store (Nachweis `proof`) etwas geändert? Geschlossen nur die Veröffentlichung wie auf
    /// `release/2.0`; offen auch eine zugestellte Invalidierung und der Stand der Quelle (ein Fassungswechsel räumt die Merker
    /// der Quelle, ohne eine Epoche zu ändern). Ohne Nachweis immer `true`.
    func admits(_ proof: IconProof?) -> Bool {
        guard let proof else { return true }
        guard proof.epoch.published == publicationEpoch() else { return false }
        guard publicationIsEnforced else { return true }
        guard proof.epoch.local == iconLocalEpoch else { return false }
        guard let stand = proof.source else { return true }
        let current = iconSourceReads[stand.source]
        return current?.generation == stand.generation && current?.version == stand.version
    }

    /// So oft entscheidet die Ansicht neu, wenn ihr Nachweis vor der Zuweisung veraltet ist; danach gilt der Anbieterweg.
    private static let maxDisplayRedecisions = 2

    /// **Der Ablauf einer Logo-Ansicht bis zur Zuweisung** (B-905 PR 5d, Z I3/I4): Entscheiden, dann die eine
    /// Annahme — Laufnummer, Abbruch und Nachweis gemeinsam, ohne `await` vor dem Schreiben. `write` ist die einzige
    /// Schreibfunktion der Ansicht. Ein veralteter Nachweis (Veröffentlichung nach der Entscheidung) schreibt nichts und
    /// entscheidet höchstens zweimal neu; danach gilt der Anbieterweg allein.
    func runDisplay(
        _ request: LogoRequest, runs: ChannelLogoRuns, run: UInt64, write: (DisplayWrite) -> Void
    ) async {
        var redecisions = 0
        while true {
            let proved = redecisions > Self.maxDisplayRedecisions
                ? ProvedResolution(resolution: await resolveLegacy(request), proof: nil)
                : await resolveProved(request)
            beforeDisplayCommitForTesting?()
            guard runs.isCurrent(run), !Task.isCancelled else { return }
            guard admits(proved.proof) else {
                redecisions += 1
                continue
            }
            switch proved.resolution {
            case let .show(logo, origin, followUp):
                write(.show(logo, origin))
                guard let followUp else { return }
                let upgrade = await follow(followUp, for: request)
                beforeDisplayCommitForTesting?()
                guard let upgrade, runs.isCurrent(run), !Task.isCancelled, admits(proved.proof) else { return }
                write(.upgrade(upgrade))
            case .fallback:
                write(.fail)
            case .cancelled:
                break
            }
            return
        }
    }

    private func resolvePass(
        _ key: EPGIconKey, reader: IconReader, request: LogoRequest, epoch: IconEpoch
    ) async -> Pass {
        if let fromChoice = await resolveFromIconChoice(request, epoch: epoch) { return fromChoice }
        // Ein lokaler Anbieter-Gewinner und der feste Ersatz stehen sofort. Ein lokaler
        // Icon-Gewinner läuft dagegen durch dieselbe Wahlbehandlung wie ein geladener (W2).
        switch decideLocally(request) {
        case let .logo(logo, .provider): return .decided(.show(logo, .provider, followUp: nil))
        case .fallback: return .decided(.fallback)
        case .logo(_, .icon), .pending, .provisional: break
        }
        guard let provider = await providerState(request) else { return .decided(.cancelled) }
        if case let .loaded(logo, providerUpscale, judged) = provider {
            // Eine nachsichtig gelieferte kleinere Fassung (Verdrängung) zählt als „reicht“.
            let suffices = !judged || !ChannelLogoChoice.needsIcon(.loaded(upscale: providerUpscale))
            let stays = request.choiceKey().flatMap { validChoice(for: $0) }?.kind == .providerStays
            if suffices || stays { return .decided(.show(logo, .provider, followUp: nil)) }
        }
        // Bewusst (Nutzerentscheid 2026-12-01): Ein eben erst geladenes, zu kleines
        // Anbieterlogo wartet noch auf die Icon-Adresse (Bündelfenster plus Lesung). Das fällt in die
        // Ladezeit und erspart den Bildwechsel, wenn das Icon schon lokal liegt. Sofort steht nur ein
        // Anbieterlogo, das schon im Speicher lag (`.provisional`).
        return await resolveIcon(key, reader: reader, provider: provider, request: request, epoch: epoch)
    }

    /// Sichtregeln 5 und 6: Eine gemerkte Icon-Wahl zeigt beim Wiedererscheinen das Icon, ohne erst
    /// den Anbieter zu laden — aus Speicher, Platte oder notfalls aus dem Netz, gleich ob die Wahl
    /// „zu klein“ oder „Anbieter tot“ war. Den Anbieter-Neuversuch plant nur die Ausfallwahl.
    /// `nil` = weiter auf dem normalen Weg (das Icon ist nicht mehr zu haben).
    private func resolveFromIconChoice(_ request: LogoRequest, epoch: IconEpoch) async -> Pass? {
        guard let choiceKey = request.choiceKey(), let choice = validChoice(for: choiceKey),
              case let .icon(iconURL, cause) = choice.kind
        else { return nil }
        // Weg 1: Nach jedem Wartepunkt muss die gelesene Wahl noch genau dieselbe sein
        // (Schreibfassung, Epoche) — vor einem weiteren Abruf, vor dem Rückfall und vor der Anzeige.
        let stillChosen = { epoch == self.iconEpoch && self.validChoice(for: choiceKey) == choice }
        var iconLogo = await localIcon(iconURL, request)
        if Task.isCancelled { return .decided(.cancelled) }
        if iconLogo == nil {
            guard stillChosen() else { return .stale }
            if case let .loaded(loaded) = await loadIcon(iconURL, request) { iconLogo = loaded }
            if Task.isCancelled { return .decided(.cancelled) }
        }
        guard stillChosen() else { return .stale }
        guard let iconLogo else { return nil }
        let retry = cause == .providerUnavailable && !isKnownUnavailable(choiceKey.provider)
        return .decided(.show(
            iconLogo, .icon, followUp: retry ? .retryProvider(choiceKey, expected: choice, epoch: epoch) : nil
        ))
    }

    /// Das Anbieterlogo fehlt, ist tot oder deutlich zu klein: Icon-Adresse lesen und entscheiden.
    private func resolveIcon(
        _ key: EPGIconKey, reader: IconReader, provider: ProviderState, request: LogoRequest, epoch: IconEpoch
    ) async -> Pass {
        // Aus dem Merker, sonst eine Frage an den Leser — W1 direkt danach, ein Abbruch schreibt nichts.
        // Ist der Stand während des Anbieterabrufs überholt (Leserwechsel,
        // Invalidierung), startet dieser Durchgang weder eine Leserfrage noch die lokale Suche —
        // gleich, ob die Adresse gemerkt ist. Die Prüfungen beim Rücklauf bleiben.
        guard epoch == iconEpoch else { return .stale }
        if currentEntry(for: key) == nil {
            let answer = await reader(key)
            if Task.isCancelled { return .decided(.cancelled) }
            ingest(answer, for: key, askedEpoch: epoch)
            if epoch != iconEpoch { return .stale }
        }
        guard let entry = currentEntry(for: key), let iconURL = entry.address, iconURL != request.url else {
            return .decided(Self.providerOrFallback(provider))
        }
        let context = IconContext(
            key: key, url: iconURL, choiceKey: request.choiceKey(), epoch: epoch, entryVersion: entry.version
        )
        return await resolveKnownIcon(context, provider: provider, request: request)
    }

    /// Die Icon-Adresse steht fest und ist eine andere als die des Anbieters.
    private func resolveKnownIcon(
        _ context: IconContext, provider: ProviderState, request: LogoRequest
    ) async -> Pass {
        // Sichtregel 1: Liegt das Icon lokal, erscheint sofort der Gewinner (Weg 2).
        if let iconLogo = await localIcon(context.url, request) {
            return accept(iconLogo, context, against: provider, request: request)
        }
        if Task.isCancelled { return .decided(.cancelled) }
        guard isCurrent(context) else { return .stale }

        switch provider {
        case let .loaded(logo, providerUpscale, _):
            // Sichtregel 2: Der Anbieter steht sofort, das Icon lädt danach.
            guard let choiceKey = context.choiceKey else { return .decided(.show(logo, .provider, followUp: nil)) }
            return .decided(.show(logo, .provider, followUp: .loadIcon(IconCandidate(
                url: context.url, choiceKey: choiceKey, providerUpscale: providerUpscale,
                epoch: context.epoch, entryVersion: context.entryVersion
            ))))
        case .missing, .unavailable:
            break
        }
        switch await loadIcon(context.url, request) {
        case let .loaded(iconLogo): return accept(iconLogo, context, against: provider, request: request) // Weg 3
        case .unavailable: return isCurrent(context) ? .decided(.fallback) : .stale
        case .cancelled: return .decided(.cancelled)
        }
    }

    /// Arbeit nach dem ersten Bild. Nicht-`nil` heißt: der eine Aufwärtswechsel (Sichtregel 3).
    func follow(_ followUp: LogoFollowUp, for request: LogoRequest) async -> Logo? {
        switch followUp {
        case let .loadIcon(candidate):
            // Ein inzwischen ersetzter Auftrag startet keinen Abruf mehr.
            guard isCurrent(epoch: candidate.epoch, key: candidate.choiceKey.icon, entryVersion: candidate.entryVersion)
            else { return nil }
            guard case let .loaded(iconLogo) = await loadIcon(candidate.url, request), !Task.isCancelled,
                  // Weg 4: Ein inzwischen ersetztes Icon wird weder gemerkt noch gezeigt.
                  isCurrent(epoch: candidate.epoch, key: candidate.choiceKey.icon, entryVersion: candidate.entryVersion)
            else { return nil }
            let wins = ChannelLogoChoice.verdict(
                provider: .loaded(upscale: candidate.providerUpscale),
                icon: .loaded(upscale: upscale(iconLogo, in: request))
            ) == .icon
            remember(wins ? .icon(candidate.url, cause: .tooSmall) : .providerStays,
                     for: candidate.choiceKey, epoch: candidate.epoch, entryVersion: candidate.entryVersion)
            return wins ? iconLogo : nil
        case let .retryProvider(choiceKey, expected, epoch):
            // Sichtregel 4/6: Das Ergebnis ändert nur den Merker, nie die stehende Kachel (Weg 5).
            // Ist die Wahl schon ersetzt, gibt es nichts mehr zu prüfen.
            guard epoch == iconEpoch, iconChoices[choiceKey] == expected else { return nil }
            let result = await preheater.prefetch(url: choiceKey.provider, requiredPixelSize: request.requiredPixelSize)
            if case .loaded = result, !Task.isCancelled {
                forget(choiceKey, expected: expected, epoch: epoch)
            }
            return nil
        }
    }

    // MARK: Bausteine

    private func isCurrent(_ context: IconContext) -> Bool {
        isCurrent(epoch: context.epoch, key: context.key, entryVersion: context.entryVersion)
    }

    private func isCurrent(epoch: IconEpoch, key: EPGIconKey, entryVersion: UInt64) -> Bool {
        epoch == iconEpoch && currentEntry(for: key)?.version == entryVersion
    }

    private static func providerOrFallback(_ provider: ProviderState) -> LogoResolution {
        if case let .loaded(logo, _, _) = provider { return .show(logo, .provider, followUp: nil) }
        return .fallback
    }

    private func resolveLegacy(_ request: LogoRequest) async -> LogoResolution {
        guard let url = request.url else { return .fallback }
        if let cached = cachedLogo(for: url, requiredPixelSize: request.requiredPixelSize) {
            return .show(cached, .provider, followUp: nil)
        }
        if isKnownUnavailable(url) { return .fallback }
        switch await load(url: url, requiredPixelSize: request.requiredPixelSize) {
        case let .loaded(logo): return .show(logo, .provider, followUp: nil)
        case .unavailable: return .fallback
        case .cancelled: return .cancelled
        }
    }

    /// `nil` = abgebrochen.
    private func providerState(_ request: LogoRequest) async -> ProviderState? {
        guard let url = request.url else { return .missing }
        if isKnownUnavailable(url) { return .unavailable }
        switch await load(url: url, requiredPixelSize: request.requiredPixelSize) {
        case let .loaded(logo):
            if Task.isCancelled { return nil }
            let judged = cachedLogo(for: url, requiredPixelSize: request.requiredPixelSize) != nil
            return .loaded(logo, upscale: upscale(logo, in: request), judged: judged)
        case .unavailable: return .unavailable
        case .cancelled: return nil
        }
    }

    /// Urteil mit vorliegendem Icon: zuerst die Gültigkeit, dann W2, dann das sichtbare Ergebnis.
    private func accept(
        _ iconLogo: Logo, _ context: IconContext, against provider: ProviderState, request: LogoRequest
    ) -> Pass {
        if Task.isCancelled { return .decided(.cancelled) }
        guard isCurrent(context) else { return .stale }
        switch provider {
        case .missing:
            return .decided(.show(iconLogo, .icon, followUp: nil))
        case .unavailable:
            if let choiceKey = context.choiceKey {
                remember(.icon(context.url, cause: .providerUnavailable),
                         for: choiceKey, epoch: context.epoch, entryVersion: context.entryVersion)
            }
            return .decided(.show(iconLogo, .icon, followUp: nil))
        case let .loaded(providerLogo, providerUpscale, _):
            let wins = ChannelLogoChoice.verdict(
                provider: .loaded(upscale: providerUpscale), icon: .loaded(upscale: upscale(iconLogo, in: request))
            ) == .icon
            if let choiceKey = context.choiceKey {
                remember(wins ? .icon(context.url, cause: .tooSmall) : .providerStays,
                         for: choiceKey, epoch: context.epoch, entryVersion: context.entryVersion)
            }
            return .decided(wins ? .show(iconLogo, .icon, followUp: nil) : .show(providerLogo, .provider, followUp: nil))
        }
    }

    /// Icon aus Arbeitsspeicher oder Platte — nie aus dem Netz. Die Platte wird erst nach der
    /// Adressprüfung und der Prüfung der Quellabmessungen dekodiert (`iconFromDisk`).
    private func localIcon(_ url: URL, _ request: LogoRequest) async -> Logo? {
        let pixels = request.requiredPixelSize
        if let cached = cachedLogo(for: url, requiredPixelSize: pixels) { return cached }
        guard iconPreheater != nil, EPGIconByteLoader.isClean(url) else { return nil }
        // Bild schon im Speicher, nur der Kachelton fehlt noch (Laden über einen anderen Weg).
        if PosterImageCache.shared.image(for: url, minimumPixelSize: pixels) != nil {
            return await logoFromCache(url, pixels)
        }
        return await iconFromDisk(url, pixels)
    }

    /// **Der Plattenweg der Icons:** einmal lesen, Kopf prüfen, **genau diese Bytes** dekodieren
    /// (der gemeinsame Plattenweg des Preheaters läse die Datei für das Dekodieren
    /// erneut). Zu große Bilder bleiben liegen und werden nie dekodiert; unlesbare oder
    /// undekodierbare Dateien werden entfernt, sofern sie noch dieselben sind — dann lädt der
    /// Netzweg neu.
    private func iconFromDisk(_ url: URL, _ pixels: Int) async -> Logo? {
        guard let iconDiskStore, let data = await iconDiskStore.data(for: url), !Task.isCancelled else { return nil }
        switch EPGIconByteLoader.dimensionCheck(data) {
        case .acceptable: break
        case .oversized: return nil
        case .unreadable:
            _ = await iconDiskStore.remove(url, ifMatching: data)
            return nil
        }
        let decoded = await Task.detached(priority: .utility) {
            decodePosterImage(data: data, maxPixelSize: max(1, pixels))
        }.value
        guard let decoded else {
            _ = await iconDiskStore.remove(url, ifMatching: data)
            return nil
        }
        if Task.isCancelled { return nil }
        PosterImageCache.shared.store(
            decoded.cgImage, for: url, requestedPixelSize: pixels, sourcePixelSize: decoded.sourcePixelSize
        )
        return await logoFromCache(url, pixels)
    }

    private func loadIcon(_ url: URL, _ request: LogoRequest) async -> IconLoad {
        let pixels = request.requiredPixelSize
        if let cached = cachedLogo(for: url, requiredPixelSize: pixels) { return .loaded(cached) }
        // Der Icon-Preheater hat keine Platte: Er lädt nur übers Netz, und der Lader prüft dort die
        // Abmessungen derselben Bytes, die danach dekodiert werden.
        guard let iconPreheater, EPGIconByteLoader.isClean(url) else { return .unavailable }
        switch await iconPreheater.prefetch(url: url, requiredPixelSize: pixels) {
        case .loaded:
            if Task.isCancelled { return .cancelled }
            guard let logo = await logoFromCache(url, pixels) else {
                return Task.isCancelled ? .cancelled : .unavailable
            }
            return .loaded(logo)
        case .terminalFailure: return .unavailable
        case .cancelled: return .cancelled
        }
    }

    private func logoFromCache(_ url: URL, _ pixels: Int) async -> Logo? {
        guard let image = PosterImageCache.shared.image(for: url, minimumPixelSize: pixels)
            ?? PosterImageCache.shared.image(for: url)
        else { return nil }
        let tone = await tone(for: url, image: image)
        if Task.isCancelled { return nil }
        return Logo(image: image, tone: tone)
    }
}
