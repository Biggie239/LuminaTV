import Foundation
import IPTVModels

/// Gemeinsame Sender-Zuordnung und Fortschrittsrechnung für Live-Programmzeilen.
public enum LiveProgrammeLayout: Sendable {
    /// Die kanonische Kennung eines Senders, sofern er eine trägt.
    ///
    /// **Seit B-707 ist sie nicht mehr die einzige Zuordnung.** Findet sie nichts — oder gibt es
    /// gar keine —, zieht der Lesepfad zusätzlich den Sendernamen heran, buchstabengenau. Ein
    /// unscharfes Namensmatching gibt es weiterhin nicht.
    public static func queryTVGID(_ tvgID: String?) -> String? {
        EPGChannelID.normalized(tvgID)
    }

    /// **Woran die Oberfläche einen Sender für den Programmführer festmacht** (B-707).
    ///
    /// Bis B-707 war das immer die Kennung — und Sender ohne Kennung fragten gar nicht erst nach
    /// einem Programm. Bei einer der Testquellen ist das die Mehrheit; genau dort liegt der grösste
    /// Teil des Gewinns (Nutzerentscheid 2026-08-11).
    ///
    /// **Der Schlüssel liegt in EINER Funktion**, weil er an fünf Bildschirmen gebraucht wird und
    /// überall derselbe sein muss: Wer hier anders schlüsselt als dort, füllt zwei Zwischenspeicher
    /// mit derselben Frage — und einer davon bleibt leer.
    ///
    /// **Diese Funktion ist ausserhalb von `IPTVEPG` der EINZIGE Weg zu einem `ChannelLookup`**,
    /// weil dessen Initialisierer modulintern bleibt. Das ist der Kern der Lösung und nicht bloss
    /// Kapselung: Solange der Zwischenspeicher irgendeine Zeichenkette als Sender-Identität
    /// annahm, war jeder Aufrufer, der die Regel nicht kannte, formal richtig — und genau so
    /// entstand zweimal derselbe Fehler. Jetzt meldet der Übersetzer einen
    /// übersehenen Leseweg, statt dass ihn jemand findet.
    /// **`epgName` ist der `tvg-name` der Playlist-Zeile** und wird VOR dem Anzeigenamen probiert
    /// (B-707). Playlisten schmücken ihren Anzeigenamen („UK: BBC One HD"), während
    /// dieses Feld den nackten Sendernamen trägt („BBC One") — und genau der steht im XMLTV-Feed.
    ///
    /// **Keine Aufweichung der Regel:** Beide Namen werden buchstabengenau verglichen
    /// (Nutzerentscheid 2026-08-11); dies ist ein zweiter EXAKTER Schlüssel, keine Ähnlichkeit.
    /// Der `tvg-name` gewinnt, weil ihn der Playlist-Autor zweckgebunden als Programmführer-Name
    /// gesetzt hat, während der Anzeigename für Menschen dekoriert ist.
    ///
    /// **`shiftSeconds` ist der `tvg-shift` der Playlist** (B-893 PR 2) und hat bewusst KEINEN
    /// Vorgabewert: Der Versatz gehört zum Schlüssel (zwei Sender mit gleicher Kennung und
    /// verschiedenem Versatz zeigen verschiedene Zeiten und dürfen sich keinen Zwischenspeicher-
    /// Eintrag teilen), und eine Erzeugungsstelle, die ihn vergisst, soll der Übersetzer melden.
    /// `nil` und `0` bedeuten beide „kein Versatz" und ergeben denselben Schlüssel.
    public static func channelLookup(
        tvgID: String?, name: String, epgName: String? = nil, shiftSeconds: Int?
    ) -> ChannelLookup? {
        let kennung = EPGChannelID.normalized(tvgID)
        let anzeige = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let programmName = epgName?.trimmingCharacters(in: .whitespacesAndNewlines)
        // Reihenfolge = Vorrang. Ein Name, der doppelt vorkommt, wird nicht zweimal gefragt.
        var namen: [String] = []
        for kandidat in [programmName, anzeige] {
            guard let kandidat, !kandidat.isEmpty, !namen.contains(kandidat) else { continue }
            namen.append(kandidat)
        }
        guard kennung != nil || !namen.isEmpty else { return nil }
        return ChannelLookup(
            queryTVGID: kennung == nil ? nil : tvgID,
            channelNames: namen,
            shiftSeconds: shiftSeconds ?? 0
        )
    }

    /// Womit ein Sender im Programmführer nachgeschlagen wird — **und zugleich der Schlüssel des
    /// Zwischenspeichers**.
    ///
    /// **Ein Typ statt einer Zeichenkette**. Der Vorgänger setzte
    /// den Schlüssel aus Kennung und Name mit einem senkrechten Strich dazwischen zusammen — und
    /// dieses Zeichen darf in beiden Werten vorkommen. `("a|b", "c")` und `("a", "b|c")` ergaben
    /// denselben Schlüssel, also wieder zwei Sender auf einem Eintrag: exakt der Fehler, den
    /// B-707 beseitigen soll, eine Ebene tiefer wieder eingebaut.
    ///
    /// Escaping oder ein Längenpräfix hätten nur diesen einen Fund geschlossen. Als eigener
    /// Schlüsseltyp ist die Kollision nicht „verhindert", sondern nicht mehr formulierbar — es
    /// gibt keine Zeichenkette mehr, in der zwei Felder zusammenfallen könnten.
    ///
    /// **`Hashable` bewusst synthetisiert**, also über die ROHE Kennung statt über die
    /// normalisierte. Zwei Schreibweisen derselben kanonischen Kennung bekämen damit getrennte Einträge
    /// — das kostet schlimmstenfalls eine doppelte Abfrage, nie ein falsches Programm. Das ist die
    /// Fehlerrichtung, für die sich der Nutzer bei B-707 ausdrücklich entschieden hat.
    public struct ChannelLookup: Sendable, Hashable {
        /// Die rohe Kennung für den Alt-Rückfall, `nil` bei Sendern ohne Kennung.
        public let queryTVGID: String?
        /// Die Namen für den Rückfall, **in der Reihenfolge ihres Vorrangs**: erst der
        /// Programmführer-Name der Playlist (`tvg-name`), dann der Anzeigename. Leer bei einem
        /// Sender ohne jeden Namen; Duplikate sind bereits entfernt.
        public let channelNames: [String]
        /// EPG-Zeitversatz in Sekunden (B-893 PR 2), `0` = keiner. Angezeigte Zeit = XMLTV-Zeit +
        /// Versatz; gelesen wird deshalb bei „jetzt minus Versatz" und das Ergebnis um den Versatz
        /// verschoben (`ProgrammeStore`). Teil des Schlüssels, siehe `channelLookup`.
        public let shiftSeconds: Int

        /// Der vorrangige Name — für Aufrufer, die nur einen einzelnen brauchen.
        public var channelName: String? { channelNames.first }

        /// **Die einzige öffentliche Fabrik für `EPGIconKey`** (B-904): Der Schlüssel des Senders
        /// für sein EPG-Icon entsteht aus demselben Lookup wie sein Programm — kanonische Kennung,
        /// dazu die Namen in derselben Vorrangfolge. Der Initializer von `EPGIconKey` ist
        /// `package`; wer das Icon eines Senders sucht, kommt also an diesem Lookup nicht vorbei.
        ///
        /// Der Zeitversatz gehört nicht zum Schlüssel: Ein Logo hängt nicht an der Sendezeit.
        public func iconKey(sourceID: UUID) -> EPGIconKey {
            EPGIconKey(
                sourceID: sourceID,
                channelID: EPGChannelID.normalized(queryTVGID),
                channelNames: channelNames
            )
        }
    }

    /// Anteil der verstrichenen Sendungsdauer, immer auf `0...1` geklemmt.
    public static func progress(for programme: ProgrammeInfo, at date: Date) -> Double {
        let duration = programme.stop.timeIntervalSince(programme.start)
        guard duration > 0 else { return 0 }

        let elapsed = date.timeIntervalSince(programme.start)
        return min(max(elapsed / duration, 0), 1)
    }
}
