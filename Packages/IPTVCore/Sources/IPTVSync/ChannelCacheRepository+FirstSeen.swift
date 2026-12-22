import Foundation
import SwiftData
import IPTVModels

/// **Wann ein M3U-Titel zum ersten Mal aufgetaucht ist** (B-708) — die Grundlage des
/// „NEU"-Abzeichens für Quellen ohne Anbieterdatum.
///
/// **Der Moment, in dem die Frage beantwortbar ist**, ist derselbe wie bei jeder Aussage über
/// Veränderung: der Augenblick des Aktualisierens, in dem alter und neuer Bestand nebeneinander
/// liegen. Danach ist der alte Bestand ersetzt und die Gelegenheit vorbei.
///
/// **Deshalb wird der Vorbestand VOR dem ersten Einfügen gelesen.** Wer die Reihenfolge
/// vertauscht, vergliche gegen den eigenen frisch eingefügten Bestand und käme dauerhaft zu
/// „nichts ist neu" — dieselbe Falle wie beim vorherigen Anlauf zu B-708.
///
/// **Der Titel ist die Identität, nicht die Adresse.** Die Frage lautet „ist dieser Film neu?",
/// und das ist eine Frage an den Inhalt. Beide URL-Schlüssel beantworten eine Transportfrage:
/// `streamID` ist die volle Adresse und zerbricht an Anbietern, die ihre Zugangs-Tokens pro Abruf
/// wechseln — dann sähe bei jedem Aktualisieren der ganze Katalog neu aus. Der token-stabile
/// Zweitschlüssel ist eine Heuristik über bekannte Muster; versagt sie bei einem Anbieter, ist der
/// Effekt derselbe, nur seltener und unvorhersehbarer. Der Titel hat die harmlose Fehlerrichtung:
/// Ein umbenannter Titel trägt einmal zu Unrecht ein Abzeichen, eine Qualitätsvariante desselben
/// Films bekommt gar keines. Beides ist ein Einzelfall, keine Katalogflut.
extension ChannelCacheRepository {

    /// Die Erst-Sichtungs-Stempel des **sichtbaren** Vorbestands, nach Titel geschlüsselt.
    ///
    /// **Der Werttyp ist `Date?`, und das ist keine Bequemlichkeit.** Das Wörterbuch muss drei
    /// Zustände auseinanderhalten, nicht zwei: *unbekannt* (Titel fehlt — ein Zugang, wird
    /// gestempelt), *bekannt mit Stempel* (erbt ihn) und *bekannt ohne Stempel* (war vor
    /// Beobachtungsbeginn da und bleibt für immer ungestempelt). Mit einem `Date`-Wert fielen die
    /// letzten beiden Fälle zusammen, und jeder Bestandstitel bekäme bei jedem Aktualisieren
    /// einen frischen Stempel — also dauerhaft ein Abzeichen.
    ///
    /// `nil` als Rückgabe heißt **nicht stempeln** — und dieser Fall hat drei Anlässe, die alle
    /// dasselbe bedeuten: Es gibt keinen belastbaren Vorbestand, gegen den sich „neu" bestimmen
    /// ließe.
    ///
    /// ① **Kein Fingerabdruck hinterlegt** — Erstimport, oder eine Bestandsinstallation, die noch
    /// keinen hat. ② **Ein anderer Fingerabdruck** — die Quelle zeigt inzwischen auf eine andere
    /// Playlist; der bisherige Katalog gehört einem anderen Anbieter, und gegen den verglichen
    /// wäre praktisch alles „neu". ③ **Zu viele Zeilen** — jenseits des Deckels wird gar nicht
    /// gestempelt, statt einen Teil zu stempeln und damit eine willkürliche Auswahl als Neuzugänge
    /// auszuzeichnen.
    ///
    /// Die Degradation ist immer „kein Abzeichen", nie ein falsches.
    func firstSeenStamps(
        sourceID: UUID, playlistIdentity: String?, limit: Int
    ) throws -> [String: Date?]? {
        guard let playlistIdentity else { return nil }
        // Der Fingerabdruck kommt aus der Zeile der Film-Generation, deren Bestand verglichen wird
        // (B-939, `SourceMetaSelection`).
        guard let zeile = try SourceMetaSelection.selectMetaRow(
            for: .catalog(.vod), sourceID: sourceID, in: modelContext
        ), zeile.playlistIdentityDigest == playlistIdentity
        else { return nil }

        // **Nur Filme — und seit B-726 ausdrücklich OHNE Serien-Episoden.**
        //
        // Live war von Anfang an ausgenommen (Regel 7): Kein Bildschirm zeigt je ein Abzeichen an
        // einem Live-Sender. Die Serien sind aus einem gemessenen Grund dazugekommen. Mit ihren
        // Episoden zusammen liegen beide Testquellen ÜBER dem Deckel — Testanbieter B 14.902 Filme + 119.152
        // Episoden = 134.054 Zeilen, Testanbieter A 51.875 + 355.196 = 407.071 —, und über dem Deckel wird
        // gar nicht gestempelt. Das Abzeichen konnte bei keiner der beiden Quellen je erscheinen,
        // seit es sie gibt. Der Kommentar am Deckel („liegt bewusst über dem größten bekannten
        // Katalog") war für diese Anbieter einfach falsch.
        //
        // **Die Filme allein liegen mit 14.902 bzw. 51.875 Zeilen bequem darunter** — ohne
        // Deckeländerung und ohne die Speicherspitze, die ein Wörterbuch mit 400.000 Einträgen
        // mitten im Import bedeutet hätte. Die Serien brauchen diesen Weg nicht mehr: Ihr Datum
        // steht seit B-726 an der Verzeichnis-Zeile, ermittelt aus dem Vergleich weniger tausend
        // Serien statt hunderttausender Episoden (`ChannelCacheRepository+SeriesFirstSeen.swift`).
        //
        // **Der Preis, ausdrücklich:** Eine einzelne M3U-Episode trägt damit keinen eigenen Stempel
        // mehr und kann in der Suchliste kein Abzeichen zeigen. Für die beiden Testquellen ist das
        // keine Änderung — dort war nie einer gesetzt. Bei einem kleinen Anbieter wandert das
        // Abzeichen von der Episode auf die Serienkarte, und dort gehört es hin: „neu" ist eine
        // Aussage über den Titel, nicht über Folge 3 von Staffel 1. Xtream ist unberührt, seine
        // Serienzeilen tragen ein echtes Anbieterdatum.
        var bereiche: [(kind: ChannelKind, generation: UUID?)] = []
        var zeilenGesamt = 0
        for kind in [ChannelKind.vod] {
            let generation = zeile.activeChannelGeneration(for: kind)
            // **Erst zählen, dann lesen — das ist der Kern dieser Funktion**.
            // Ein Deckel, der erst beim Durchlaufen der Zeilen greift, kommt zu spät: Die Datenbank
            // hat den Bestand dann längst aufgebaut, und genau diese Speicherspitze soll er
            // verhindern. `fetchCount` beantwortet die Frage über denselben Index, ohne eine
            // einzige Zeile zu materialisieren.
            //
            // **Gezählt werden ZEILEN, nicht Titel.** Ein Deckel auf der Zahl der verschiedenen
            // Titel liesse eine dublettenreiche Playlist beliebig weit darüber hinauslaufen —
            // Dubletten lassen das Wörterbuch nicht wachsen, die gelesene Menge aber sehr wohl.
            zeilenGesamt += try modelContext.fetchCount(
                FetchDescriptor<CachedChannel>(
                    predicate: Self.visibleScopePredicate(
                        sourceID: sourceID, kindRawValue: kind.rawValue, generation: generation
                    )
                )
            )
            guard zeilenGesamt <= limit else { return nil }
            bereiche.append((kind, generation))
        }

        var stempel: [String: Date?] = [:]
        for bereich in bereiche {
            // **Gestückelt statt in einem Zug**.
            // Ein einzelner Abruf gäbe ein Array mit allen Zeilen zurück und hielte sie
            // damit gleichzeitig im Speicher — und zwar ausgerechnet, während der Import seine
            // frisch geparste Titelliste ohnehin schon hält. `batchSize` gibt stattdessen eine
            // Sammlung zurück, die immer nur einen Häppchen-Anteil materialisiert; das Haus-Muster
            // dafür steht in `CatalogSearcher.swift`.
            //
            // **Bewusst OHNE Sortierung.** Eine Sortierung über sechsstellige Zeilenzahlen ohne
            // deckenden Index wäre selbst ein Regel-7-Verstoss — und sie wäre die dritte
            // Eindeutigkeits-Annahme in diesem Lesepfad, nachdem die ersten beiden (`streamID` als
            // eindeutiger Lesezeiger, Zeilen-Versatz über eine nicht-totale Ordnung) genau daran
            // gescheitert sind. Ohne Sortierung ist die Reihenfolge unbestimmt, und die
            // Verschmelzung unten ist deshalb ausdrücklich reihenfolgeunabhängig gebaut.
            var descriptor = FetchDescriptor<CachedChannel>(
                predicate: Self.visibleScopePredicate(
                    sourceID: sourceID, kindRawValue: bereich.kind.rawValue,
                    generation: bereich.generation
                )
            )
            descriptor.propertiesToFetch = [\.name, \.firstSeenAt]
            descriptor.includePendingChanges = false
            var gelesen = 0
            var ueberDeckel = false
            try modelContext.forEachRowEagerly(
                // Eine Zeile über dem Deckel: Die Zweitprüfung unten muss sie noch sehen.
                descriptor, chunkSize: Self.firstSeenBatchSize, limit: ModelContext.overBudgetProbe(limit)
            ) { zeile in
                // Der Aktor ist seriell: Ohne diese Prüfung liefe ein abgebrochener Import noch
                // durch den gesamten Altbestand, bevor er den Abbruch bemerkt.
                try Task.checkCancellation()
                // Zweitprüfung zum Zähl-Tor oben. Sie sollte nie greifen — täte sie es, hätte sich
                // der Bestand zwischen Zählung und Abruf geändert, und dann ist „gar nicht
                // stempeln" die richtige Antwort.
                gelesen += 1
                guard gelesen <= limit else {
                    ueberDeckel = true
                    return .stop
                }
                Self.merge(zeile.name, seenAt: zeile.firstSeenAt, into: &stempel)
                return .next
            }
            if ueberDeckel { return nil }
        }
        return stempel
    }

    /// **Verschmilzt eine Zeile in das Wörterbuch — reihenfolgeunabhängig, und das ist die
    /// Bedingung, unter der der ungeordnete Abruf oben überhaupt zulässig ist.**
    ///
    /// Ohne Sortierung liefert die Datenbank die Zeilen in unbestimmter Reihenfolge. Eine Regel
    /// nach dem Muster „der zuletzt gelesene gewinnt" wäre damit eine versteckte Annahme über die
    /// Reihenfolge — dieselbe Sorte Annahme, an der die beiden Vorgängerfassungen dieses
    /// Lesepfades gescheitert sind. Diese Regel ist stattdessen kommutativ:
    ///
    /// - **Fehlender Stempel schlägt jeden vorhandenen.** War eine der namensgleichen Zeilen schon
    ///   vor Beobachtungsbeginn da, ist der Titel nicht neu — egal, wann sie gelesen wird.
    /// - **Sonst gewinnt der älteste Stempel.** Ein Titel ist so lange bekannt, wie ihn die App am
    ///   längsten kennt, nicht so kurz wie seine jüngste Dublette.
    ///
    /// Beide Fälle sind unabhängig davon, in welcher Reihenfolge die Zeilen kommen und wie oft
    /// derselbe Titel auftaucht. `merge(a, merge(b, x)) == merge(b, merge(a, x))`.
    private static func merge(
        _ titel: String, seenAt: Date?, into stempel: inout [String: Date?]
    ) {
        guard let vorhanden = stempel[titel] else {
            stempel[titel] = seenAt
            return
        }
        guard let bisher = vorhanden else { return }
        guard let gesehen = seenAt else {
            stempel[titel] = Date?.none
            return
        }
        if gesehen < bisher { stempel[titel] = gesehen }
    }

    /// Der sichtbare Bestand einer (Quelle, Art). **Zwei Generationsfälle, nicht einer** (Regel des
    /// Generationen-Rezepts): Bei gesetztem Marker ist ausschliesslich dessen Generation sichtbar,
    /// ohne Marker sind es die generationslosen Zeilen. Reste eines abgebrochenen Laufs zählen
    /// damit nicht als „war schon da" — sonst bliebe ein echter Neuzugang für immer ungestempelt.
    ///
    /// **Dasselbe Prädikat für Zählung und Abruf**, und das ist die Bedingung, unter der der
    /// Deckel überhaupt etwas bedeutet: Zwei getrennte Formulierungen könnten auseinanderlaufen,
    /// und dann deckelte die Zählung eine andere Menge, als der Abruf lädt.
    private static func visibleScopePredicate(
        sourceID: UUID, kindRawValue: String, generation: UUID?
    ) -> Predicate<CachedChannel> {
        guard let generation else {
            return #Predicate {
                $0.sourceID == sourceID && $0.kindRawValue == kindRawValue && $0.generation == nil
            }
        }
        return #Predicate {
            $0.sourceID == sourceID && $0.kindRawValue == kindRawValue
                && $0.generation == generation
        }
    }

    /// Häppchengrösse des Durchlaufs. Dasselbe Muster wie in `CatalogSearcher`; der Wert
    /// beschränkt, wie viele Zeilen gleichzeitig materialisiert sind.
    ///
    /// **Was er NICHT beschränkt, und das gehört dazugesagt:** die Trefferliste der Datenbank
    /// (klein, aber O(N)) und das Ergebnis-Wörterbuch. Letzteres ist der Zweck dieser Funktion und
    /// wird vom Deckel darunter begrenzt — „gestückelt" heisst hier also beschränkte
    /// Materialisierung, nicht beschränktes Ergebnis.
    static let firstSeenBatchSize = 256

    /// Deckel der Vorbestands-Abfrage, gemessen in **Zeilen**. Über dieser Zahl wird gar nicht
    /// gestempelt (siehe `firstSeenStamps`); der Wert liegt bewusst über dem grössten bekannten
    /// Katalog, damit er im Alltag nie greift.
    static let firstSeenStampLimit = 100_000
}
