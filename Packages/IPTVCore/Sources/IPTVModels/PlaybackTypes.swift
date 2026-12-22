import Foundation

public enum StreamType: String, Sendable {
    case hls
    case ts
    case rtsp
    case rtmp
    case srt
    case dash
    /// Progressive Datei-Container, die AVKit nativ abspielt (mp4/m4v/mov) — B-422:
    /// solche VOD-Dateien gehören zum System-Player (inkl. PiP), nicht zu VLC.
    case nativeFile
    case unknown

    /// Einordnung einer Adresse — die EINZIGE Stelle, die aus einer URL einen `StreamType` macht.
    ///
    /// Liegt bewusst hier statt am `EngineRouter` (IPTVPlayback): Der Import (IPTVSync) muss beim
    /// Speichern einer M3U-Zeile dieselbe Einordnung treffen wie später die Wiedergabe — sonst
    /// widerspräche die gespeicherte Endung dem Weg, den der Player dann nimmt (B-583). Eine
    /// zweite, nachgebaute Kopie wäre unweigerlich auseinandergelaufen; `EngineRouter.streamType(for:)`
    /// ruft ebenfalls nur noch hier hinein.
    ///
    /// Prüf-Reihenfolge: erst die eindeutigen Protokoll-Schemata —
    /// ein rtsp/rtmp-Stream bleibt Protokoll-Stream, auch wenn sein Pfad auf .mp4 endet
    /// (AVKit spielt diese Protokolle nicht). Danach die Pfad-Endung, denn die
    /// absoluteString-Heuristiken darunter durchsuchen auch den Query-Teil und ein Token
    /// wie `?sig=abc.mpd` würde eine mp4-Datei sonst fälschlich zu VLC routen.
    public static func classify(url: URL) -> StreamType {
        let path = url.absoluteString.lowercased()
        if path.hasPrefix("rtsp://") { return .rtsp }
        if path.hasPrefix("rtmp://") { return .rtmp }
        // Pfad-Endung als spezifischstes Datei-Signal (B-422); Kollision mit HLS ist
        // unkritisch, beide Typen landen bei AVKit.
        if ["mp4", "m4v", "mov"].contains(url.pathExtension.lowercased()) { return .nativeFile }
        if path.contains(".m3u8") || path.contains("/hls/") { return .hls }
        if path.hasSuffix(".ts") || path.contains("mpegts") { return .ts }
        if path.contains(".mpd") { return .dash }
        return .unknown
    }
}

/// Läuft dieses Medium **fortlaufend** oder hat es einen Anfang und ein Ende? (B-674)
///
/// **Bewusst zwei Fälle und nicht die Katalog-Einteilung.** Der Player unterscheidet Film und
/// Serienfolge in keiner Hinsicht — beide haben eine Laufzeit, einen Fortschrittsbalken und ein
/// Ende. Reichte man ihm `ChannelKind` durch, kennte er eine Unterscheidung, die ihn nichts angeht,
/// und die nächste Verzweigung auf `.series` im Player wäre nur eine Frage der Zeit.
///
/// **Warum es nicht aus `StreamType` ableitbar ist:** Der beschreibt die Übertragungsart, nicht die
/// Inhaltsart. Genau diese Verwechslung war der erste, zurückgenommene Versuch an B-674 (`31bef657`):
/// `.ts` als Live-Signal zu lesen ist ein Fehlschluss — ein endlicher MPEG-TS-Film trägt dieselbe
/// Endung und hätte dadurch seinen Fortschrittsbalken verloren.
public enum MediaKind: String, Sendable {
    /// Fortlaufend, ohne Vorababfrage (`parse`) und ohne Film-Selbstheilung. Gilt auch für einen
    /// Abschnitt der laufenden Sendung „von vorn" (B-891): Er ist endlich und spulbar, bleibt aber
    /// `.live` — gespult wird dort über die Position aus `MediaItem.archiveSegmentDuration`, weil
    /// VLC ohne `parse` keine Länge kennt (Plan K3).
    case live
    /// Endlich, mit Laufzeit: Film, Serienfolge, heruntergeladene Datei.
    case onDemand
}

/// Wie viel Vorlauf der VLC-Weg puffert, bevor er zu spielen beginnt (B-671).
///
/// **Der Tausch, den diese Einstellung sichtbar macht:** Mehr Vorlauf überbrückt Einbrüche im Netz,
/// muss aber erst gefüllt werden — das Bild kommt später. Weniger Vorlauf startet schneller und
/// stockt früher. Beides lässt sich nicht gleichzeitig haben, deshalb entscheidet die Nutzerin.
///
/// **Nur beim Start wählbar:** Der Wert geht als Medien-Option in den Aufbau des Players. Eine
/// Änderung wirkt deshalb erst beim nächsten gestarteten Titel, nicht im laufenden Bild — das
/// gehört in den Hilfetext der Einstellung, sonst wirkt sie kaputt.
public enum PlaybackBufferLevel: String, CaseIterable, Identifiable, Sendable {
    /// VLCs eigener Vorgabewert. Wer heute zufrieden ist, merkt von der Einstellung nichts.
    case fastStart
    case standard
    case stable

    public var id: String { rawValue }

    /// Der Wert für VLCs `:network-caching`, in Millisekunden.
    ///
    /// **Absichtlich ein `switch` ohne `default`:** Eine künftig hinzukommende Stufe ohne Wert wäre
    /// eine Stufe, die nichts bewirkt — der Compiler soll sie einfordern.
    public var networkCachingMilliseconds: Int {
        switch self {
        case .fastStart: 1_000
        case .standard: 3_000
        case .stable: 8_000
        }
    }

    /// Die Werkseinstellung ist das heutige Verhalten (Nutzerentscheid 2026-08-09): Wer nichts
    /// umstellt, bekommt exakt den Start, den er kennt.
    public static let `default` = PlaybackBufferLevel.fastStart
}

/// Ob VLC den Hardware-Decoder benutzen darf (B-785).
///
/// **Der Schalter schaltet etwas AUS, nicht ein.** Auf iOS und tvOS dekodiert VLC bereits ueber
/// VideoToolbox — das ist der Werkszustand und in aller Regel der richtige. Dieser Regler
/// existiert fuer den umgekehrten Fall: Streams, deren Kodierung der Hardware-Decoder verstuemmelt
/// (Kloetzchen, gruenes Flackern, Standbild bei laufendem Ton). Dann bringt das langsamere
/// Software-Dekodieren ein sauberes Bild.
///
/// **Kein Qualitaets- oder Geschwindigkeitsregler.** Ausschalten kostet Rechenzeit und Akku und
/// kann auf hohen Aufloesungen ruckeln. Deshalb gehoert er unter „Erweitert" und wird als Werkzeug
/// fuer defekte Streams beschriftet, nicht als Verbesserung.
///
/// **Hier steht bewusst KEINE VLC-Option**: Dieses Paket ist
/// plattformneutral und soll von Playern nichts wissen. Die Uebersetzung in konkrete
/// Medien-Optionen liegt bei `VLCPlaybackConfiguration` in der App-Schicht, wo VLCKit ohnehin
/// lebt — sonst verfestigte das Modell eine Abhaengigkeit, die ein Playerwechsel teuer machte.
public enum HardwareDecodingSetting: String, CaseIterable, Identifiable, Sendable {
    /// VLCs eigene Vorgabe — Hardware-Decoder aktiv.
    case automatic
    /// Erzwungenes Software-Dekodieren (`avcodec-hw=none`).
    case disabled

    public var id: String { rawValue }

    public static let `default` = HardwareDecodingSetting.automatic
}

/// Wie VLC mit Halbbildern umgeht (B-785).
///
/// **Es gibt hier bereits eine Automatik** (B-670): Der Filter laeuft nur, wenn das Bildmaterial
/// sich selbst als Halbbild ausweist; sauber progressives Material kostet dadurch nichts. Dieser
/// Regler schafft also nichts Neues, sondern macht die vorhandene Automatik uebersteuerbar — fuer
/// die zwei Faelle, in denen sie danebenliegt:
/// - **Aus:** Material ist faelschlich als Halbbild gekennzeichnet; der Filter weicht das Bild
///   unnoetig auf.
/// - **An:** Material ist Halbbild, sagt es aber nicht; man sieht Kammartefakte an
///   Bewegungskanten.
public enum DeinterlaceSetting: String, CaseIterable, Identifiable, Sendable {
    /// Der Werkszustand seit B-670: Filter nur bei gekennzeichnetem Halbbild-Material.
    case automatic
    case alwaysOn
    case alwaysOff

    public var id: String { rawValue }

    public static let `default` = DeinterlaceSetting.automatic
}

/// Bevorzugte Tonspur-Sprache für Filme und Serien (B-810).
///
/// **Nur eine Vorgabe, kein Zwang:** Fehlt die gewählte Sprache im Stream, bleibt die Spur des
/// Players unangetastet. „Vorgabe" lässt den Player seine eigene Wahl — wer nichts umstellt,
/// merkt von der Einstellung nichts.
///
/// **Kuratierte Liste statt freier Eingabe:** Anbieter schreiben Spurennamen sehr unterschiedlich
/// (`Deutsch`, `ger`, `[DE]`, `German`). Die Auswahl hier sind bekannte Codes; die Zuordnung zu
/// Spurennamen liegt bei `AudioTrackLanguageMatcher` im Wiedergabe-Paket.
///
/// **Gerätelokal gedacht** (wie Puffer und Autoplay): Die passende Tonspur hängt oft am Gerät und
/// an der Playlist, nicht an einem Cloud-Profil.
public enum PreferredAudioLanguage: String, CaseIterable, Identifiable, Sendable {
    case automatic
    case de
    case en
    case fr
    case es
    case it
    case tr
    case pl
    case ru
    case nl
    case pt
    case ar

    public var id: String { rawValue }

    public static let `default` = PreferredAudioLanguage.automatic
}

public extension ChannelKind {
    /// Die Übersetzung der Katalog-Einteilung in das, was den Player betrifft (B-674).
    ///
    /// **Eine Stelle statt zwei:** Beide Aufrufer, die aus einem Katalog-Eintrag ein `MediaItem`
    /// bauen, brauchen dieselbe Zuordnung. Zwei Kopien liefen früher oder später auseinander —
    /// dieselbe Begründung wie bei `StreamType.classify(url:)` darüber.
    ///
    /// **Absichtlich ein `switch` ohne `default`**: Eine Kurzform wie
    /// `self == .live ? .live : .onDemand` ordnete jede künftige Katalog-Art stillschweigend als
    /// „hat eine Laufzeit" ein — und ein Test kann das nicht auffangen, weil er denselben
    /// Kurzschluss nachbauen müsste. So zwingt der Compiler zur Entscheidung; dieselbe Regel wie
    /// bei `DownloadEvent.attemptID` und `diagnosticName`.
    var mediaKind: MediaKind {
        switch self {
        case .live: .live
        case .vod, .series: .onDemand
        }
    }
}

public struct MediaItem: Sendable, Equatable {
    public var id: String
    public var title: String
    public var url: URL
    public var streamType: StreamType
    /// **Ohne Vorgabewert, und das ist Absicht** (B-674): Ein Standardwert hieße, dass ein künftig
    /// hinzukommender Wiedergabeweg die Frage stillschweigend falsch beantworten kann — und der
    /// Fehler, den dieser Eintrag behebt, käme lautlos zurück. Der Compiler zwingt jede Aufrufstelle
    /// zu einer Einordnung; dieselbe Regel wie bei `DownloadEvent.attemptID`.
    public var kind: MediaKind
    /// Schlüssel für die gemerkte Tonspur einer Serie (B-811). Nur bei Serienfolgen gesetzt —
    /// Filme und Live bleiben `nil`, damit die Erinnerung nicht über Serien hinweg wandert.
    public var audioMemoryKey: String?
    /// Anfrage-Header aus der Playlist (B-893). Nur zur Laufzeit; wird nirgends gespeichert.
    /// Gesetzt → der Sender läuft immer über VLC (siehe `EngineRouter`).
    public var requestHints: StreamRequestHints?
    /// B-891: Die zugesagte Länge eines Archiv-Abschnitts in Sekunden (= angefragte Minuten × 60).
    /// Nur Laufzeit, nie gespeichert. Gesetzt → die Engine spult über die Position aus dieser
    /// Zusage, solange sie selbst keine Länge kennt; als Dauer meldet sie den Wert bewusst NICHT
    /// (sonst könnte das Ende-Tor ein echtes Dateiende verwerfen, Plan K3). `nil` außerhalb des Archivs.
    public var archiveSegmentDuration: TimeInterval?
    /// B-930 V1.2: Soll-Laufzeit in Sekunden aus einer unabhängigen Quelle (eigene VLC-Länge,
    /// Anbieterdaten, Metadaten). Nur Laufzeit, nie gespeichert, nie synchronisiert (`MediaItem`
    /// ist weder `Codable` noch ein SwiftData-Modell). Dient allein dem Ende-Urteil und der
    /// Ansatzstelle eines Neuansatzes — nie der Anzeige oder dem Fortsetzpunkt (U4).
    public var expectedDuration: TimeInterval?

    public init(
        id: String,
        title: String,
        url: URL,
        streamType: StreamType,
        kind: MediaKind,
        audioMemoryKey: String? = nil,
        requestHints: StreamRequestHints? = nil,
        archiveSegmentDuration: TimeInterval? = nil,
        expectedDuration: TimeInterval? = nil
    ) {
        self.id = id
        self.title = title
        self.url = url
        self.streamType = streamType
        self.kind = kind
        self.audioMemoryKey = audioMemoryKey
        self.requestHints = requestHints
        self.archiveSegmentDuration = archiveSegmentDuration
        self.expectedDuration = expectedDuration
    }
}

public enum PlaybackError: Error, Sendable, Equatable {
    case loadFailed(String)
    case engineUnavailable
}

public enum PlaybackState: Equatable, Sendable {
    case idle
    case loading
    case playing
    case paused
    case buffering
    case failed(PlaybackError)
    /// Das Medium wurde **zu Ende gespielt** (B-604) — die Grundlage für „nächste Folge automatisch".
    ///
    /// **Warum ein eigener Fall und keine Wiederverwendung von `.idle`:** `.idle` trägt drei
    /// Bedeutungen — Initialzustand beider Engines, Zustand nach `teardown()` und (früher) das
    /// Wiedergabeende. Ein Verbraucher, der daraus „zu Ende gespielt" ableiten wollte, müsste
    /// nebenher Buch führen, ob vorher Wiedergabe lief — genau die Sorte Koordinationszustand, die
    /// in diesem Projekt wiederholt Fehler produziert hat. `.ended` ist die explizite Nachbedingung.
    ///
    /// **Terminal bis zum nächsten `load()`:** Beide Engines garantieren, dass auf `.ended` kein
    /// nachlaufendes `.paused`/`.buffering` o. Ä. mehr folgt (AVKit pausiert intern am Ende, VLC
    /// meldet Nachzügler) — erst ein neues Laden setzt den Zustand zurück. Ohne diese Regel könnte
    /// ein Beobachter das Ende verpassen, je nachdem, welcher Melde-Hop zuerst eintrifft.
    case ended
}

public typealias AudioTrackID = String
public typealias SubtitleTrackID = String
