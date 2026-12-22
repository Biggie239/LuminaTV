import Foundation
import Synchronization
import IPTVModels

// MARK: - Vorausladen: Vertrag zwischen Sitzung und Engine (B-891 PR 3c, Plan 11.1, 11.3, 12)

/// Wo der vorausgeladene Player B gerade steht. Die Generation ist die der Sitzung, mit der B
/// vorbereitet wurde: Nur eine passende Generation darf übernehmen (Plan 10.3).
public enum ArchiveStandbyStatus: Sendable, Equatable {
    /// Kein B.
    case none
    /// B öffnet pausiert und stumm.
    case preparing(generation: Int)
    /// B steht pausiert bereit.
    case ready(generation: Int)
    /// B wurde abgelehnt oder ist gescheitert; seine Verbindung ist schon geschlossen. Die Sitzung
    /// verwirft ihn und merkt sich die Grenze.
    case failed(generation: Int)
}

/// Antwort der Engine auf `takeOverArchiveStandby` (K3). Bei allem außer `taken` hat die Engine **nichts** gewechselt;
/// die Sitzung verwirft ihr neues Fenster und ruft genau einmal neu ab.
public enum ArchiveTakeoverAnswer: Sendable, Equatable {
    /// B ist aktiv, die Übernahmephase läuft (stumm, bis zum eigenen Bild und zur Zustimmung).
    case taken
    /// Die Prüfung der Sitzung vor der Übernahme fiel negativ aus.
    case denied
    /// B hat Ton, aber keine Videospur (E2): B ist verworfen, die Übernahme wird nicht versucht.
    case noPicture
    /// Kein bereites B, falsche Generation oder A ist nicht zu Ende.
    case notReady
}

/// **Die Vorauslade-Fähigkeit einer Engine** (B-891 PR 3c, Plan 11.1) — ein eigenes Teilprotokoll
/// neben `PlaybackEngine`, damit AVKit und die bestehenden Fakes unberührt bleiben. Die Sitzung
/// entscheidet, die Engine führt aus.
///
/// **Sperren sitzen an der Mutation:** `pause()`, `seek(to:)`, `continueSeamlessly(with:)`, das
/// Laden und der Abbau verwerfen B in der Engine als Erstes — auch, wenn ein Aufrufer die
/// Engine direkt anspricht. Vor der Übernahme gibt B weder Bild noch Ton aus.
@MainActor
public protocol ArchiveStandbyCapable: AnyObject {
    /// Die Übertragung der laufenden Archivdatei ist fertig (drei Zeichen, `ArchiveTransferWatch`: Die Verbindung liest
    /// nicht mehr — nicht „die Datei ist vollständig“, M7) und die Restlaufzeit liegt noch im Fenster. Nur dann darf B
    /// geöffnet werden. Ein Abriss erfüllt die Zeichen ebenfalls; vor jeder Übernahme urteilt die Sitzung über das Ende (A6).
    var isArchiveTransferComplete: Bool { get }
    var archiveStandbyStatus: ArchiveStandbyStatus { get }
    /// Öffnet B für `media` pausiert, stumm und unsichtbar. `false`: nicht möglich (keine fertige
    /// Übertragung, kein Archiv, Pause, schon ein B) — dann ist nichts geöffnet worden.
    func prepareArchiveStandby(_ media: MediaItem, generation: Int) -> Bool
    /// Hat das aktuelle Medium je ein eigenes Bild gezeigt (E1, Gate-Merker)? Ohne Bild wird B nicht vorbereitet.
    var mediumShowedPicture: Bool { get }
    /// Erwartet das Medium ein Bild? Aus den Spurlisten abgeleitet, `unknown`, solange die Spurlage nicht gesichert ist (K5).
    var pictureExpectation: PlaybackRunGate.PictureExpectation { get }
    /// Am natürlichen Ende der laufenden Datei: B übernimmt im selben Hauptaktor-Schritt, ohne
    /// `.loading`. `mayStartAudio` fragt die Sitzung bei der Übernahme und **bei jeder Zustimmung der Übernahmephase**
    /// (erstes Bild, späteres Play) frisch (Plan 12.2, Nutzerentscheid 3). `declined` meldet, dass die Übernahme
    /// nach dem Wechsel scheitert (B ohne Bild): B ist dann schon gestoppt, die Sitzung ruft neu ab.
    /// Beide Rückrufe sind an Fenster, Versuch und Engine der Sitzung gebunden (K3).
    /// Alles außer `.taken`: nichts geändert, B ist verworfen oder bleibt der Sitzung zum Verwerfen.
    func takeOverArchiveStandby(
        generation: Int, mayStartAudio: @escaping @MainActor () -> Bool, declined: @escaping @MainActor () -> Void
    ) -> ArchiveTakeoverAnswer
    /// Verwirft B synchron: Beobachter lösen, stoppen, Trägeransicht entfernen. Ohne B ein No-op.
    func discardArchiveStandby()
}

// MARK: - Lebenslauf von B

/// **Wie sich B vor der Übernahme verhalten darf** (Plan 11.3, M0 V2) — reine Regel, die Engine
/// füttert sie mit Bs Rohzuständen.
///
/// B gilt als bereit, sobald VLC ihn pausiert meldet (`:start-paused`). Ende, Stopp und Fehler
/// heißen „abgelehnt oder gescheitert".
///
/// **Das eine `playing` vor der Pause gehört zum pausierten Start** (B-912, gehosteter Test
/// 2026-11-18): VLCKit 3.7.4 meldet beim Zustand zum Eingang der Meldung immer „öffnet → puffert →
/// spielt → pausiert → puffert …“, binnen Millisekunden und ohne Bild oder Tonpuffer. Erst ein
/// Spielen NACH „bereit“ ist ein Fehler. Ton gibt B vor der Übernahme trotzdem nie aus: Er bleibt
/// stummgeschaltet und versteckt (Plan 11.3).
public struct ArchiveStandbyLifecycle: Sendable, Equatable {
    public enum Phase: Sendable, Equatable {
        case preparing
        case ready
        case failed
    }

    public private(set) var phase: Phase = .preparing

    public init() {}

    /// Bs Ereignis als Rohzustand für seinen Lebenslauf (B-930 D2-4, Weg 26); `nil` = kein Zustand von B (Spuren, Puffer,
    /// „nichts Besonderes“). Bs `Stopping` und `Stopped` zählen beide als gestoppt (Fenster auf dem Übersetzer).
    public static func rawState(for event: VLC4SignalTranslator.Event) -> ArchiveSeamlessSwitch.RawState? {
        switch event {
        case .opening: .opening
        case .playing: .playing
        case .paused: .paused
        case .stopping, .stopped: .stopped
        case .error: .error
        case .nothingSpecial, .buffering, .trackAdded, .trackRemoved, .trackUpdated, .trackSelected: nil
        }
    }

    /// Ein Rohereignis von B. Ereignisse, die kein Zustand von B sind, ändern nichts.
    /// - Returns: `true`, wenn sich die Phase geändert hat.
    @discardableResult
    public mutating func note(event: VLC4SignalTranslator.Event) -> Bool {
        guard let raw = Self.rawState(for: event) else { return false }
        return note(raw)
    }

    /// - Returns: `true`, wenn sich die Phase geändert hat.
    @discardableResult
    public mutating func note(_ raw: ArchiveSeamlessSwitch.RawState) -> Bool {
        let next: Phase
        switch (phase, raw) {
        case (.failed, _):
            return false
        case (.preparing, .playing):
            return false
        case (_, .error), (_, .ended), (_, .stopped), (_, .playing):
            next = .failed
        case (.preparing, .paused):
            next = .ready
        default:
            return false
        }
        guard next != phase else { return false }
        phase = next
        return true
    }
}

// MARK: - Mithörer (Plan 11.2 Punkt 2, 12.1, 12.6)

/// **Die „end of stream"-Meldung einer Bibliothek, an die Generation gebunden** (Plan 12.1).
///
/// Je Player gibt es eine eigene Bibliothek mit eigenem Mithörer; eine Meldung gehört damit genau
/// einem Player. VLC ruft `receive` auf eigenen Threads — der Zustand liegt deshalb hinter einer
/// Sperre, und jede Meldung wird **beim Eingang** mit der aktuellen Generation gestempelt. Wer
/// springt, lädt oder übernimmt, erhöht die Generation **vor** dem Aufruf an VLC; Meldungen älterer
/// Generation zählen nicht, und in den ersten `ArchiveTransferWatch.seekLockout` Sekunden danach
/// zählt keine (Sperrfrist). Gespeichert wird nur ein Ja/Nein — nie Text, nie eine Adresse.
public final class ArchiveTransferSignal: Sendable {
    /// Objektart und Text der Meldung, die die Stream-Filter-Kette (`prefetch`) am Ende der
    /// Übertragung schreibt. **Nicht das Modul:** VLCKit meldet für die statisch gelinkten Module als
    /// Modul durchgehend „libvlc“; unterscheidbar ist nur die Objektart. Seit VLCKit 4.0.0-a26 heißt sie
    /// „stream filter“ statt „stream“ (D0b Punkt 2; die Zeile kommt nur auf Stufe Debug, auch beim
    /// Abriss — Z6). Kein API-Vertrag: Fällt die Meldung mit einer anderen Fassung weg, kommt kein drittes
    /// Zeichen, und die App fällt still auf den Anschluss am Dateiende zurück (K4b). Den Vertrag gegen die
    /// echte Bibliothek prüft `VLCArchiveTransferContractHostedTests`.
    public static let objectType = "stream filter"
    public static let message = "end of stream"

    private struct State {
        var generation = 0
        var lockoutUntil: TimeInterval?
        var endOfStreamGeneration: Int?
    }

    private let state = Mutex(State())

    public init() {}

    /// Vergleicht im Speicher, ohne den Text zu behalten.
    public static func isEndOfStream(objectType: String?, message: String) -> Bool {
        objectType == Self.objectType && message == Self.message
    }

    public var generation: Int { state.withLock { $0.generation } }

    /// Vor jedem Sprung, Medienwechsel oder jeder Übernahme — **vor** dem Aufruf an VLC.
    /// - Returns: die neue Generation.
    @discardableResult
    public func advanceGeneration(nowUptime: TimeInterval) -> Int {
        state.withLock {
            $0.generation += 1
            $0.lockoutUntil = nowUptime + ArchiveTransferWatch.seekLockout
            $0.endOfStreamGeneration = nil
            return $0.generation
        }
    }

    /// Vom VLC-Thread. Stempelt beim Eingang; die Meldung selbst verlässt diese Funktion nie.
    public func receive(objectType: String?, message: String, nowUptime: TimeInterval) {
        guard Self.isEndOfStream(objectType: objectType, message: message) else { return }
        state.withLock {
            if let lockoutUntil = $0.lockoutUntil, nowUptime < lockoutUntil { return }
            $0.endOfStreamGeneration = $0.generation
        }
    }

    /// Liegt für die aktuelle Generation eine gültige Meldung vor?
    public var hasEndOfStreamForCurrentGeneration: Bool {
        state.withLock { $0.endOfStreamGeneration == $0.generation }
    }
}
