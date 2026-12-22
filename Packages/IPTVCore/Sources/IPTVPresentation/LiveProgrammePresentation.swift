import Foundation
import IPTVEPG

/// **Anzeige- und Ansage-Zustand einer Live-Senderzeile** (B-787).
///
/// Entscheidet ohne SwiftUI-Bezug und rein testbar, was eine Senderzeile in welchem Slot zeigt
/// und was sie VoiceOver ansagt: ob die Hauptzeile die laufende Sendung oder — mangels Programm —
/// den Sendernamen traegt, ob darueber noch eine kleine sekundaere Namenszeile Platz hat, ob ein
/// Fortschrittsbalken erscheint und ob eine „Gleich"-Zeile folgt. Texte bleiben Sache der App
/// (Lokalisierung, Formatierung); dieser Typ liefert nur Rohtitel, Zeitpunkte und Flags.
///
/// **Warum ein eigenes Modul**: Weder `IPTVEPG` noch
/// `IPTVDesignSystem` ist der richtige Ort. Der EPG-Kern soll keine Anzeigehierarchie einer
/// App-Zeile kennen — er bleibt bei Programmdaten und Zeitrechnung, `LiveProgrammeLayout.progress`
/// ist und bleibt dort die kanonische Fortschrittsformel. Das Design-System ist laut
/// `Architecture.md` auf DesignTokens, ScreenState und Atome OHNE Abhaengigkeiten begrenzt; eine
/// Kante dorthin haette jedes Design-Atom transitiv vom EPG abhaengig gemacht. Und `Apple/Shared`
/// haette die vier Falltests in die app-gebundenen iOS-Tests verschoben, die laut `project.yml`
/// im Simulator regelmaessig klemmen, und tvOS ohne Abdeckung gelassen.
///
/// **Eine Quelle fuer Anzeige UND Ansage.** Genau daran hing der Fund aus PR #474/#476: Solange
/// die Ansage ihre eigene Bedingung mitbrachte, konnte sie von der sichtbaren Zeile abweichen —
/// bei einer Programmluecke zeigte die Zeile „Gleich: …" an, VoiceOver verschwieg es.
public struct LiveProgrammePresentation: Sendable, Equatable {
    /// Der Sendername — fuer die Ansage immer vorhanden, unabhaengig davon, ob die Hauptzeile ihn
    /// selbst zeigt oder gerade eine laufende Sendung traegt.
    public let channelName: String
    /// Text der Hauptzeile: laufende Sendung, sonst der Sendername.
    public let mainLine: String
    /// `true`, wenn die Hauptzeile die laufende Sendung zeigt — dann gehoert darueber die kleine
    /// Sendername-Zeile. `false` heisst: die Hauptzeile TRAEGT bereits den Sendernamen, die kleine
    /// Zeile entfaellt (Nutzerentscheid 2026-09-04: kein grosses „Live" wie in der Vorlage, weil
    /// ein Grossteil der Sender ohne EPG sonst nur diese Zeile zeigte).
    public let showsChannelNameAboveMain: Bool
    /// Zeigt die App den Fortschrittsbalken der laufenden Sendung?
    public let showsProgress: Bool
    /// Rohtitel der naechsten Sendung, `nil` wenn keine „Gleich"-Zeile erscheinen soll.
    ///
    /// **Einzige Quelle fuer „wird die naechste Sendung erwaehnt?"** — sowohl fuer die sichtbare
    /// Zeile als auch fuer die Ansage. Ein Aufrufer, der stattdessen selbst `now != nil` prueft,
    /// baut eine zweite Bedingung, die von dieser hier abweichen kann: bei einer Luecke
    /// (`now == nil`, `next != nil`) ist `nextTitle` gesetzt, obwohl keine laufende Sendung
    /// existiert — genau der Fall, den die Zeile sichtbar zeigt.
    public let nextTitle: String?
    /// Beginn der nächsten Sendung (B-898 R8a-2, N8: „Danach 21:15 · Titel“), `nil` wenn `nextTitle` `nil` ist.
    /// Die App formatiert daraus die Uhrzeit — für die sichtbare Zeile **und** die Ansage aus derselben Quelle.
    public let nextStart: Date?
    /// Titel der laufenden Sendung fuer die Ansage, `nil` ohne laufende Sendung — woertlich
    /// dasselbe Feld, aus dem auch `mainLine` im Fall `now != nil` gespeist wird.
    public let nowTitle: String?
    /// Ende der laufenden Sendung fuer die Ansage, `nil` ohne laufende Sendung. Die App formatiert
    /// daraus „bis HH:mm"; das Paket kennt keine Lokalisierung/Formatierung.
    public let nowStop: Date?

    /// **Der einzige Weg hinein**: Es gibt bewusst keinen oeffentlichen
    /// Initializer. Gueltig sind ausschliesslich die Kombinationen, die diese Fabrik erzeugt —
    /// ein offener Initializer erlaubte etwa Fortschritt ohne laufende Sendung oder eine
    /// Hauptzeile, die von den Ansagefeldern abweicht. Genau die Divergenz soll dieser Typ
    /// verhindern. Der von Swift erzeugte speicherweise Initializer bleibt intern; die Tests
    /// nutzen ihn nicht, sie gehen ebenfalls durch die Fabrik.
    ///
    /// Vier Faelle (siehe `LiveProgrammePresentationTests`): kein Programm, nur `now`,
    /// `now`+`next`, und die Luecke (`next` ohne `now`) — in den letzten beiden bleibt `nextTitle`
    /// erhalten, nur `now` entscheidet ueber Hauptzeile, Balken und `nowTitle`/`nowStop`.
    public static func make(for nowNext: NowNext?, channelName: String) -> LiveProgrammePresentation {
        guard let now = nowNext?.now else {
            return LiveProgrammePresentation(
                channelName: channelName,
                mainLine: channelName,
                showsChannelNameAboveMain: false,
                showsProgress: false,
                nextTitle: nowNext?.next?.title,
                nextStart: nowNext?.next?.start,
                nowTitle: nil,
                nowStop: nil
            )
        }
        return LiveProgrammePresentation(
            channelName: channelName,
            mainLine: now.title,
            showsChannelNameAboveMain: true,
            showsProgress: true,
            nextTitle: nowNext?.next?.title,
            nextStart: nowNext?.next?.start,
            nowTitle: now.title,
            nowStop: now.stop
        )
    }
}
