import Foundation
import SwiftData

/// Sichtbarer Zustand eines rein lokalen Offline-Downloads. Die Rohwerte bleiben speicherbar,
/// damit SwiftData-Prädikate nicht auf Enums angewiesen sind.
///
/// **`preparing` und `finishing` sind kurzlebig, aber persistiert** — genau sie machen die
/// Absturzfenster abgleichbar: „Auftrag erzeugt, aber Prozess starb vor dem Vermerk" und „Datei
/// übernommen, aber Prozess starb vor der Endablage" sind sonst nicht von einem hängenden
/// Transfer zu unterscheiden.
///
/// **Zwei Zustände des Vorgängerentwurfs fehlen bewusst** (B-624-Neuentwurf):
/// `waitingForWiFi` wird aus `queued`
/// plus Netzlage ABGELEITET statt gepflegt — das spart eine Übergangsfamilie in beide Richtungen.
/// Und `cleanupFailed` entfällt, weil der Kehraus beim Start Dateien nach der Artefakt-Regel des
/// Zustands behält statt nach Pfadfeldern: Ein gescheitertes Löschen ist damit ein
/// vorübergehendes Anzeige-Delta statt eines dauerhaften Lecks.
public enum DownloadStatus: String, Codable, Sendable, CaseIterable {
    case queued
    /// Für den Start reserviert; die Versuchskennung ist geprägt, ein Systemauftrag existiert noch nicht.
    case preparing
    case downloading
    /// Der Systemauftrag war beim Startabgleich nicht mehr auffindbar — **ohne Beweis darüber, ob
    /// er fertig wurde oder abriss.**
    ///
    /// Der Zustand existiert genau wegen dieser Ungewissheit: Ein fertiger Hintergrundtransfer
    /// verschwindet aus der Auftragsliste, **bevor** seine Abschlussmeldung zugestellt ist. Wer in
    /// diesem Moment `failed` schriebe und die Versuchskennung freigäbe, hätte kein Ziel mehr für
    /// die Sekunden später eintreffende Meldung — die fertige Datei würde als herrenlos gelöscht
    /// und der Film erneut geladen (B-624).
    ///
    /// Deshalb hält `interrupted` als einziger nicht-laufender Zustand die Versuchskennung **und**
    /// die Zwischenablage: Er ist die ehrliche Aussage „unterbrochen, Beweis steht noch aus" statt
    /// einer Behauptung. Trifft die Meldung doch ein, heilt die Zeile nach `finishing`; bleibt sie
    /// aus, entscheidet die Nutzerin über Wiederholen oder Entfernen.
    case interrupted
    /// Abbruch angefordert; erst das Terminalereignis entscheidet zwischen Abschluss und Warteschlange.
    case preempting
    /// **Der Zugang wird gerade anderswo genutzt, die Zeile wartet auf die Nutzerin** (B-859).
    ///
    /// Eigener Zustand statt `queued` mit Merker, weil `queued` die Bytes nullt und der Claim eine
    /// neue Versuchskennung prägt — beides zerstörte den Fortsetzungsblock, der an genau diese
    /// Kennung gebunden ist. `suspended` hält Kennung und Byte-Stand, belegt aber keinen
    /// Transfer-Platz und führt keinen Systemauftrag.
    case suspended
    /// Nutzerabbruch angefordert; der Slot bleibt bis zum Terminalereignis belegt.
    case cancelling
    /// Löschen angefordert; die Absicht überlebt einen Neustart bis zur endgültigen Entfernung.
    case removing
    /// Datei übernommen, Prüfung und Endablage stehen aus.
    case finishing
    case completed
    case failed
    case cancelled
}

/// Warum ein Auftrag gescheitert ist — typisiert statt als freie Zeichenkette.
///
/// Die Trennung trägt Bedeutung für den Nutzer: `unsupportedFormat` ist endgültig (das Format
/// ändert sich beim nächsten Versuch nicht), alles andere ist ein Zustand, den ein erneuter
/// Versuch auflösen kann. Nie die Transportfehlermeldung selbst, weil sie bei tokenisierten
/// Quellen die vollständige Adresse enthalten kann (ADR 0002).
public enum DownloadFailureReason: String, Codable, Sendable, CaseIterable {
    case networkUnavailable
    case timedOut
    case storageUnavailable
    case transferFailed
    case transferInterrupted
    /// Der Endpunkt liefert ein Inhaltsverzeichnis (HLS/DASH) statt einer Datei.
    case unsupportedFormat
    /// Die Antwort war erkennbar kein Medium — etwa eine Fehlerseite mit Status 200.
    case notMedia
    case sourceUnavailable
    case fileMissing
}

/// Warum eine Zeile in `suspended` wartet (B-859). Typisiert, damit die Oberfläche den Grund
/// nennen kann, ohne ihn aus anderen Feldern zu raten.
public enum DownloadSuspensionReason: String, Codable, Sendable, CaseIterable {
    /// Der Zugang des Anbieters verträgt nur eine Verbindung und wird gerade anderswo genutzt.
    /// Es gibt keinen automatischen Neuversuch: Erst „Jetzt fortsetzen" gibt die Zeile frei.
    case accessContended
    /// Die eigene Wiedergabe derselben Quelle hat Vorfahrt. Der Fall wird erst mit PR 2 von B-859
    /// verdrahtet; der Wert steht hier, damit das Schema nur einmal wächst.
    case ownPlayback
    /// Ein anderes eigenes Gerät nutzt denselben Anbieter-Zugang (B-860): spielt es oder lädt es,
    /// wartet diese Zeile und setzt von selbst fort, sobald die Fremdbelegung endet. Neutral
    /// benannt, weil auch ein fremder Download (nicht nur eine Wiedergabe) der Grund sein kann.
    /// Der Rohwert steht im lokalen Download-Store; ihn später umzubenennen hieße Migration.
    case remoteDevice
}

/// Rein lokale Registry einer heruntergeladenen Datei. Weder Stream-Adresse noch Zugangsdaten
/// gehören hier hinein: Beide dürfen ausschließlich so lange beim Systemtransfer existieren, wie
/// der konkrete Auftrag läuft (ADR 0002).
///
/// **Kein `@Attribute(.unique)`** — Doppelanlagen verhindert die Serialisierung im
/// `DownloadRegistry`-Aktor, nicht der Store.
@Model
public final class DownloadedMedia {
    public var id: UUID = UUID()
    /// Dieselbe Inhaltsidentität wie `WatchProgress`; Offline- und Online-Wiedergabe teilen damit
    /// einen Fortschritt, obwohl die lokale Datei keine Provider-Adresse mehr braucht.
    public var streamID: String = ""
    public var sourceID: UUID?
    public var kindRawValue: String = ChannelKind.vod.rawValue
    public var displayTitle: String = ""
    public var episodeSeriesTitle: String?
    public var containerExtension: String?
    /// Token-stabiler Zweitschlüssel der M3U-Quelle — **kein** Adressbestandteil und keine
    /// Zugangsdaten, ADR 0002 bleibt gewahrt.
    ///
    /// Er muss hier liegen: Ein wartender Auftrag wird
    /// später allein aus dieser Zeile neu aufgebaut. Wechselt der Anbieter in der Zwischenzeit
    /// seine Tokens, findet der Resolver den Titel ohne diesen Schlüssel nicht mehr wieder — der
    /// Download scheitert, und jeder erneute Versuch scheitert identisch. Bei Xtream `nil`; dort
    /// entsteht die Adresse rechnerisch.
    ///
    /// **Er dient NICHT der Wiedererkennung.** Doppelanlagen werden allein über die exakte
    /// Kennung erkannt (Nutzerentscheid 2026-08-03): Der Schlüssel verwirft die Query der
    /// Adresse, und bei Playlists, deren Query die Auswahl trägt, würde er zwei verschiedene
    /// Titel für denselben halten.
    public var normalizedStreamKey: String?
    /// Die Kennung des LAUFENDEN Versuchs — der Anker der gesamten Nebenläufigkeit.
    ///
    /// Jede Meldung eines Systemauftrags trägt die Kennung des Versuchs, aus dem sie stammt, und
    /// wird nur ausgeführt, wenn sie mit diesem Feld übereinstimmt. Geprägt wird sie beim
    /// Übergang nach `preparing`, zurückgezogen bei jedem Verlassen eines aktiven Zustands —
    /// jeweils innerhalb derselben Transaktion. Eine verspätete Meldung eines abgebrochenen
    /// Versuchs findet danach niemanden mehr.
    public var currentAttemptID: UUID?
    /// Ausschließlich Dateiname unter dem app-eigenen Download-Verzeichnis, nie eine URL und nie
    /// ein absoluter Gerätepfad — Letzterer zeigte nach einem App-Update ins Leere.
    public var relativeFilePath: String?
    public var byteCount: Int64 = 0
    public var expectedByteCount: Int64?
    /// Die beim bewussten Start bestätigte Netzfreigabe. Sie darf beim Wechsel zurück in die
    /// Warteschlange nicht verloren gehen und wird nie stillschweigend entzogen.
    public var allowsCellular: Bool = false
    /// Der letzte Versuch dieser Zeile hat auf dem **teuren** Pfad kein einziges Byte geliefert
    /// (B-676). Solange die Marke steht, wird dort nicht erneut gestartet.
    ///
    /// **Warum eine eigene Marke und nicht das Zurücknehmen der Freigabe:** `allowsCellular` ist
    /// die Antwort der Nutzerin und monoton — sie stillschweigend zu entziehen hieße, eine bewusste
    /// Bestätigung zu verwerfen, und der Einstellungs-Schalter „Mobilfunk dauerhaft erlauben"
    /// erteilte sie beim nächsten Umlegen sofort wieder. Die Zeile liefe dann in dieselbe Minute
    /// Stillstand zurück, aus der sie gerade kam.
    ///
    /// **Sie sagt etwas über den teuren Pfad aus, nicht über die Zeile an sich:** Im WLAN ist sie
    /// gegenstandslos (`DownloadPolicy.isRunnable`), und der nächste Anlauf löscht sie
    /// (`DownloadRegistry.mutate`). Damit heilt sie sich selbst, sobald der Download irgendwo
    /// tatsächlich anläuft.
    ///
    /// Additiv mit Vorgabewert: Bestandsinstallationen bekommen eine Lightweight-Migration des
    /// **lokalen** Stores; `DownloadedMedia` wandert nie über CloudKit.
    public var cellularStalled: Bool = false
    /// Der **laufende** Versuch dieser Zeile nutzt eine selbst synthetisierte IPv6-Adresse
    /// (B-676, ADR 0004).
    ///
    /// **Kein Adressinhalt, nur ein Wahrheitswert** — ADR 0002 bleibt gewahrt. Die Adresse selbst
    /// lebt ausschließlich im Scope ihres Start-Durchlaufs.
    ///
    /// **Warum sie überhaupt persistiert wird:** Eine synthetisierte Adresse ist nur im Netz ihrer
    /// Entstehung routbar. Wechselt die Netzklasse auf unbeschränkt, muss dieser Versuch verdrängt
    /// und **roh** neu gestartet werden — sonst entstünde genau der stumme Hänger, den der Heilweg
    /// beseitigen sollte, nur andersherum. Die Regel muss diesen Versuch auch nach einem Kaltstart
    /// erkennen können, und dafür genügt kein Prozessspeicher.
    ///
    /// Die Nachbedingung hält sie an einen laufenden Versuch gebunden: Jeder Zustand ohne
    /// Versuchskennung löscht sie (`DownloadRegistry.mutate`).
    public var cellularSynthesized: Bool = false
    public var statusRawValue: String = DownloadStatus.queued.rawValue
    public var failureReasonRawValue: String?
    public var createdAt: Date = Date()
    public var updatedAt: Date = Date()

    public var kind: ChannelKind {
        get { ChannelKind(rawValue: kindRawValue) ?? .vod }
        set { kindRawValue = newValue.rawValue }
    }

    public var status: DownloadStatus {
        get { DownloadStatus(rawValue: statusRawValue) ?? .failed }
        set { statusRawValue = newValue.rawValue }
    }

    public var failureReason: DownloadFailureReason? {
        get { failureReasonRawValue.flatMap(DownloadFailureReason.init(rawValue:)) }
        set { failureReasonRawValue = newValue?.rawValue }
    }

    /// Die Adresse des **Anbieterbildes**, festgehalten im Moment des Anlegens (B-695).
    ///
    /// **Warum das hier steht und nicht nachträglich aus dem Katalog geholt wird:** Ein Download
    /// ist ein Offline-Artefakt. Sein Bild an den lebenden Katalog zu hängen, hieß, es an etwas zu
    /// binden, das sich unter ihm wegbewegt — ein Katalog-Refresh benennt Zeilen um oder entfernt
    /// sie, eine gelöschte Quelle nimmt sie ganz mit. Der nachträgliche Nachschlag hat zusätzlich
    /// drei Fehler produziert (fremder Nummernraum bei Xtream-Folgen, ausgeblendete
    /// Anbietergruppen, überzogene Reihenfolge-Zusage). Beim Anlegen ist die Adresse dagegen
    /// einfach bekannt.
    ///
    /// **Ausschließlich das Anbieterbild, nie eine TMDB-Adresse.** Die Anreicherung bleibt
    /// Laufzeitsache der Anzeige mit ihrer eigenen Regel (`DownloadArtworkPlan`) — sie hängt am
    /// Opt-in und darf sich nicht in eine gespeicherte Zeile einbrennen.
    ///
    /// **ADR 0002 bleibt gewahrt:** Eine Bildadresse ist weder Stream-Adresse noch Zugangsdaten;
    /// derselbe String liegt heute schon im lokalen Katalog-Zwischenspeicher.
    ///
    /// **`nil` heißt „unbekannt", nicht „kein Bild".** Bestandszeilen tragen es nie, und ein
    /// Anbieter ohne Bild lässt es leer — beide fallen deshalb weiter auf den Katalog-Nachschlag
    /// zurück. Ein Leerstring als Sentinel wäre genau die Sorte Behauptung, gegen die die Anzeige
    /// sonst prüft.
    ///
    /// **Schnappschuss-Semantik, bewusst:** Wechselt der Anbieter später sein Cover, behält diese
    /// Zeile das alte. Additiv und optional — Lightweight-Migration des **lokalen** Stores;
    /// `DownloadedMedia` wandert nie über CloudKit.
    public var providerArtworkURL: String?

    public init(
        streamID: String,
        sourceID: UUID,
        kind: ChannelKind,
        displayTitle: String,
        episodeSeriesTitle: String? = nil,
        containerExtension: String? = nil,
        normalizedStreamKey: String? = nil,
        allowsCellular: Bool = false,
        providerArtworkURL: String? = nil
    ) {
        self.streamID = streamID
        self.sourceID = sourceID
        self.kindRawValue = kind.rawValue
        self.displayTitle = displayTitle
        self.episodeSeriesTitle = episodeSeriesTitle
        self.containerExtension = containerExtension
        self.normalizedStreamKey = normalizedStreamKey
        self.allowsCellular = allowsCellular
        self.providerArtworkURL = providerArtworkURL
    }
}
