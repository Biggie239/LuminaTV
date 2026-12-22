import IPTVModels
import IPTVSync
import SwiftUI

/// Die Download-Anbindung der Film-Detailseite (B-624, PR 5).
///
/// Ausgelagert, weil `MovieDetailScreen` sonst über die Dateilängen-Grenze läuft — und weil die
/// Zuordnung „Titel → Download-Zeile" eine eigene Sache ist: An ihr hängt, welcher Film gelöscht
/// wird.
///
/// Ohne Plattform-Weiche: Der Typ rechnet nur Werte aus und ruft den Controller, der auf tvOS ein
/// No-op ist. Sichtbar wird der Knopf allein dort, wo die Werkzeugleiste des Film-Details ihn zeigt.
extension MovieDetailScreen {

    /// Die Zeile zu diesem Titel — Identität wie überall: Stream, Quelle, Art.
    var downloadSnapshot: DownloadSnapshot? {
        downloadRows
            .first {
                $0.streamID == item.streamID && $0.sourceID == source.id && $0.kind == item.kind
            }
            .flatMap(DownloadSnapshot.init)
    }

    /// **Der Play-Knopf bevorzugt die fertige lokale Datei** (Produktentscheidung P5-1). Ohne das
    /// wirkte die Detailseite im Flugmodus kaputt; der Online-Rückfall aus PR 4 fängt jeden
    /// Verlust ab, falls die Datei doch fehlt.
    var playbackItem: PlayableItem {
        PlayableItem.preferredPlaybackItem(onlineItem: item, download: downloadSnapshot)
    }

    private var isCurrentDownloadVisit: Bool {
        isCurrentVisit && (versionSwitch?.entryLives() ?? true)
    }

    func handleDownloadAction(_ action: DownloadAction) {
        Task {
            switch action {
            case .start:
                await startMovieDownload()
            case .cancel:
                guard let id = downloadSnapshot?.id else { return }
                _ = await downloadController.cancelDownload(id)
            case .retry:
                await retryMovieDownload()
            case .remove:
                guard let id = downloadSnapshot?.id else { return }
                if await downloadController.removeDownload(id) == .rejectedPlaybackActive {
                    guard isCurrentDownloadVisit else { return }
                    downloadPrompt.showRemovalRejected()
                }
            }
        }
    }

    private func startMovieDownload() async {
        // B-695: Das Anbieterbild ist hier bekannt — festhalten, statt es die Liste
        // später aus dem Katalog rekonstruieren zu lassen. Es ist derselbe Wert, den der
        // Nachschlag heute holt (`item` entsteht aus dem Katalog-Eintrag). Bewusst NICHT
        // das TMDB-Plakat dieser Seite: Die Anreicherung darf sich nicht in eine
        // gespeicherte Zeile einbrennen.
        guard let seed = DownloadRequestSeed(
            item: item, providerArtworkURL: item.logoURL
        ) else { return }
        let prompt = await downloadController.startPrompt(
            allowsCellular: false, expectedByteCount: nil
        )
        guard isCurrentDownloadVisit else { return }
        downloadPrompt.handle(
            prompt,
            connectionNotice: ConnectionNoticeCheck {
                await downloadController.prepareConnectionNotice(forSource: seed.sourceID)
            },
            visit: DownloadPromptVisit { isCurrentDownloadVisit }
        ) { allowsCellular in
            guard isCurrentDownloadVisit else { return }
            Task { await downloadController.start(seed, allowsCellular: allowsCellular) }
        }
    }

    private func retryMovieDownload() async {
        guard let snapshot = downloadSnapshot,
              let preparation = await downloadController.prepareRetry(for: snapshot)
        else { return }
        guard isCurrentDownloadVisit else { return }
        downloadPrompt.handle(
            preparation.prompt,
            visit: DownloadPromptVisit { isCurrentDownloadVisit },
            start: { allowsCellular in
                guard isCurrentDownloadVisit else { return }
                Task {
                    await downloadController.confirmRetry(
                        preparation, allowsCellular: allowsCellular
                    )
                }
            },
            onDismiss: {
                Task { await downloadController.dismissRetry(preparation) }
            }
        )
    }

    var requiresStartChoice: Bool {
        PlaybackStartDecision.requiresChoice(for: shownResume)
    }
}
