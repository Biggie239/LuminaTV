import Foundation
import IPTVModels
import IPTVPlayback
import VLCKit

// Ausgelagert aus `VLCPlaybackEngine.swift` (Datei- und Typlängen-Gate): Spurliste, Spurwahl und die
// Sprachvorgabe (B-810/B-811). Seit B-930 D2-3 gilt: Die Wiederherstellung nach einem Neuansatz läuft
// über `TrackRestorePlan` (siehe `applyTrackRestoreStep`), eine bewusste Wahl beendet sie.

extension VLCPlaybackEngine {
    /// Verfügbare Tonspuren — VLC kennt sie erst nach Wiedergabestart, vorher leer (ohne „Disable").
    var audioTracks: [MediaTrackChoice] {
        trackChoices(from: player?.audioTracks)
    }

    /// Verfügbare Untertitel-Spuren (ohne „Disable" — das „Aus" baut die UI selbst über `.off`).
    var subtitleTracks: [MediaTrackChoice] {
        trackChoices(from: player?.textTracks)
    }

    /// Gewählte Tonspur; ohne gewählte Spur (noch nicht erschienen) `.unknown` — nie „abschalten".
    var currentAudioSelection: TrackSelection {
        Self.selection(in: player?.audioTracks, noneMeans: .unknown)
    }
    /// Gewählte Untertitel; ohne gewählte Spur ausdrücklich „Aus".
    var currentSubtitleSelection: TrackSelection {
        Self.selection(in: player?.textTracks, noneMeans: .off)
    }

    /// Spurobjekte (B-930 D2-2, 4.x): Die Kennung ist `trackId` — ein Text, kein Index mehr, und
    /// Spur „0" gibt es nicht als Sonderfall. Hier, an der VLC-Grenze, entsteht der Wertetyp.
    private func trackChoices(from tracks: [VLCMediaPlayer.Track]?) -> [MediaTrackChoice] {
        (tracks ?? []).map { MediaTrackChoice(id: $0.trackId, name: $0.trackName) }
    }

    /// Die zuerst gewählte Spur der Liste, sonst `none`.
    static func selection(in tracks: [VLCMediaPlayer.Track]?, noneMeans none: TrackSelection) -> TrackSelection {
        guard let selected = tracks?.first(where: \.isSelected) else { return none }
        return .track(selected.trackId)
    }

    /// Wählt die Spur mit dieser Kennung. 4.x wählt über die Listenposition der aktuellen Liste.
    /// - Returns: `false`, wenn die Spur (noch) nicht in der Liste steht — es wird nichts gesetzt.
    @discardableResult
    func selectTrack(id: String, in tracks: [VLCMediaPlayer.Track]?, type: VLCMedia.TrackType, on target: VLCMediaPlayer) -> Bool {
        guard let index = tracks?.firstIndex(where: { $0.trackId == id }) else { return false }
        target.selectTrack(at: index, type: type)
        return true
    }

    public func setAudioTrack(_ id: AudioTrackID) {
        invalidateArchiveTransfer() // vorsichtig: ein Spurwechsel könnte neu lesen lassen
        if noteChoiceBeforeTrackRestore(audio: .track(id)) {
            // Eine bewusste Wahl: Die Sprachvorgabe darf sie nicht umstoßen, und die Serie merkt sie sich (B-810/B-811).
            didApplyPreferredAudio = true
            if let key = currentAudioMemoryKey, let name = audioTracks.first(where: { $0.id == id })?.name {
                SeriesAudioTrackMemory.remember(seriesKey: key, trackName: name)
            }
            return
        }
        // Weg 6: Spurwahl nur, solange der Lauf läuft (Spurplan erlaubt).
        guard let current = gate.current, gate.permits(.restoreTrackPlan, for: current) else { return }
        guard let player, selectTrack(id: id, in: player.audioTracks, type: .audio, on: player) else { return }
        // Manuelle Wahl zählt als erledigt — die Vorgabe aus den Einstellungen darf sie nicht
        // im selben Titel wieder umstoßen (B-810) und kein Wiederherstellungswunsch gegen sie laufen.
        didApplyPreferredAudio = true
        run.trackRestore.userChose(.audio)
        rememberManualTrackChoice(audio: .track(id))
        // B-811: nur bewusste Wahl merken — die automatische Sprachvorgabe schreibt hier nicht.
        if let key = currentAudioMemoryKey, let name = audioTracks.first(where: { $0.id == id })?.name {
            SeriesAudioTrackMemory.remember(seriesKey: key, trackName: name)
        }
    }

    /// `nil` = Untertitel aus.
    public func setSubtitleTrack(_ id: SubtitleTrackID?) {
        invalidateArchiveTransfer() // vorsichtig: ein Spurwechsel könnte neu lesen lassen
        if noteChoiceBeforeTrackRestore(subtitle: id.map { .track($0) } ?? .off) { return }
        guard let current = gate.current, gate.permits(.restoreTrackPlan, for: current) else { return }
        run.trackRestore.userChose(.subtitle)
        guard let player else { return }
        guard let id else {
            player.deselectAllTextTracks()
            rememberManualTrackChoice(subtitle: .off)
            return
        }
        if selectTrack(id: id, in: player.textTracks, type: .text, on: player) {
            rememberManualTrackChoice(subtitle: .track(id))
        }
    }

    /// Die erste Wahl kann schon vor dem ersten spielenden Takt kommen. Für die gewählte Spur gilt der
    /// Auftrag sofort, denn der Player kann bis zum Neuansatz noch die alte Auswahl zurückmelden.
    private func rememberManualTrackChoice(audio: TrackSelection? = nil, subtitle: TrackSelection? = nil) {
        var choice = run.rememberedChoice ?? StallRestore(
            rate: playbackRate, audio: currentAudioSelection, subtitle: currentSubtitleSelection
        )
        choice.audio = audio ?? choice.audio
        choice.subtitle = subtitle ?? choice.subtitle
        run.rememberedChoice = choice
    }

    /// B-810/B-811: zuerst die gemerkte Serien-Tonspur, sonst die globale Sprachvorgabe.
    /// Die Entscheidung liegt in `PreferredAudioApplyPolicy` — hier nur Ausführen.
    func applyPreferredAudioIfNeeded() {
        guard appliesPreferredAudioLanguage, !didApplyPreferredAudio else { return }
        // Weg 24: Die Sprachvorgabe gehört zum Spurplan und braucht einen laufenden Lauf.
        guard let current = gate.current, gate.permits(.restoreTrackPlan, for: current) else { return }

        let rememberedName = currentAudioMemoryKey.flatMap(SeriesAudioTrackMemory.rememberedName(for:))
        let decision = PreferredAudioApplyPolicy.decide(
            rememberedName: rememberedName,
            preference: PreferredAudioLanguagePreference.setting,
            tracks: audioTracks
        )
        switch decision {
        case .wait:
            return
        case .apply(let trackID):
            guard let player, selectTrack(id: trackID, in: player.audioTracks, type: .audio, on: player) else { return }
            didApplyPreferredAudio = true
        case .doneWithoutChange:
            didApplyPreferredAudio = true
        }
    }
}

// MARK: - Archiv: Stummschaltung und Einstellungen je Player (ausgelagert aus `VLCPlaybackEngineClock.swift`, Längen-Gate)

extension VLCPlaybackEngine {
    /// Aus dem Archiv-Takt: Weicht VLCs Stummschaltung vom Soll ab, wird sie nachgesetzt — in beide
    /// Richtungen. Der Sollwert ist `gate.audioHeld` (Übernahmephase oder Stummhalten), gelesen nur bei laufendem
    /// Lauf. VLC kann die Stummschaltung beim Neuaufbau der Tonausgabe verlieren (gehosteter Lebenslauf-Test).
    /// Außerhalb des Archivs und ohne Tonausgabe ein No-op.
    func enforceArchiveMute() {
        guard archiveStandby.activeCarrier != nil, gate.isRunning, let audio = player?.audio,
              audio.isMuted != gate.audioHeld else { return }
        command(.mute(gate.audioHeld))
    }

    // MARK: Einstellungen je Player (Plan 10.6, 12.5)

    /// Bildformat und bewusst gewählte Spuren (Text, B-930 D1) auf `target` übertragen. Fehlt die Spur dort, gilt
    /// die Vorgabe (Plan 10.6). Lautstärke und Tempo bleiben, wie sie sind (Plan 11.3).
    func applyArchiveSettings(to target: VLCMediaPlayer) {
        applyVideoGravity(on: target)
        guard let choice = archiveTrackChoice else { return }
        if let id = choice.audio.trackID {
            selectTrack(id: id, in: target.audioTracks, type: .audio, on: target)
        }
        switch choice.subtitle {
        case .track(let id): selectTrack(id: id, in: target.textTracks, type: .text, on: target)
        case .off: target.deselectAllTextTracks()
        case .unknown: break
        }
    }
}
