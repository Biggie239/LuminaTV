import Foundation

/// Die quellenbezogenen Einstellungen — und nur die (B-743).
///
/// **Warum hier eine Aufzählung steht und keine Domain-Löschung.** Der Aufräum-Weg eines
/// ferngesteuerten Resets erhält ausdrücklich die allgemeinen Geräteeinstellungen (Entscheid 4):
/// Erscheinungsbild, Player-Wahl, iCloud-Einstellung und TMDB-Schlüsselgeneration. Eine
/// Domain-Löschung risse die
/// mit. Der eigene und der volle ferngesteuerte Lauf bleiben davon unberührt — die löschen weiter
/// die ganze Domain und brauchen diese Liste nicht.
///
/// **Abweichung vom Entwurf, belegt am Code:** Der Plan sprach von einer Schlüsselliste. Zwei der
/// Einträge sind aber gar keine festen Schlüssel, sondern werden je Quelle und Art gebildet
/// (`DiscoverGroupSelectionStorageKey`, `HeroGroupSelectionStorageKey`). Deshalb gibt es hier
/// beides: feste Schlüssel und Präfixe. Eine reine Liste hätte die Auswahl je Quelle stehen
/// lassen — genau den halben Zustand, den B-743 beseitigen soll.
///
/// **Wartungspunkt, kein lösbares Problem.** Diese Aufzählung veraltet, sobald jemand einen neuen
/// quellenbezogenen Schlüssel einführt und ihn hier vergisst. Es gibt keine Prüfung, die das
/// bemerken könnte — `UserDefaults` kennt keine Typen, an denen sich „quellenbezogen" ablesen
/// ließe. Wer einen solchen Schlüssel anlegt, trägt ihn hier ein.
public enum SourceScopedDefaultsReset {
    /// Feste Schlüssel, die mit der Quelle fallen.
    public static let keys: [String] = [
        // Welche Quelle gerade aktiv ist. Ohne Quellen gibt es keine aktive.
        "activeSourceID",
        // Sortierung je Katalogart (`CatalogGroupGridScreen` bildet "sortOrder.\(kindRaw)").
        "sortOrder.live",
        "sortOrder.vod",
        "sortOrder.series",
        // Sprachfilter des Katalogs.
        "catalogLanguageFilter",
        // Suchverlauf — enthält, wonach in DIESEM Bestand gesucht wurde.
        "recentSearchQueries",
        // Revision der hinterlegten Zugänge; nach dem Löschen der Zugänge gegenstandslos.
        "sourceCredentialRevision",
        // Revisionszähler der drei Auswahl-/Heil-Mechaniken. Sie zählen Änderungen an
        // quellenbezogenen Ständen und müssen mit ihnen zurückgesetzt werden.
        "discoverGroupSelectionRevision",
        "heroGroupSelectionRevision",
        "seriesDirectoryHealRevision",
        // B-892: Altbestand des entfallenen Startseiten-Hinweises zum Ablauf; der Reset räumt ihn weiter mit auf.
        "subscriptionNoticeRevision",
        // Das Onboarding beginnt von vorn — genau das ist das Ziel des Ablaufs.
        "hasCompletedOnboarding"
    ]

    /// Präfixe für Schlüssel, die je Quelle und Art gebildet werden.
    ///
    /// `discoverGroupSelection.<quelle>.<art>` und `heroGroupSelection.<quelle>.<art>` — die
    /// Quellenkennung steckt im Schlüssel selbst, eine feste Liste kann es hier nicht geben.
    ///
    /// **`discoverGroupSelections.` (Plural) braucht einen EIGENEN Eintrag** (B-786 Teil 1). Das
    /// Singular-Präfix endet auf einem Punkt und passt deshalb gerade **nicht** auf den
    /// Plural-Schlüssel — `"discoverGroupSelections.…".hasPrefix("discoverGroupSelection.")` ist
    /// `false`, weil dort ein `s` steht, wo der Punkt erwartet wird. Genau der Wartungspunkt aus
    /// dem Kopf dieser Datei; ohne diese Zeile überlebte die Kategorienliste den quellenbezogenen
    /// Reset.
    public static let keyPrefixes: [String] = [
        "discoverGroupSelection.",
        "discoverGroupSelections.",
        "heroGroupSelection.",
        // B-892: `subscriptionNoticeDismissal.<quelle>` — Altbestand, siehe `subscriptionNoticeRevision`.
        "subscriptionNoticeDismissal."
    ]

    /// Schlüssel, die ausdrücklich **erhalten** bleiben.
    ///
    /// Nicht ausführbar, sondern Dokumentation an der Stelle, an der jemand nachschaut — und die
    /// Grundlage eines Tests, der belegt, dass keiner von ihnen versehentlich in `keys` oder
    /// unter einem Präfix landet.
    public static let preservedKeys: [String] = [
        "appearanceMode",
        "playbackPrefersNativePlayer",
        "playbackBufferLevel",
        "playbackAllowsLiveZap",
        "autoplayNextEpisode",
        "icloud.syncDisabled",
        "icloud.lastSuccessfulSyncAt",
        "icloud.lastSuccessfulSyncAccount",
        // B-902 (PR 3): Zähler für Wechsel des TMDB-Schlüssels und des Haltegrunds seines Abholwegs
        // (`TMDBKeyConfiguration.keyGenerationKey`, `.noticeGenerationKey`) — gerätelokal wie der
        // Schlüssel, der den quellenbezogenen Reset überlebt.
        "tmdbKeyGeneration",
        "tmdbKeyNoticeGeneration",
        // B-909: Zähler für Wechsel des MDBList-Schlüssels (`MDBListKeyConfiguration.keyGenerationKey`).
        // Gerätelokal wie der Schlüsselbund-Platz, den der quellenbezogene Reset erhält.
        "mdblistKeyGeneration",
        // B-909 (PR 1): Tageszähler der Titelabrufe dieses Geräts (`MDBListService`), Kontozustand des
        // gespeicherten Schlüssels (Kontingent, Server-Pause, Ablehnungsmerker — nie der Schlüssel) und der
        // zuletzt gesehene Abdruck (`MDBListService.reconcile`). Alle gerätelokal wie der Schlüsselbund-Platz.
        "mdblistDayCounter",
        "mdblistAccountState",
        "mdblistLastSeenFingerprint",
        // B-909: Merker „Aufräumen nach dem Trennen steht aus“ (`MDBListService.pendingCleanupKey`).
        // Gerätelokal; er muss den quellenbezogenen Reset überstehen, sonst würden alte Wertungen wieder sichtbar.
        "mdblistPendingCleanup",
        // B-907 (PR 2): Tageszähler der Abschnittsabrufe dieses Geräts und die vom Server verhängte Pause
        // (`EpisodeSegmentService`). Gerätelokal; ein Reset der Quellen darf den Deckel nicht zurücksetzen.
        "introdbDayCounter",
        "introdbServerPause",
        // B-907 (PR 5a): Der Schalter „Überspringen-Knopf anzeigen“ (`SkipOfferPreference.key`) ist eine
        // Geräte-Vorliebe wie Autoplay und hängt nicht an der Quelle.
        "skipOfferEnabled",
        // B-902 (PR 6): Versuchsstempel des täglichen Abrufbudgets der TMDB-Trendliste
        // (`TMDBTrendingListLoader.attemptStampKey`) — gerätelokal wie die Liste, die den
        // quellenbezogenen Reset überlebt.
        "tmdbTrendingListAttempt",
        // B-786: Welche Startseiten-Bereiche jemand ausgeblendet hat, ist eine Geräte-Vorliebe
        // wie das Erscheinungsbild — sie hängt nicht an der Quelle und überlebt deren Löschen.
        "homeSectionsHidden",
        "homeSectionVisibilityRevision",
        // B-877: Welche Inhaltsbereiche (Start, Filme, Serien, LiveTV) ausgeblendet sind, ist eine
        // Geräte-Vorliebe wie die Startseiten-Bereiche darüber (`ContentSectionVisibility`).
        "contentSectionsHidden",
        "contentSectionVisibilityRevision",
        // B-882: Die Darstellung „Plakat"/„Szenenbild" (`ArtworkPresentation.key`, `IPTVDesignSystem`)
        // ist eine Geräte-Vorliebe wie das Erscheinungsbild und hängt nicht an der Quelle. Der
        // vollständige Reset leert die Defaults und setzt sie auf den berechneten Standard zurück.
        // Zwei Schlüssel: Startseite und Detailseite (`ArtworkPresentation.detailKey`).
        "artworkPresentationStyle",
        "artworkPresentationDetailStyle",
        // B-878: Die Ansicht der Live-Kategorien „Liste"/„Raster" (`LiveCategoryLayout.storageKey`,
        // `IPTVDesignSystem`) ist eine Geräte-Vorliebe für alle Live-Kategorien und hängt nicht an der
        // Quelle. Der vollständige Reset leert die Defaults und setzt sie auf „Liste" zurück. Ein
        // gespeichertes `plain` ist der Altwert „EPG aus" (bis R8b-1).
        "liveCategoryLayout",
        // B-898 R8b-2 (N5 = a): „Programm anzeigen" (`LiveCategoryChoice.programmeStorageKey`) ist ein
        // zweiter, unabhängiger gerätelokaler Wert neben der Ansicht — gleiche Behandlung wie der Schlüssel darüber.
        "liveCategoryShowsProgramme"
    ]

    /// Ob ein Schlüssel zum quellenbezogenen Bestand gehört.
    public static func matches(_ key: String) -> Bool {
        if keys.contains(key) { return true }
        return keyPrefixes.contains { key.hasPrefix($0) }
    }

    /// Die tatsächlich zu löschenden Schlüssel einer Domain — feste plus die, die auf ein
    /// Präfix passen.
    public static func keysToRemove(in domain: [String: Any]) -> [String] {
        domain.keys.filter { matches($0) }
    }
}
