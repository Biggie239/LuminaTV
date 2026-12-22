import Foundation
import IPTVModels

/// Was beim Ablegen der Trend-Datei schiefgehen kann. Bewusst ohne Ursachentext (Muster
/// `DiagnosticReportStoreError`) — der Aufrufer entscheidet, wie still er damit umgeht (die
/// Startseite zeigt bei einem Schreibfehler einfach keine Trend-Reihen, kein Fehlerdialog).
public struct TrendingListFileStoreError: Error, Sendable, Equatable {
    public init() {}
}

/// Die Marke eines Schreibauftrags (`TrendingListFileStore.currentTicket()`). Sie wird vor dem Abruf
/// geholt und beim Schreiben unverändert durchgereicht (B-827, Muster `TrendingMatchWriteTicket`).
public struct TrendingListWriteTicket: Sendable, Equatable {
    fileprivate let value: Int
}

/// Das Ticket stammt aus der Zeit vor einem App-Reset (`invalidateTickets()`).
public struct TrendingListTicketRevoked: Error, Sendable, Equatable {
    public init() {}
}

/// Ablage der Trendliste (B-780; seit B-902 PR 6 die TMDB-Wochenlisten) unter `Application Support/TrendingList/` (tvOS: `Caches/TrendingList/`), außerhalb
/// von CloudKit (Architekturregel 3) — Muster `DiagnosticReportStore`/`TopShelfStageWriter`: das
/// Wurzelverzeichnis wird injiziert statt `FileManager` direkt zu befragen, atomar geschrieben,
/// jeder Lesefehler endet in `nil` statt in einem Wurf (eine kaputte Zwischenspeicher-Datei ist
/// kein Grund, die Startseite zu blockieren).
public actor TrendingListFileStore {
    public static let directoryName = "TrendingList"
    /// **Versioniert** (B-902, PR 6): Die Datei trägt die TMDB-Wochenlisten in der Inhaltssprache. Der
    /// Name ist neu — weder `trending-week.json` (den löscht `removeLegacyLists` bei jedem Start; ein
    /// Wert darunter ginge verloren) noch `popular-tvdb-v1.json` (TheTVDB). Wer die Form ändert, hebt
    /// die Zahl.
    public static let fileName = "trending-tmdb-v1.json"
    /// Die Datei der TMDB-Wochenliste von Version 1.1 — wird nur noch gelöscht, nie gelesen.
    public static let legacyFileName = "trending-week.json"
    /// Die Datei der TheTVDB-Beliebtheitsliste (Versionen 1.2 bis 1.4) — wird nur noch gelöscht.
    public static let legacyTVDBFileName = "popular-tvdb-v1.json"

    /// Öffentlich für den Reset (Plan, Abschnitt „Wo lebt die Trendliste?"): Der Ordner wird in
    /// `AppResetController.buildEngine` als weitere Wurzel registriert (PR 3).
    public nonisolated let directoryURL: URL
    private let fileURL: URL
    private var ticketCount = 0

    public init(directoryURL: URL) {
        self.directoryURL = directoryURL
        self.fileURL = directoryURL.appending(path: Self.fileName)
    }

    /// iOS/iPadOS: Application Support. **tvOS: Caches** (B-826, Gerätetest 2026-10-17): Auf dem
    /// Apple TV landete die Liste nie dauerhaft auf der Platte — im App-Container fehlte sie, der
    /// Abgleich daneben unter Caches lag dagegen da. Nach einem Neustart gab es deshalb keine Liste,
    /// und der Abrufstempel („heute schon erfolgreich") verhinderte den Neuabruf bis zum nächsten
    /// Tag. Dieselbe Plattformwahl wie `CatalogHeroFileStore` und `TrendingMatchFileStore`; wird der
    /// Zwischenspeicher vom System geleert, kostet das nur einen Abruf. Ist das Verzeichnis nicht
    /// auflösbar, ist das ein Plattformfehler (Muster `DiagnosticReportStore.productionDirectoryURL`).
    public static func productionDirectoryURL(fileManager: FileManager = .default) throws -> URL {
        #if os(tvOS)
        let base = FileManager.SearchPathDirectory.cachesDirectory
        #else
        let base = FileManager.SearchPathDirectory.applicationSupportDirectory
        #endif
        guard let root = fileManager.urls(for: base, in: .userDomainMask).first
        else {
            throw TrendingListFileStoreError()
        }
        return root.appending(path: directoryName, directoryHint: .isDirectory)
    }

    /// Liefert die gespeicherte Liste, sofern sie zur verlangten Inhaltssprache passt und nicht
    /// älter als `displayMaxAge` ist (Standard 28 Tage, B-826 E1: eine abgelaufene Liste bleibt
    /// anzeigbar, bis ein Neuabruf gelingt; ob einer fällig ist, entscheidet `isValid`). Jeder Defekt — fehlende Datei,
    /// unlesbares JSON, andere Sprache, abgelaufen — endet in `nil`, nie in einem Wurf.
    /// Das Alter muss dabei nichtnegativ sein: Ein `fetchedAt` in der Zukunft (falsche Gerätezeit,
    /// beschädigte Datei) darf die Liste nicht unbegrenzt gültig halten, weil eine negative
    /// Differenz sonst jeden Altersvergleich besteht.
    public func read(
        contentLanguage: String, now: Date = Date(),
        displayMaxAge: TimeInterval = TrendingWeekSnapshot.displayMaxAge
    ) -> TrendingWeekSnapshot? {
        guard let data = try? Data(contentsOf: fileURL),
              let snapshot = try? Self.makeDecoder().decode(TrendingWeekSnapshot.self, from: data),
              // Sprache UND Alter entscheidet ausschliesslich `TrendingWeekSnapshot.isDisplayable`
              // — dieselbe Regel gilt fuer den App-seitigen Zwischenspeicher im Arbeitsspeicher,
              // sonst laufen beide Antworten auseinander.
              snapshot.isDisplayable(for: contentLanguage, now: now, maxAge: displayMaxAge)
        else { return nil }
        return snapshot
    }

    /// Die Marke für einen Abruf. **Vor dem Abruf holen:** Ein erst beim Schreiben geholtes Ticket
    /// sähe den Reset schon als Vergangenheit.
    public func currentTicket() -> TrendingListWriteTicket {
        TrendingListWriteTicket(value: ticketCount)
    }

    /// Macht alle bisher ausgegebenen Tickets dauerhaft ungültig (App-Reset). Der Actor ist seriell
    /// und `write` hat kein `await`: Ein bereits laufendes Schreiben ist fertig, bevor diese Methode
    /// zurückkehrt; jedes Schreiben mit altem Ticket wird danach abgelehnt.
    public func invalidateTickets() {
        ticketCount += 1
    }

    /// Schreibt atomar — derselbe Grund wie bei `TopShelfStageWriter`: ein gleichzeitiger Leser
    /// darf nie ein Fragment sehen. Der Ordner wird bei Bedarf angelegt.
    ///
    /// **Sperren an der Schreibgrenze (B-827):** `ActivityQuiesced`, solange ein App-Reset läuft
    /// (`ResetGate`), und `TrendingListTicketRevoked`, wenn ein übergebenes Ticket aus der Zeit vor
    /// einem Reset stammt. Ohne Ticket (Fixtures, Tests) greift nur die Reset-Sperre.
    public func write(_ snapshot: TrendingWeekSnapshot, ticket: TrendingListWriteTicket? = nil) throws {
        if let ticket, ticket.value != ticketCount { throw TrendingListTicketRevoked() }
        try ResetGate.allowOrThrow()
        do {
            try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            let data = try Self.makeEncoder().encode(snapshot)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            throw TrendingListFileStoreError()
        }
    }

    /// Löscht die Listen-Dateien früherer Fassungen (Aufruf bei jedem Start): die TMDB-Wochenliste
    /// von 1.1 (`legacyFileName`) und die TheTVDB-Beliebtheitsliste (`legacyTVDBFileName`).
    /// Idempotent: Fehlt eine Datei, passiert nichts. Berührt **nur** diese beiden Namen — weder die
    /// aktuelle Datei noch das Verzeichnis noch Nachbardateien. Ein Fehler beim Löschen bleibt still;
    /// die Dateien werden ohnehin nirgends gelesen.
    public func removeLegacyLists() {
        for name in [Self.legacyFileName, Self.legacyTVDBFileName] {
            try? FileManager.default.removeItem(at: directoryURL.appending(path: name))
        }
    }

    private static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
