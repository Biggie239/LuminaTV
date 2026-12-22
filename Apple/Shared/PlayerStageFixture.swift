#if DEBUG
import Foundation
import IPTVModels
import IPTVPlayback
import SwiftUI

/// Prüfstand der Player-Zustände (B-898 R9-1, nur DEBUG, nur Sichtprüfung und Abnahme).
///
/// Startargumente (gelesen nur aus den Argumenten, nie aus `UserDefaults`; Muster `TVArchivePlayerFixture`):
/// - `-UITestPlayerStage <Zustand>`: welche Fläche gezeigt wird (siehe `State`; `tv…` nur auf dem Apple TV).
/// - `-UITestPlayerImage white|black|gradient`: das Testbild unter durchsichtigen Flächen (Vorgabe `gradient`).
/// - `-UITestPlayerAppMode light|dark`: App-Modus, wie ihn `AppEntryView` setzt (ohne Angabe: System).
///
/// Der Prüfstand zeigt die **echten** Ansichten mit erfundenen Werten — ohne Sitzung, Engine, Netz und Jugendschutz,
/// nie mit echten Titeln. Kein Produktionsschalter: Im Release-Build gibt es weder Argument noch Code.
enum PlayerStageFixture {
    /// Die Zustände. Was nicht über echte Ansichten erreichbar ist, steht nicht hier, sondern im PR (Tabelle).
    enum State: String, CaseIterable {
        // Auf beiden Plattformen.
        case laden, fehler, fehlerVonVorn, wartekarte, verdraengt, countdown, radio
        // Fehleransicht mit drittem Knopf „Andere Fassung wählen“ (B-908 P4e-2, Leinwand-Optik R9-5).
        case fehlerFassung
        // Radio-Fläche mit erzeugtem Testlogo (R9-5, `PlayerStageRadioLogos`): dunkel, hell (je auf durchsichtigem Grund), bunt (deckend).
        case radioLogoDunkel, radioLogoHell, radioLogoBunt
        // Kapsel „Überspringen“ / „Nächste Folge“ als rein visuelle Teilansicht (R9-5, `PlayerStageCapsule`); die Zählung mit Fokus auf
        // dem Hauptknopf bzw. auf „Abbrechen“ (Fokus nur auf dem Apple TV sichtbar).
        case kapselUeberspringen, kapselNaechsteFolge, kapselZaehlung, kapselZaehlungAbbrechen
        // Nur iPhone und iPad (die Bedienung ist dort eine reine Anzeige mit Rückrufen).
        case film, serie, live, liveVonVorn, zeitversetzt, blattSpuren, blattInfo, blattSender
        // Markierung von Intro, Rückblick und Abspann auf der Spulleiste (R9-7, `PlayerStageMarks`): 90-Minuten-Folge mit allen drei
        // Arten bzw. 2-Stunden-Folge mit 5-Sekunden-Intro (Mindestbreite, Randfall F6).
        case serieMarken, serieMarkenKurz
        // Nur Apple TV (R9-4): die echte Bedienung `TVPlayerOverlay` und die Panels mit erfundenen Werten. `tvFilmOhneDauer`
        // ist der Fall „Dauer unbekannt“ (Fokusring an der Spur), `tvLive` die Live-Bedienung mit eingebetteter Live-Zeile,
        // `tvZapKarte` die eigenständige Banner-Karte mit Nachbarn (Zappen ohne Bedienung).
        case tvFilm, tvFilmOhneDauer, tvLive, tvZapKarte, tvBlattSpuren, tvBlattInfo
        // R9-7: dieselben zwei Markierungs-Zustände auf dem Apple TV.
        case tvSerieMarken, tvSerieMarkenKurz
        // `tvRadio` (R9-5): die Radio-Fläche mit der Live-Bedienung darüber (Wege wie Live, Fokusprotokoll Schritt 13).
        case tvRadio
        // Kettenprobe der drei Dialog-Träger (siehe `PlayerStageDialogProbe`); nicht die echten Träger.
        case dialogDownload, dialogGeraet, dialogVerdraengt

        var isPhoneOnly: Bool {
            switch self {
            case .film, .serie, .live, .liveVonVorn, .zeitversetzt, .blattSpuren, .blattInfo, .blattSender, .serieMarken, .serieMarkenKurz: true
            default: false
            }
        }

        var isTVOnly: Bool {
            switch self {
            case .tvFilm, .tvFilmOhneDauer, .tvLive, .tvZapKarte, .tvBlattSpuren, .tvBlattInfo, .tvRadio, .tvSerieMarken, .tvSerieMarkenKurz: true
            default: false
            }
        }
    }

    enum Backdrop: String {
        case white, black, gradient
    }

    /// App-Modus des Prüfstands (spiegelt `AppearanceMode`, aber nur aus dem Startargument).
    enum AppMode: String {
        case light, dark

        var colorScheme: ColorScheme { self == .light ? .light : .dark }
    }

    struct Configuration: Equatable {
        let state: State
        let backdrop: Backdrop
        let appMode: AppMode?
    }

    static let stageArgument = "-UITestPlayerStage"
    static let imageArgument = "-UITestPlayerImage"
    static let appModeArgument = "-UITestPlayerAppMode"

    static func requested(in arguments: [String] = ProcessInfo.processInfo.arguments) -> Configuration? {
        guard let raw = value(after: stageArgument, in: arguments), let state = State(rawValue: raw) else { return nil }
        let backdrop = value(after: imageArgument, in: arguments).flatMap(Backdrop.init(rawValue:)) ?? .gradient
        let appMode = value(after: appModeArgument, in: arguments).flatMap(AppMode.init(rawValue:))
        return Configuration(state: state, backdrop: backdrop, appMode: appMode)
    }

    private static func value(after argument: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: argument), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }
}

/// Erfundene Abschnitte des Prüfstands für die Markierung (R9-7), über den **echten** Bauweg `EpisodeSegmentMarks(segments:duration:)`
/// (Plausibilität und Normierung wie in der Sitzung). Nie echte Daten.
enum PlayerStageMarks {
    /// 90-Minuten-Folge (5400 s): Rückblick 40–130 (bei Position 754 schon gespielt, von Amber gedeckt), Intro 700–790 (der Knopf steht
    /// darauf), Abspann die letzten 180 s.
    static let normal = EpisodeSegmentMarks(
        segments: EpisodeSegments(
            intro: SkipSegment(kind: .intro, start: 700, end: 790),
            recap: SkipSegment(kind: .recap, start: 40, end: 130),
            outro: SkipSegment(kind: .outro, start: 5220, end: 5400)
        ),
        duration: 5400
    )

    /// 2-Stunden-Folge (7200 s) mit 5-Sekunden-Intro 735–740 (Mindestbreite, Randfall Fassung 2 F6: Bei Position 754 steht die
    /// Füllung 14 s hinter dem Ende, es darf kein heller Rest vor ihr bleiben) und Abspann die letzten 150 s.
    static let short = EpisodeSegmentMarks(
        segments: EpisodeSegments(
            intro: SkipSegment(kind: .intro, start: 735, end: 740),
            outro: SkipSegment(kind: .outro, start: 7050, end: 7200)
        ),
        duration: 7200
    )
}
#endif
