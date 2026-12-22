import Foundation
import SwiftData
import IPTVModels

/// **Welche M3U-Serien im vorhandenen Verzeichnis noch UNBEKANNT sind** (B-726) — die Grundlage,
/// um wirklich neue Serien zu erkennen und zu stempeln. Für bereits bekannte Serien trägt seit
/// B-726 PR 2 ein zweiter, hier nicht behandelter Vergleich (`+SeriesEpisodeMemory.swift`) dazu
/// bei, ob ihr Stempel wegen einer eindeutig neuen Episode nachrückt — Bedeutung des Werts selbst
/// an `CachedSeries.firstSeenAt`.
///
/// **Warum ein eigener Weg neben `firstSeenStamps`.** Der Titel-Stempel der Kanäle beantwortet
/// dieselbe Frage für Filme und trägt das „NEU"-Abzeichen (B-708/B-712), aber er arbeitet auf der
/// Episodenebene und ist deshalb für diese Frage unbezahlbar: Sein Wörterbuch bekommt einen Eintrag
/// pro Episodenname. Gemessen an den beiden Testquellen sind das 134.054 (Testanbieter B) bzw. 407.071
/// (Testanbieter A) Zeilen — beide über seinem Deckel von 100.000, er stempelt dort also gar nicht.
///
/// **Das Serien-VERZEICHNIS beantwortet dieselbe Frage 30-mal billiger.** Es trägt eine Zeile pro
/// Serie statt pro Episode: bei Testanbieter B 4.072 statt 119.152. Der Vergleich „welche Serie stand vorher
/// nicht im Verzeichnis?" braucht damit keinen Deckel, der im Alltag greift — und er lässt den
/// Kanal-Stempel vollständig unangetastet.
///
/// **Die drei Regeln sind wörtlich die von `firstSeenStamps`**, weil es dieselbe Frage ist:
/// Der Vorbestand wird VOR dem ersten Einfügen gelesen (danach verglich sich der neue Bestand mit
/// sich selbst und nichts wäre je neu); ein Wechsel der Playlist macht den Vergleich sinnlos und
/// unterbleibt; und `nil` als Ergebnis heißt „nicht stempeln", nicht „nichts ist neu".
extension ChannelCacheRepository {

    /// Die Erst-Sichtungs-Stempel des **sichtbaren** Serien-Verzeichnisses, nach Serien-Identität
    /// geschlüsselt.
    ///
    /// Der Werttyp ist `Date?` aus demselben Grund wie beim Titel-Stempel: Das Wörterbuch muss
    /// drei Zustände auseinanderhalten — *unbekannt* (Serie fehlt im Vorbestand, wird gestempelt),
    /// *bekannt mit Stempel* (erbt ihn) und *bekannt ohne Stempel* (war vor Beobachtungsbeginn da
    /// und bleibt für immer ungestempelt). Mit einem `Date`-Wert fielen die letzten beiden Fälle
    /// zusammen, und jede Bestandsserie bekäme bei jedem Aktualisieren einen frischen Stempel —
    /// sie stünde also dauerhaft oben.
    ///
    /// `nil` als Rückgabe heißt **nicht stempeln**, mit denselben drei Anlässen wie dort:
    /// kein Fingerabdruck hinterlegt (Erstimport), ein anderer Fingerabdruck (die Quelle zeigt auf
    /// eine andere Playlist — gegen die verglichen wäre alles „neu"), oder zu viele Zeilen.
    /// Die Degradation ist immer „kein Stempel", nie ein falscher: Ohne Stempel sortiert das Raster
    /// genau wie vorher, nach Playlist-Position.
    func seriesFirstSeenStamps(
        sourceID: UUID, playlistIdentity: String?, limit: Int
    ) throws -> [SeriesIdentity: Date?]? {
        guard let playlistIdentity else { return nil }
        // Fingerabdruck und Seriengeneration aus derselben Zeile (B-939, `SourceMetaSelection`).
        guard let zeile = try SourceMetaSelection.selectMetaRow(
            for: .catalog(.series), sourceID: sourceID, in: modelContext
        ), zeile.playlistIdentityDigest == playlistIdentity
        else { return nil }

        let generation = zeile.activeChannelGeneration(for: .series)
        // **Erst zählen, dann lesen** (Muster `firstSeenStamps`): Ein Deckel,
        // der erst beim Durchlaufen greift, kommt zu spät — die Datenbank hätte den Bestand dann
        // längst aufgebaut. `fetchCount` beantwortet die Frage über denselben Index, ohne eine
        // einzige Zeile zu materialisieren.
        let vorhandeneZeilen = try modelContext.fetchCount(Self.seriesDirectoryScope(
            sourceID: sourceID, generation: generation
        ))
        guard vorhandeneZeilen <= limit else { return nil }

        // **Ein leeres Verzeichnis ist nur dann ein Beleg, wenn es auch keine Episoden gibt**.
        // „Unbekannt heißt neu" ist die Regel — und ein Verzeichnis, das
        // bloß noch nicht GEBAUT ist, sieht genauso aus wie eines, in dem noch nie eine Serie stand.
        // Der Unterschied ist folgenreich: Im ersten Fall bekäme der komplette Serienkatalog beim
        // nächsten Aktualisieren einen frischen Stempel und stünde 14 Tage lang als Neuzugang oben.
        //
        // Der Fall ist erreichbar, nicht theoretisch: Ein Bestand aus der Zeit vor B-425 trägt
        // Episoden ohne `seriesKey` und hat keine Verzeichnis-Zeilen; wer nach dem Update
        // aktualisiert, bevor die Selbstheilung durch ist, trifft genau diesen Zustand.
        //
        // Geprüft wird deshalb der Bestand, nicht der Heilungs-Merker: Episoden sind ein Beleg, ein
        // Stempel-Feld wäre nur eine Behauptung über einen Bestand. Fehlender Beleg → nicht
        // stempeln, dieselbe Fehlerrichtung wie beim fehlenden Fingerabdruck.
        //
        // **Umgekehrt bleibt der ehrliche Fall erhalten:** Eine Quelle, die vorher gar keine Serien
        // hatte (reine Live-/Film-Playlist), trägt auch keine Episoden — dort sind alle Serien
        // wirklich neu und werden zu Recht gestempelt.
        if vorhandeneZeilen == 0, try hatSerienEpisoden(sourceID: sourceID, generation: generation) {
            return nil
        }

        var descriptor = Self.seriesDirectoryScope(sourceID: sourceID, generation: generation)
        descriptor.propertiesToFetch = [\.groupTitle, \.seriesKey, \.firstSeenAt]
        descriptor.includePendingChanges = false
        var stempel: [SeriesIdentity: Date?] = [:]
        var gelesen = 0
        // Ohne Sortierung, gestückelt — dieselbe Begründung wie beim Titel-Stempel: Eine Sortierung
        // ohne deckenden Index wäre selbst ein Regel-7-Verstoß, und die Verschmelzung unten ist
        // ausdrücklich reihenfolgeunabhängig gebaut.
        var ueberDeckel = false
        try modelContext.forEachRowEagerly(
            // Eine Zeile über dem Deckel: Die Zweitprüfung unten muss sie noch sehen.
            descriptor, chunkSize: Self.firstSeenBatchSize, limit: ModelContext.overBudgetProbe(limit)
        ) { zeile in
            // Der Aktor ist seriell: Ohne diese Prüfung liefe ein abgebrochener Import noch durch
            // den gesamten Altbestand, bevor er den Abbruch bemerkt.
            try Task.checkCancellation()
            // Zweitprüfung zum Zähl-Tor oben. Sie sollte nie greifen — täte sie es, hätte sich der
            // Bestand zwischen Zählung und Abruf geändert, und dann ist „gar nicht stempeln" die
            // richtige Antwort.
            gelesen += 1
            guard gelesen <= limit else {
                ueberDeckel = true
                return .stop
            }
            Self.merge(
                SeriesIdentity(
                    groupTitle: Self.foldEmptySeriesGroupTitle(zeile.groupTitle),
                    seriesKey: zeile.seriesKey
                ),
                seenAt: zeile.firstSeenAt, into: &stempel
            )
            return .next
        }
        if ueberDeckel { return nil }
        return stempel
    }

    /// Die Stempel der aktuell vorhandenen Verzeichnis-Zeilen einer Generation — für den
    /// Heilungspfad, der das Verzeichnis löscht und neu aufbaut (`SeriesDirectoryReheal`).
    ///
    /// **Ohne Playlist-Fingerabdruck und ohne Deckel, und beides mit Absicht.** Der Fingerabdruck
    /// gehört zur Frage „ist das neu?"; hier wird nichts als neu erkannt, sondern nur Bekanntes vor
    /// dem Neuaufbau gerettet. Und ein Deckel hätte hier die falsche Fehlerrichtung: Er würde
    /// belegte Zeitpunkte wegwerfen und den Bestand still auf die alte Sortierung zurückwerfen.
    /// Regel 7 ist trotzdem gewahrt — der Abruf läuft über den `[sourceID, generation]`-Index, holt
    /// nur drei Spalten und materialisiert in Häppchen; das Wörterbuch trägt eine Zeile pro Serie
    /// (Testanbieter B: 4.072), während der Heal ringsherum den vielfach größeren Episoden-Scan hält.
    func existingSeriesFirstSeen(
        sourceID: UUID, generation: UUID?
    ) throws -> [SeriesIdentity: Date?] {
        var descriptor = Self.seriesDirectoryScope(sourceID: sourceID, generation: generation)
        descriptor.propertiesToFetch = [\.groupTitle, \.seriesKey, \.firstSeenAt]
        descriptor.includePendingChanges = false
        var stempel: [SeriesIdentity: Date?] = [:]
        try modelContext.forEachRowEagerly(descriptor, chunkSize: Self.firstSeenBatchSize) { zeile in
            try Task.checkCancellation()
            Self.merge(
                SeriesIdentity(
                    groupTitle: Self.foldEmptySeriesGroupTitle(zeile.groupTitle),
                    seriesKey: zeile.seriesKey
                ),
                seenAt: zeile.firstSeenAt, into: &stempel
            )
            return .next
        }
        return stempel
    }

    /// Verschmilzt eine Verzeichnis-Zeile in das Wörterbuch — **reihenfolgeunabhängig**, und das
    /// ist die Bedingung, unter der der ungeordnete Abruf oben überhaupt zulässig ist. Wörtlich die
    /// Regel des Titel-Stempels (dort ausführlich begründet):
    ///
    /// - **Fehlender Stempel schlägt jeden vorhandenen** — war eine der Zeilen dieser Identität
    ///   schon vor Beobachtungsbeginn da, ist die Serie nicht neu.
    /// - **Sonst gewinnt der älteste Stempel** — eine Serie ist so lange bekannt, wie die App sie
    ///   am längsten kennt.
    ///
    /// Das Verzeichnis trägt je Identität normalerweise genau eine Zeile; die Regel schützt gegen
    /// den Doppelsatz, den zwei gleichzeitige Heiler desselben unversorgten Bestands kurzzeitig
    /// hinterlassen können (siehe `SeriesDirectoryReheal`). Sie kostet nichts und macht den Abruf
    /// ohne Sortierung zulässig.
    private static func merge(
        _ identity: SeriesIdentity, seenAt: Date?, into stempel: inout [SeriesIdentity: Date?]
    ) {
        guard let vorhanden = stempel[identity] else {
            stempel[identity] = seenAt
            return
        }
        guard let vorhanden, let seenAt else {
            stempel[identity] = nil
            return
        }
        stempel[identity] = min(vorhanden, seenAt)
    }

    /// Gibt es im sichtbaren Vorbestand überhaupt Serien-Episoden? **Eine Existenzfrage, nicht eine
    /// Zählung** — `fetchLimit = 1` beantwortet sie über den vorhandenen Fenster-Index, ohne den
    /// sechsstelligen Episodenbestand anzufassen (Regel 7).
    private func hatSerienEpisoden(sourceID: UUID, generation: UUID?) throws -> Bool {
        let kindRaw = ChannelKind.series.rawValue
        var descriptor = FetchDescriptor<CachedChannel>(
            predicate: #Predicate<CachedChannel> {
                $0.sourceID == sourceID && $0.kindRawValue == kindRaw && $0.generation == generation
            }
        )
        descriptor.fetchLimit = 1
        descriptor.includePendingChanges = false
        return try !modelContext.fetch(descriptor).isEmpty
    }

    /// Der eine Deskriptor für Zählung und Abruf — zwei getrennte Prädikate wären zwei Gelegenheiten,
    /// den Generationsfilter zu vergessen.
    static func seriesDirectoryScope(
        sourceID: UUID, generation: UUID?
    ) -> FetchDescriptor<CachedSeries> {
        FetchDescriptor<CachedSeries>(
            predicate: #Predicate<CachedSeries> {
                $0.sourceID == sourceID && $0.generation == generation
            }
        )
    }

    /// Deckel der Vorbestands-Abfrage, gemessen in **Verzeichnis-Zeilen** (also Serien, nicht
    /// Episoden). Er liegt bewusst weit über beiden Testquellen — Testanbieter B trägt 4.072 Serien, Testanbieter A
    /// rund 6.000 — und ist trotzdem vorhanden, weil ein Lesepfad ohne Deckel gegen Regel 7 steht.
    /// **Anders als beim Titel-Stempel ist dieser Deckel keine Alltagsgrenze:** Er greift erst bei
    /// einem Anbieter mit dem Zwanzigfachen des größten bekannten Serienbestands.
    static let seriesFirstSeenStampLimit = 100_000

    /// Was ein Stempellauf für das Verzeichnis braucht: den Vorbestand und den Zeitpunkt, der für
    /// ALLE Zugänge dieses Imports gilt. Ein Zeitpunkt je Serie wäre nicht falsch, aber er
    /// suggerierte eine Genauigkeit, die es nicht gibt — beobachtet wurde der Import.
    struct SeriesFirstSeenStamping {
        let stamps: [SeriesIdentity: Date?]
        let now: Date

        /// Der Stempel einer Serie: unbekannt → jetzt (eine wirklich neue Serie, Produktregel 1
        /// als Spezialfall — braucht keine Episoden-Erinnerung), bekannt → ihr bisheriger Wert
        /// (auch `nil`), **außer** sie hat laut Episoden-Vergleich (B-726 PR2, Schritt A) eine
        /// eindeutig neue Episode bekommen UND die Anlaufzeit der Episoden-Erinnerung ist
        /// abgelaufen — dann ebenfalls jetzt.
        ///
        /// **An dieser einen Stelle** liegt die Bedeutung aller Zustände; die Aufrufer sollen sie
        /// nicht je für sich ausformulieren.
        ///
        /// `newcomerSeriesKeys`/`gracePeriodElapsed` sind additive Parameter mit sicherem Default:
        /// Der Xtream-Aufrufer (`replaceSeriesDirectory` ohne `firstSeen`) und die Heilung
        /// (`SeriesDirectoryReheal`, die diese Funktion nie ruft) bleiben unverändert.
        func stamp(
            for identity: SeriesIdentity,
            newcomerSeriesKeys: Set<String> = [], gracePeriodElapsed: Bool = false
        ) -> Date? {
            guard let existing = stamps[identity] else { return now }
            guard gracePeriodElapsed, newcomerSeriesKeys.contains(identity.seriesKey) else {
                return existing
            }
            return now
        }
    }
}
