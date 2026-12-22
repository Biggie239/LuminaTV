import Foundation
import SwiftData
import IPTVModels
import os

/// Dieselbe Kategorie-Konvention wie `SourceImporter`; protokolliert werden ausschließlich
/// Anzahlen und Quellenkennungen (ADR 0002).
private let favoriteMigrationLogger = Log.favoriteMigration

/// B-590: Schreibt gespeicherte **Episoden**-Favoriten einmalig in die kanonische **Serien**-Form um.
///
/// **Warum überhaupt.** Solche Zeilen konnten nur über die alte, ungruppierte Suche entstehen
/// (B-585 hat sie abgeschafft). Der erste Anlauf faltete sie rein in der ANZEIGE — und scheiterte,
/// weil die gespeicherte Zeile weiterhin eine Folge war (`seriesKey == nil`): Jede Stelle, die den
/// gespeicherten Zustand liest, widersprach dem Gezeigten. Vier solcher Stellen kamen
/// nacheinander ans Licht (Grid-Aufbau, Entfernen, Identitätsvergleich, Stern auf der
/// Serienseite). Produktentscheid des Users: die Zeile selbst umschreiben. Danach greifen alle
/// vier von allein richtig — dieser Migration steht KEINE einzige UI-Änderung gegenüber.
///
/// **Bewusst OHNE Versionsstempel** (anders als `CachedSeriesDerivation`/`SeriesDirectoryHeal`).
/// Ein „schon gelaufen"-Stempel würde schaden: CloudKit kann Alt-Zeilen von anderen Geräten
/// jederzeit SPÄTER anliefern, und die würden dann dauerhaft übersehen. Stattdessen erkennt die
/// Migration ihre Kandidaten an der Zeile selbst und ist damit von Natur aus wiederholbar.
///
/// **Eine umgeschriebene Zeile bleibt auffindbar** (B-614, korrigiert eine frühere Zusage an
/// dieser Stelle): Sie hebt die Herkunfts-Stream-ID in `migratedFromStreamID` auf und wird erneut
/// betrachtet, solange sie sich anders auflöst als gespeichert. Das ist nötig, weil sich die
/// Serien-Identität über die Zeit ändern kann — eine umbenannte Anbieter-Gruppe genügt — und die
/// Zeile sonst dauerhaft ins Leere zeigte. Der Preis ist ein Batch-Lookup über die bereits
/// migrierten Zeilen je Lauf statt nur über die verbliebenen Alt-Zeilen; die Menge ist klein, denn
/// solche Zeilen konnten nur über die abgeschaffte ungruppierte Suche entstehen.
///
/// **Migration und Favoriten-Schreiber teilen das Tor** (B-908 P5b-M): Beide Stufen laufen im
/// Nutzerdatentor der Quelle (`SourceWriteGate.syncedUserData`), wie `toggle`/`toggleSeries` und
/// die Titelmutation. Eine Mitgliedszeile kann damit nicht mitten in einer Titelmutation auf einen
/// anderen Anker umgeschrieben werden. Das gilt für Schreiber dieses Prozesses; die
/// CloudKit-Zustellung schreibt am Tor vorbei und ist davon nicht erfasst.
extension FavoriteRepository {
    /// Migriert die Alt-Zeilen EINER Quelle und liefert deren Anzahl (für Tests und Protokoll).
    ///
    /// **Erkennung:** `kind == .series` plus entweder `seriesKey == nil` und gefüllte
    /// `channelStreamID` (Alt-Zeile) oder ein gesetzter `migratedFromStreamID` (schon einmal
    /// umgeschrieben, siehe unten). Xtream-
    /// Serienfavoriten haben dieselbe Form — unterschieden wird nicht über die Quellenart, sondern
    /// über die Auflösung: Eine M3U-Episode trägt seit B-425 einen `seriesKey` am `CachedChannel`,
    /// eine Xtream-Serienzeile nicht. Damit diskriminiert der Lookup von selbst, und es braucht
    /// keinen `Source.kind`-Zugriff.
    ///
    /// **Schreibweise:** die bestehende Zeile AN ORT UND STELLE ergänzen — nicht neu anlegen und
    /// alt löschen. Bei zwei gleichzeitig migrierenden Geräten schreiben beide dieselben Werte in
    /// denselben CloudKit-Record und laufen zusammen; Anlegen-und-Löschen erzeugte zwei Records
    /// plus konkurrierende Tombstones. `addedAt` bleibt unangetastet, damit die Reihenfolge
    /// „zuletzt favorisiert" erhalten bleibt.
    ///
    /// **Es wird nie gelöscht.** Zeilen ohne auflösbare Serie (Folge nicht mehr in der Playlist,
    /// Cache noch leer) bleiben unverändert stehen — unsichtbar wie heute schon, und sie werden
    /// nachgezogen, sobald irgendein Gerät sie auflösen kann (Produktentscheid des Users).
    /// Mehrere gemerkte Folgen derselben Serie ergeben mehrere Zeilen gleicher Identität; das
    /// trägt die bestehende Duplikat-Toleranz (Anzeige dedupliziert, `toggleSeries` räumt alle).
    /// **Der Lauf ist zweistufig** (B-614), und die beiden Stufen haben BEWUSST verschiedene
    /// Auslöser — das ist der Kern und kein Detail:
    ///
    /// 1. **Alt-Zeilen** (`seriesKey == nil`, Stream-ID gefüllt) — diese Funktion hier, angestoßen
    ///    aus dem Lesepfad (Kaltstart, Favoriten-Tab, Startseite). Sie schreibt genau einmal von
    ///    „noch nichts" auf einen Wert; zwei Geräte schreiben dabei denselben Wert.
    /// 2. **Nachziehen bereits umgeschriebener Zeilen** —
    ///    `refreshMigratedSeriesFavorites(sourceID:)`, angestoßen **nur nach einem erfolgreichen
    ///    Import** derselben Quelle.
    ///
    /// **Warum Stufe 2 nicht am Lesepfad hängen darf**: `FavoriteChannel` wandert über
    /// CloudKit, `CachedChannel` ist gerätelokal. Ein lesepfadgetriebenes Nachziehen erklärte jeden
    /// beliebig alten Gerätecache zur Autorität über eine gesyncte Zeile: Gerät A aktualisiert und
    /// schreibt die neue Identität, Gerät B öffnet die Favoriten mit seinem alten Bestand, sieht
    /// eine Abweichung und schreibt die alte zurück — auf A verschwindet der Favorit wieder, und
    /// das bei jedem Bildschirmaufbau erneut. **Am Import verankert kehrt sich das um:** Ändern
    /// darf nur, wer gerade frische Anbieterdaten gesehen hat.
    ///
    /// **Die benannte Restgrenze:** Liefert der Anbieter zwei Geräten dauerhaft Verschiedenes, gibt
    /// es keine eine Wahrheit, und jedes Gerät schreibt bei seinem Import seinen Stand. Das ist
    /// kein Ping-Pong mehr, sondern folgt der letzten Aktualisierung; ein einmalig veralteter
    /// Anbieterstand korrigiert sich beim nächsten Import.
    ///
    /// Die Import-Sperre unten ist eine **Optimierung, kein Korrektheitsanker** — sie erspart das
    /// sinnlose Auflösen gegen einen halb ersetzten Bestand. Ausgesetzt statt abgewartet: Ein
    /// minutenlanger Katalog-Import darf keinen Bildschirmaufbau blockieren; nachgeholt wird beim
    /// nächsten Auslöser.
    @discardableResult
    public func migrateLegacyEpisodeFavorites(sourceID: UUID) async throws -> Int {
        try await withImportGuard(sourceID: sourceID) { candidates, identities in
            var migrated = 0
            for candidate in candidates where candidate.favorite.seriesKey == nil {
                // Erst-Wahl bei mehrdeutiger Auflösung: unverändert gelassen. Hier gibt es noch
                // KEINE Identität, die eine falsche Wahl zerstören könnte — anders als in Stufe 2.
                guard let resolved = identities[candidate.streamID]?.first else { continue }
                candidate.favorite.seriesKey = resolved.key
                candidate.favorite.seriesGroupTitle = resolved.group
                // Rückverweis aufheben, damit diese Zeile später noch auffindbar bleibt.
                candidate.favorite.migratedFromStreamID = candidate.streamID
                // Leeren `channelStreamID` wie `toggleSeries` es anlegt — sonst fände die Zeile
                // über die Stream-ID weiterhin ihren Kanal und erschiene doppelt.
                candidate.favorite.channelStreamID = ""
                migrated += 1
            }
            return migrated
        }
    }

    /// Stufe 2: Zieht bereits umgeschriebene Serienfavoriten auf den aktuellen Bestand nach.
    ///
    /// **Nur unmittelbar nach einem erfolgreichen Import derselben Quelle aufrufen** — die
    /// Begründung steht bei `migrateLegacyEpisodeFavorites`. Ein Aufruf aus einem Lesepfad wäre
    /// nicht bloß unnötig, sondern schädlich.
    ///
    /// **Die Regel bei mehrdeutiger Auflösung:** Eine noch gültige Identität wird nie
    /// überschrieben, und ersetzt wird nur durch eine eindeutige.
    /// - Steht die gespeicherte Identität unter den gefundenen Zeilen → nichts tun. Deckt den
    ///   Playlist-Umbau ab, bei dem dieselbe Folgen-URL in mehreren Gruppen steht.
    /// - Sonst, und alle gefundenen Zeilen tragen dieselbe Identität → nachziehen (der legitime
    ///   Gruppenumzug).
    /// - Sonst (nichts gefunden oder mehrere verschiedene) → nichts tun. Eine willkürliche
    ///   Gruppenwahl in Nutzerdaten wäre schlimmer als ein Favorit, der stehen bleibt; beim
    ///   nächsten Import wird es erneut versucht.
    @discardableResult
    public func refreshMigratedSeriesFavorites(sourceID: UUID) async throws -> Int {
        try await withImportGuard(sourceID: sourceID) { candidates, identities in
            var refreshed = 0
            for candidate in candidates where candidate.favorite.migratedFromStreamID != nil {
                let favorite = candidate.favorite
                guard let resolved = identities[candidate.streamID], !resolved.isEmpty else { continue }
                let current = SeriesIdentityCandidate(
                    key: favorite.seriesKey ?? "", group: favorite.seriesGroupTitle
                )
                guard !resolved.contains(current) else { continue }
                let distinct = Set(resolved)
                guard distinct.count == 1, let target = distinct.first else { continue }
                favorite.seriesKey = target.key
                favorite.seriesGroupTitle = target.group
                refreshed += 1
            }
            return refreshed
        }
    }

    /// Serien-Identität, wie sie am Favoriten gespeichert ist — Gruppe bereits gefaltet, damit
    /// Vergleich und Schreiben dieselbe Form verwenden.
    private struct SeriesIdentityCandidate: Hashable {
        let key: String
        let group: String?
    }

    /// Ein Kandidat samt der Stream-ID, über die er aufgelöst wird — bei Alt-Zeilen die noch
    /// vorhandene `channelStreamID`, bei bereits umgeschriebenen der Rückverweis.
    private struct MigrationCandidate {
        let favorite: FavoriteChannel
        let streamID: String
    }

    /// Gemeinsamer Rahmen beider Stufen: Nutzerdatentor nehmen, dann Kandidaten holen, in EINER
    /// Batch-Abfrage auflösen, unter der Import-Sperre schreiben. Nur die Schreibregel unterscheidet
    /// sich.
    ///
    /// **Das Tor ist die erste Aktion** (B-908 P5b-M, Plan §29.21.3): `SourceWriteGate.syncedUserData`
    /// derselben Quelle, wie bei `toggle`. Migration und jede Titelmutation schließen sich damit
    /// gegenseitig aus. Beide lesen ihre Favoritenzeilen erst im Tor, also nie einen Stand, den der
    /// andere zwischenzeitlich ändert. Alles Bisherige läuft unverändert und **synchron** im Tor
    /// (kein `await` darin): Startprüfung, Probe, Import-Prüfung, Kandidaten, Auflösung, `mayCommit`,
    /// Schreiben, Speichern. Die Import-Sperre bleibt „aussetzen statt abwarten"; neu ist nur das
    /// Warten am Nutzerdatentor. Die Migration meldet sich an keiner Kiste an, kein Halter des Tors
    /// wartet auf sie: keine neue Sperrordnung.
    ///
    /// **Grenze der Aussage:** Das Tor ordnet nur Schreiber dieses Prozesses. Es sagt nichts über die
    /// CloudKit-Zustellung, die ohne Tor schreibt (Plan §29.22 C1).
    private func withImportGuard(
        sourceID: UUID,
        write: ([MigrationCandidate], [String: [SeriesIdentityCandidate]]) -> Int
    ) async throws -> Int {
        try await SourceWriteGate.withExclusiveAccess(sourceID: sourceID, on: .syncedUserData) {
            try guardedMigration(sourceID: sourceID, write: write)
        }
    }

    /// Der bisherige Rahmen, unverändert und synchron. Läuft ausschließlich im Nutzerdatentor.
    private func guardedMigration(
        sourceID: UUID,
        write: ([MigrationCandidate], [String: [SeriesIdentityCandidate]]) -> Int
    ) throws -> Int {
        // 0 heißt „nicht geschrieben", nicht „fertig migriert". Der Reset löscht Favoriten.
        guard ActivityQuiesce.current.mayStart() else { return 0 }
        FavoriteMigrationResetProbe.afterStartCheck?()
        guard !ImportActivityRegistry.shared.isImporting(sourceID: sourceID) else { return 0 }
        let token = ImportActivityRegistry.shared.beginScan(sourceID: sourceID)

        let candidates = try migrationCandidates(sourceID: sourceID)
        guard !candidates.isEmpty else { return 0 }

        // Eine Batch-Abfrage statt einer Punktabfrage je Favorit (Muster `FavoriteChannelLookup`).
        // ALLE Treffer je Stream-ID, nicht nur der erste: Dieselbe Folgen-URL kann in mehreren
        // Gruppen stehen, und Stufe 2 muss die Mehrdeutigkeit sehen können.
        // Datenmigration, kein Anzeigeweg: kein Sperrort. B-876 PR 8 entscheidet das ausdrücklich: Die
        // Migration schreibt nur die Serienidentität in vorhandene Favoriten-Zeilen und zeigt oder
        // liefert nichts aus; was davon sichtbar wird, geht durch die gesperrten Lesewege der Favoriten
        // (`lockedFavoriteChannels`). Mit Sperre würde sie Favoriten gesperrter Kategorien nie migrieren.
        let channels = (try? CachedChannelLookup.channels(
            in: modelContext,
            streamIDs: candidates.map(\.streamID),
            sourceID: sourceID,
            kind: .series,
            locks: .off
        )) ?? []
        var identities: [String: [SeriesIdentityCandidate]] = [:]
        for channel in channels {
            guard let key = channel.seriesKey, !key.isEmpty else { continue }
            identities[channel.streamID, default: []].append(
                SeriesIdentityCandidate(key: key, group: Self.foldedSeriesGroup(channel.groupTitle))
            )
        }

        // Optimierung, kein Korrektheitsanker (siehe oben). Ein Import, der komplett zwischen
        // Beginn und hier lag, ist nicht mehr „aktiv" — die Epoche erkennt ihn rückwirkend.
        guard ImportActivityRegistry.shared.mayCommit(token) else { return 0 }

        let written = write(candidates, identities)
        if written > 0 {
            do {
                try modelContext.saveUnlessResetting()
            } catch {
                modelContext.rollback()
                throw error
            }
        }
        return written
    }

    private func migrationCandidates(sourceID: UUID) throws -> [MigrationCandidate] {
        let kindRaw = ChannelKind.series.rawValue
        var descriptor = FetchDescriptor<FavoriteChannel>(
            predicate: #Predicate<FavoriteChannel> {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw
                    && ($0.seriesKey == nil || $0.migratedFromStreamID != nil)
            }
        )
        descriptor.includePendingChanges = false
        return try modelContext.fetch(descriptor).compactMap { favorite in
            // Der Rückverweis gewinnt: Er ist die ursprüngliche Herkunft, `channelStreamID` ist
            // bei einer umgeschriebenen Zeile leer.
            let streamID = favorite.migratedFromStreamID ?? favorite.channelStreamID
            guard !streamID.isEmpty else { return nil }
            return MigrationCandidate(favorite: favorite, streamID: streamID)
        }
    }
}

/// Nur Tests: sitzt zwischen Startprüfung und Speichern, damit die Speichertür
/// unabhängig von der Bequemlichkeitsprüfung belegt werden kann.
enum FavoriteMigrationResetProbe {
    @TaskLocal static var afterStartCheck: (@Sendable () -> Void)?
}

/// Koalesziert die Migration wie `SeriesDirectoryHealCoordinator` die Verzeichnis-Heilung: Der
/// Kaltstart stößt sie fire-and-forget an, bewusst navigierte Bildschirme können sie awaiten und
/// teilen sich dieselbe laufende Task.
///
/// **Reihenfolge ist Pflicht:** erst die Verzeichnis-Heilung, dann die Migration. Auf
/// Bestands-Installationen trägt `CachedChannel.seriesKey` erst nach dem Heal einen Wert — ohne
/// diese Reihenfolge fände die Migration nichts aufzulösen und liefe folgenlos.
///
/// Kein Revisions-Stempel (s. `migrateLegacyEpisodeFavorites`): Die In-Flight-Deduplizierung gilt
/// nur der laufenden Sitzung, damit später eintreffende CloudKit-Zeilen weiterhin erfasst werden.
public actor FavoriteEpisodeMigrationCoordinator {
    public static let shared = FavoriteEpisodeMigrationCoordinator()

    private var inFlight: [UUID: Task<Void, Never>] = [:]

    /// Fire-and-forget für den Kaltstart — blockiert weder Splash noch Tab-Aufbau.
    nonisolated public func schedule(container: ModelContainer, sourceIDs: [UUID]) {
        guard !sourceIDs.isEmpty else { return }
        Task(priority: .utility) {
            await ensureMigrated(container: container, sourceIDs: sourceIDs)
        }
    }

    public func ensureMigrated(container: ModelContainer, sourceIDs: [UUID]) async {
        for sourceID in sourceIDs {
            await ensureMigrated(container: container, sourceID: sourceID)
        }
    }

    public func ensureMigrated(container: ModelContainer, sourceID: UUID) async {
        if let existing = inFlight[sourceID] {
            await existing.value
            return
        }
        let task = Task(priority: .utility) {
            await SeriesDirectoryHealCoordinator.shared.ensureHealed(
                container: container, sourceID: sourceID
            )
            let repository = FavoriteRepository.make(modelContainer: container)
            // Still-tolerant bleibt die Fehlerbehandlung: Favoriten sind Komfort, ein
            // fehlgeschlagener Lauf darf nichts blockieren — beim nächsten Start greift die
            // Migration erneut. **Still heißt aber nicht unsichtbar** (B-685): Stufe 2 in
            // `SourceImporter.refreshSeriesFavorites` protokolliert Anzahl und Fehlschlag seit
            // jeher, Stufe 1 tat es nicht. Ohne diese Zeilen ist ein dauerhaft scheiternder Lauf
            // von einem Lauf ohne Kandidaten nicht zu unterscheiden — genau die Frage, die bei
            // einem Verdacht auf verlorene Favoriten als Erstes aufkommt.
            do {
                let migrated = try await repository.migrateLegacyEpisodeFavorites(
                    sourceID: sourceID
                )
                if migrated > 0 {
                    favoriteMigrationLogger.info(
                        "Episoden-Favoriten migriert: \(migrated, privacy: .public) für Quelle \(sourceID, privacy: .public)"
                    )
                }
            } catch {
                favoriteMigrationLogger.error(
                    "Migration der Episoden-Favoriten fehlgeschlagen für Quelle \(sourceID, privacy: .public)"
                )
            }
        }
        inFlight[sourceID] = task
        await task.value
        inFlight[sourceID] = nil
    }
}
