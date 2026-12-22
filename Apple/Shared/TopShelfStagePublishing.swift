import Foundation
import IPTVMetadata
import IPTVModels
import IPTVSync
import IPTVTopShelf

// Die Abbildung ist bewusst NICHT `#if os(tvOS)`: Das Hosted-Testziel baut mit `SDKROOT =
// iphoneos`, ein tvOS-only-Zweig würde dort nie kompiliert und der Test prüfte nichts
// (dieselbe dokumentierte Falle wie bei `TopShelfLinkRouting`). Nur das Schreiben und der
// `TVServices`-Anstoß weiter unten sind tvOS-only.

/// B-747 PR 2: Aus fertigen Home-Karten werden Bühnen-Einträge — dünner Klebecode, keine
/// zweite Auswahllogik.
///
/// **Warum hier nichts ausgewählt wird.** Welche Titel auf der Bühne stehen, hat die Startseite
/// bereits entschieden: fertig geschaute, aus Weiterschauen entfernte und ausgeblendete Titel
/// sind dort längst raus, Serien sind gebündelt, die Gruppenwahl ist getroffen. Diese Regeln
/// hier zu wiederholen hieße, sie zweimal zu pflegen — und die zweite Kopie wäre die, die
/// niemand mitzieht.
enum TopShelfStageMapping {
    /// Die Adresse, aus der das Bühnenbild entsteht — `nil`, wenn die Karte nicht bühnentauglich
    /// ist. **Die eine Quelle der Wahrheit für „bühnentauglich"**, damit Auswahl (Publisher) und
    /// Abbildung (`entry`) nie auseinanderlaufen. Drei Gründe, alle beabsichtigt:
    ///
    /// - **Kein auflösbares Sprungziel.** Siehe `deepLink(for:)`.
    /// - **Live.** Live-Karten tragen Senderlogos statt Plakate; sie stehen nie auf der Bühne.
    ///   (Bis B-868 saß dieser Riegel in `StagePosterStore.identity`, den der Publisher nicht
    ///   mehr aufruft — er steht deshalb jetzt hier.)
    /// - **Keine parsebare Bildadresse.** Ein Eintrag ohne Bild wird weggelassen statt mit Lücke
    ///   gezeigt — eine Bühne mit Bildlöchern sieht kaputt aus.
    ///
    /// **Die Adresse ist bei offener Freischaltung `card.item.posterURLString`** — dasselbe Bild, das
    /// die Karte in der App zeigt (seit B-902 PR 4b: TMDB vor Anbieter, nach Güte der Zuordnung).
    /// **Bei geschlossener Freischaltung das Anbieter-Cover des Kanals** — das ist nur noch der
    /// Einspeisefall der Tests: Der Publisher liest ab PR 4b `EnrichmentPolicy.standard`. Die Adresse
    /// verlässt die App nie Richtung Bühnen-Datei (I1/I2′): Der `TopShelfImageStore` lädt sie und legt
    /// nur eine lokale Datei ab.
    static func imageSource(for card: HomeCard, policy: EnrichmentPolicy = .standard) -> URL? {
        guard deepLink(for: card.target) != nil,
              let channel = channel(for: card), channel.kind != .live
        else { return nil }
        let roh = policy.allowsArtwork ? card.item.posterURLString : channel.logoURL
        guard let roh, !roh.isEmpty else { return nil }
        return URL(string: roh)
    }

    /// `nil`, wenn die Karte nicht bühnentauglich ist (`imageSource(for:)`) oder keine Bilddatei
    /// vorliegt, oder wenn der Eintrag selbst den Fortschritt ablehnt (außerhalb 0…1).
    static func entry(
        from card: HomeCard,
        section: TopShelfStageEntry.Section,
        imageFile: TopShelfImageFile?,
        policy: EnrichmentPolicy = .standard
    ) -> TopShelfStageEntry? {
        guard imageSource(for: card, policy: policy) != nil,
              let link = deepLink(for: card.target),
              let imageFile
        else { return nil }
        return TopShelfStageEntry(
            section: section,
            title: card.item.title,
            imageFile: imageFile,
            progress: section == .continueWatching ? card.item.watchProgress : nil,
            link: link
        )
    }

    /// **Nur Kanal-Karten bekommen ein Sprungziel.** Der Link wird beim Antippen gegen den
    /// lokalen Kanal-Cache aufgelöst (`ChannelCacheRepository.channelSnapshot`, PR 1) — ein
    /// Ziel, das dort nicht liegt, führte auf der Bühne zu einer Kachel, die beim Klick nichts
    /// tut. Deshalb hier abgelehnt statt dort verworfen:
    ///
    /// - `.episode`: eine Fortschrittszeile ohne Kanal-Datensatz (M3U-Episoden). Der Entscheid
    ///   zum Launch-Umfang nimmt M3U-Episoden ohnehin bewusst aus V1 heraus.
    /// - `.series`: ein Verzeichnis-Snapshot (M3U-Serienfavorit), ebenfalls kein Kanal.
    ///
    /// Xtream-Serien sind davon nicht betroffen — die kommen als `.channel` mit `kind == .series`.
    static func deepLink(for target: HomeCardTarget) -> TopShelfDeepLink? {
        switch target {
        case .channel(let channel):
            // `CachedChannel.sourceID` ist optional. Ohne Quelle laesst sich der Link nicht
            // aufloesen — die Aufloesung sucht ausdruecklich in EINER Quelle (Regel 6).
            guard let sourceID = channel.sourceID else { return nil }
            return TopShelfDeepLink(
                kind: channel.kind, sourceID: sourceID, streamID: channel.streamID
            )
        case .episode, .series:
            return nil
        // B-780 PR 3: Trend-Karten stehen nie auf der Bühne (Negativliste) — `publishTopShelfStage`
        // liest ohnehin nur `discoverRails`, dieser Zweig ist nur für die Exhaustivität nötig.
        case .trending:
            return nil
        }
    }

    /// Eine Karte, die ein Bühnenbild bekommen soll: ihr Sprungziel und die Quelladresse des
    /// Bildes. Nur `Sendable`-Werte — der Publisher reicht sie in die parallelen Ladeläufe.
    struct ImageRequest: Sendable, Equatable {
        let link: TopShelfDeepLink
        let source: URL
    }

    /// Welche Bilder der Publisher besorgen muss: bühnentauglich (`imageSource(for:)`), Dubletten
    /// über das Sprungziel raus (Weiterschauen gewinnt, es steht zuerst), danach je Abschnitt auf
    /// die Kontingente der Datei gedeckelt. **Der Deckel steht VOR dem Laden**, damit nie mehr
    /// Bilder geholt werden, als die Datei aufnimmt — und getrennt je Abschnitt, damit eine lange
    /// Weiterschauen-Reihe „Entdecken" nicht verhungern lässt.
    ///
    /// **B-908 P6-5-2a:** `titleIdentity` (Vorgabe leer = wörtlich der heutige Weg) entdoppelt zusätzlich über die
    /// Titel-Identität: Ein Titel steht einmal, Weiterschauen gewinnt.
    static func imageRequests(
        continueCards: [HomeCard], discoverCards: [HomeCard], policy: EnrichmentPolicy = .standard,
        titleIdentity: [TopShelfDeepLink: TitleListIdentity] = [:]
    ) -> [ImageRequest] {
        var gesehen: Set<TopShelfDeepLink> = []
        var gesehenTitel: Set<TitleListIdentity> = []
        func auswahl(_ karten: [HomeCard], limit: Int) -> [ImageRequest] {
            var treffer: [ImageRequest] = []
            for karte in karten where treffer.count < limit {
                guard let source = imageSource(for: karte, policy: policy),
                      let link = deepLink(for: karte.target),
                      gesehen.insert(link).inserted
                else { continue }
                if let titel = titleIdentity[link], !gesehenTitel.insert(titel).inserted { continue }
                treffer.append(ImageRequest(link: link, source: source))
            }
            return treffer
        }
        return auswahl(continueCards, limit: TopShelfStageFile.maxContinueEntries)
            + auswahl(discoverCards, limit: TopShelfStageFile.maxDiscoverEntries)
    }

    /// Weiterschauen zuerst, danach Entdecken. Deckel und Dublettenprüfung stecken im
    /// Datei-Typ, nicht hier — ein zweiter Schreibweg soll sie nicht umgehen können.
    /// `imageFile` liefert zur Karte die inzwischen vorhandene Bilddatei (oder `nil`).
    static func file(
        continueCards: [HomeCard],
        discoverCards: [HomeCard],
        generatedAt: Date,
        policy: EnrichmentPolicy = .standard,
        imageFile: (HomeCard) -> TopShelfImageFile?
    ) -> TopShelfStageFile {
        TopShelfStageFile(
            generatedAt: generatedAt,
            entries: continueCards.compactMap {
                entry(from: $0, section: .continueWatching, imageFile: imageFile($0), policy: policy)
            } + discoverCards.compactMap {
                entry(from: $0, section: .discover, imageFile: imageFile($0), policy: policy)
            }
        )
    }

    /// Der Kanal hinter einer Karte. Dieselbe Fallunterscheidung wie `deepLink(for:)`,
    /// damit Bildauswahl und Sprungziel nie auseinanderlaufen.
    static func channel(for card: HomeCard) -> CachedChannel? {
        guard case .channel(let channel) = card.target else { return nil }
        return channel
    }
}

// MARK: - Nachweis vor dem Schreiben (B-876 PR 7b)

extension TopShelfStageMapping {
    /// Der Nachweis je Quelle und Art: Welche der Kennungen sind unter dem Sperrstand erlaubt?
    typealias LockProof = @Sendable (UUID, ChannelKind, [String], ContentLockSnapshot) async throws -> Set<String>

    /// Was der Nachweis für den Schreiblauf ergibt.
    enum LockOutcome: Equatable {
        /// Diese Datei darf geschrieben werden (ohne greifende Sperre unverändert, sonst gefiltert).
        case write(TopShelfStageFile)
        /// „Alles gesperrt": die Bühne leeren.
        case clear
        /// Der Nachweis ist gescheitert: nichts schreiben, die alte Bühne bleibt.
        case skip
    }

    /// **Der Nachweis unmittelbar vor dem Schreiben.** Die Bühne ist auf dem Apple-TV-Home ohne App und
    /// ohne Sitzung sichtbar und kennt keinen offenen Zustand: Mit PIN ist `locks` immer `.enforced`,
    /// auch bei offener Sitzung (`ParentalControlModel.topShelfLocks`). Jedes Sprungziel der Datei
    /// (höchstens 18) wird in **einer Klammer je Quelle und Art** nachgewiesen; ein Eintrag ohne
    /// Nachweis fällt weg. Scheitert ein Nachweis, wird nichts geschrieben (`.skip`).
    ///
    /// Damit ist **jeder** Lauf der Warteschlange für sich gültig, unabhängig von der Reihenfolge der
    /// Läufe und davon, aus welchem Stand der Startseite die Karten stammen. Ohne greifende Sperre (kein
    /// PIN) kein Aufruf des Nachweises und keine Abfrage.
    static func proven(
        _ file: TopShelfStageFile, locks: ContentLockSnapshot, prove: LockProof
    ) async -> LockOutcome {
        guard locks.isEnforcing else { return .write(file) }
        if case .lockEverything = locks { return .clear }
        struct Group: Hashable {
            let sourceID: UUID
            let kind: ChannelKind
        }
        var idsByGroup: [Group: [String]] = [:]
        for entry in file.entries {
            idsByGroup[Group(sourceID: entry.link.sourceID, kind: entry.link.kind), default: []]
                .append(entry.link.streamID)
        }
        var allowed: [Group: Set<String>] = [:]
        for (group, ids) in idsByGroup {
            guard let proven = try? await prove(group.sourceID, group.kind, ids, locks) else { return .skip }
            allowed[group] = proven
        }
        let kept = file.entries.filter {
            allowed[Group(sourceID: $0.link.sourceID, kind: $0.link.kind)]?.contains($0.link.streamID) == true
        }
        return .write(TopShelfStageFile(generatedAt: file.generatedAt, entries: kept))
    }
}

extension HomeContent {
    /// Schreibt die Bühne aus dem gerade fertig gebauten Stand — der EINE reguläre Schreibweg.
    ///
    /// **Warum ein zweiter Aufruf am Wiedergabe-Ende nicht nötig ist** (der Plan sah ihn in
    /// Entscheid Nr. 5 noch vor): Der Fortschritts-Ticker schreibt während der Wiedergabe alle
    /// zehn Sekunden in `WatchProgress`. Diese Zeilen sind ein `@Query` dieser Ansicht und
    /// stecken über `homeDataChangeID` in `railRebuildTaskID` — jede Fortschrittsänderung baut
    /// die Reihen also ohnehin neu und landet hier. Die Ansicht bleibt dabei am Leben: Der
    /// Player kommt als `fullScreenCover` beziehungsweise als Push über sie, nicht an ihre
    /// Stelle. Der Fall „Film halb geschaut, Home gedrückt" ist damit abgedeckt, ohne einen
    /// zweiten Schreibweg zu bauen, der dieselbe Auswahl noch einmal treffen müsste.
    ///
    /// Auf iOS und iPadOS passiert hier nichts — dort gibt es keine Bühne.
    func publishTopShelfStage() async {
        #if os(tvOS)
        // B-908 P6-5-2a: Der Auftrag entsteht synchron aus dem Stand der Startseite (ohne Betriebsart: die gezeigten
        // Karten wie heute).
        let order = topShelfOrder()
        let container = modelContext.container
        let sourceID = activeSourceID
        let hasCapture = order.capture != nil
        await TopShelfStagePublisher.publish(
            order: order,
            // Erfassung und Marke **von jetzt**, synchron gelesen (kein `await` dazwischen); ohne Betriebsart nie gelesen.
            captureNow: { [parentalControl] in
                hasCapture ? TitleListCapture.fresh(sourceID: sourceID, parentalControl: parentalControl) : nil
            },
            markNow: {
                hasCapture ? sourceID.flatMap { TitleListHiddenMark.fresh(sourceID: $0, in: container.mainContext) } : nil
            },
            // Die Bühne kennt keinen offenen Zustand; gelesen wird erst unmittelbar vor dem Schreiben.
            locks: { [parentalControl] in parentalControl.topShelfLocks },
            prove: { proofSource, kind, ids, locks in
                try await ChannelCacheRepository.make(modelContainer: container).provenStreamIDs(
                    sourceID: proofSource, kind: kind, streamIDs: ids, locks: locks
                )
            }
        )
        #endif
    }
}
