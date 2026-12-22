import SwiftUI
import IPTVPlayerSession
import IPTVDesignSystem
import IPTVMetadata
import IPTVSync

/// B-533④ Task 2: Overlay-Kontext-Aufbau aus einer eigenen Datei — `MovieDetailScreen.swift` lag
/// bereits genau an der SwiftLint `file_length`-Schwelle (400 Zeilen), eine zusätzliche berechnete
/// Eigenschaft dort hätte sie gerissen (Muster `MovieDetailScreen+Layout`-Extraktion, B-533③ Task 1
/// — reine Verschiebung, kein Verhaltensunterschied).
extension MovieDetailScreen {
    /// Was der Player zeigt und wie er startet — als EIN Wert an `fullScreenCover(item:)`.
    ///
    /// **Anlass** (Gerätebeobachtung 2026-10-10): „Neu starten" setzte gelegentlich trotzdem
    /// fort. **Vermutete, nicht reproduzierte Ursache:** Die Startwahl lag in einem eigenen
    /// `@State`, der nur im Inhalt von `fullScreenCover(isPresented:)` gelesen wurde; der Inhalt
    /// kann dann aus einem veralteten View-Wert gebaut werden. **Gesichert ist nur die Wirkung
    /// dieser Bauweise:** Item und Startwahl entstehen in EINER Zuweisung und reisen als ein
    /// Wert, es gibt keinen zweiten Zustand mehr, der hinterherhinken könnte (Muster
    /// `SeriesDetailScreen.PlaybackSelection`). Ob der Gerätefehler damit behoben ist, ist nicht
    /// bestätigt. Die Kennung ist je Tippen neu: Dieselbe Wahl zweimal hintereinander öffnet
    /// zweimal.
    struct PlayerPresentation: Identifiable {
        let id = UUID()
        let item: PlayableItem
        let resumePolicy: PlaybackResumePolicy
        /// B-908 P4b: Der Player liest den Stand des Titels (nur von der Seite mit Fassungswahl und gültigem Stand).
        var titleResume = false
        /// B-908 P4e-1: Kennung des Merk-Anspruchs dieses Starts (`PlaybackMemoClaim.presentation`); `nil` ohne Fassungswahl.
        var memoID: UUID?
        /// B-908 P4e-2: eigene Kennung dieser Player-Präsentation, unabhängig von der Merk-Kennung.
        let closeID = UUID()
    }

    /// **Der Abdruck der Anreicherung ist Schlüssel-Generation und Inhaltssprache** (B-902 PR 5a): Trifft
    /// ein frischer TMDB-Schlüssel ein oder wechselt die Sprache, beendet SwiftUI den vorigen Lauf und lädt
    /// neu; die vorhandenen Abbruchprüfungen sperren verspätete Zuweisungen aus (B-709).
    var enrichmentFingerprint: String {
        DetailSessionIdentity.tmdbEnrichmentFingerprint(keyGeneration: tmdbKeyGeneration, contentLanguage: contentLanguage)
    }

    /// Poster/Backdrop + Genre + Kurzbeschreibung fürs tvOS-Overlay — aus derselben Feld-Auswertung wie
    /// die Seite (kein neuer Fetch); `fallbackLogoURL` deckt den M3U-Pfad ab. `liveZap` bleibt hier `nil`
    /// (nur Live-Kanäle zappen). Der Titel des Players bleibt der Anbieter-Titel (`item`).
    var overlayContext: PlayerOverlayContext {
        let store = artworkLoaderProvider.sharedArtworkStore
        return movieDisplay.overlayContext(isUnavailable: { store.isPosterUnavailable($0) })
    }
}

extension MovieDetailScreen {
    // MARK: - Zustand (Laden/Fehler) + Plot

    @ViewBuilder
    var stateNotice: some View {
        if showsOfflineDetailNotice {
            DetailOfflineNotice(
                title: String(localized: "Keine Internetverbindung."),
                message: String(localized: """
                    Zusätzliche Filminformationen und nicht gespeicherte Bilder benötigen Internet. \
                    Fertige Downloads kannst du hier direkt abspielen.
                    """),
                onRetry: retryMovieMetadata
            )
        } else {
            switch phase {
            case .loading:
                loadingNote
            case .failed(let message, _):
                // Metadaten sind Komfort, kein Blocker — der Play-Button bleibt aktiv.
                failureNote(message)
            case .loaded:
                EmptyView()
            }
        }
    }

    /// Laden: Ladeanzeige an der Stelle der Beschreibung (iPhone und iPad, B-898 R5b); Apple TV unverändert.
    @ViewBuilder
    private var loadingNote: some View {
        #if os(tvOS)
        ProgressView()
            .accessibilityLabel(Text("Wird geladen…"))
        #else
        DetailLoadingIndicator()
        #endif
    }

    /// Fehler: Meldung statt der Beschreibung (in Tokens, B-898 R5b; Apple TV seit R6a in der Rolle Beschreibung
    /// an der Stelle der Beschreibung, zwei Zeilen, kein Fokusziel).
    @ViewBuilder
    private func failureNote(_ message: String) -> some View {
        #if os(tvOS)
        Text(message)
            .font(TextRole.description.font)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .lineLimit(TVDetailStageMetrics.descriptionLineLimit)
        #else
        DetailErrorNote(message: message)
        #endif
    }

    /// **Der Hinweis folgt dem Ergebnis des Ladens, nicht dem Netzzustand** (B-653).
    /// Zwei Zweige, in dieser Reihenfolge:
    ///
    /// ① **Ein gescheiterter Abruf spricht für sich.** War die fehlende Verbindung der Grund,
    /// erklärt der Offline-Rahmen ihn; jeder andere Grund behält seine eigene Meldung. Der
    /// Vorrang ist wesentlich: Ohne ihn verdeckte ② offline auch ein
    /// kaputtes Zugangs-Secret mit „Keine Internetverbindung" — bei einem Fehler, gegen den
    /// „Erneut versuchen" nie etwas ausrichtet.
    ///
    /// ② **Es gibt keinen Weg ins Netz und der Online-Teil dieser Seite fehlt.** Das deckt den
    /// M3U-Film ab, dessen Basisdaten lokal vorliegen und dessen Abruf deshalb gar nicht
    /// scheitert, dem aber Anreicherung und nicht gespeicherte Bilder fehlen.
    ///
    /// **Der Netzzustand allein reicht ausdrücklich NICHT.** Vorher tat er es, und damit erschien
    /// auf einer online vollständig geladenen Seite beim Verlust der Verbindung der Satz
    /// „Zusätzliche Filminformationen … benötigen Internet" — direkt über genau diesen
    /// Informationen. Ein Hinweis, den der Bildschirm darunter widerlegt, ist schlimmer als keiner.
    var showsOfflineDetailNotice: Bool {
        #if os(iOS)
        if case .failed(_, let causedByMissingConnection) = phase { return causedByMissingConnection }
        if downloadNetworkClass == .offline, !hasOnlineEnrichment { return true }
        #endif
        return false
    }

    /// Der Online-Teil dieser Seite ist angekommen — und was das ist, hängt von der Quelle ab:
    ///
    /// Bei **Xtream** sind es die Anbieter-Metadaten; liegen sie vor, ist die Seite vollständig,
    /// und ein Fehlschlag wäre bereits über ① sichtbar. Bei **M3U** kommt die Basis aus der
    /// Playlist und der Abruf scheitert deshalb gar nicht (`loadPlaylistMetadata`) — dort ist
    /// allein die TMDB-Anreicherung der Teil, der Netz braucht.
    /// Nicht `private`: Der Nachlade-Auslöser in `MovieDetailScreen.swift` braucht ihn, und
    /// SE-0169 bindet `private` an die Datei.
    var hasOnlineEnrichment: Bool {
        source.kind == .xtream ? metadata != nil : tmdbState?.rich != nil
    }

    func retryMovieMetadata() {
        loadAttempt += 1
    }

    // B-533③ Task 1: Die Beschreibung braucht nur iOS — seit `TVMovieDetailLayout` (tvOS) seine eigene
    // Darstellung mitbringt. Seit B-898 R5b steht sie als `DetailPlotText` (`ExpandableText`).
    #if !os(tvOS)
    /// „mehr" öffnet die Beschreibung (mit Bewegung, außer sie ist reduziert).
    func expandPlot() {
        if reduceMotion {
            isPlotExpanded = true
        } else {
            withAnimation(.easeInOut(duration: 0.2)) { isPlotExpanded = true }
        }
    }
    #endif
}
