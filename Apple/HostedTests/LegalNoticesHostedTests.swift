import Foundation
import Testing
import SwiftUI
import UIKit
import IPTVKeyVending
import IPTVMetadata
import IPTVSync
@testable import IPTVPlayer_iOS

/// B-789: Die rechtlichen Hinweise sind eine Auflage, keine Komfortfunktion — deshalb prüfen diese
/// Tests genau die drei Dinge, die still kaputtgehen können, ohne dass die App abstürzt oder ein
/// Bildschirm leer aussieht:
///
/// 1. **Der Lizenz-Volltext liegt wirklich im gebauten Bundle.** Er kommt nicht aus dem Quelltext,
///    sondern als Ressourcendatei — und `xcodegen generate` entscheidet, ob sie in die
///    Kopierphase gerät. Fehlt sie, zeigt die App nur „konnte nicht geladen werden" und die
///    LGPL-Auflage ist verletzt, ohne dass irgendetwas fehlschlägt. Ein gehosteter Test läuft im
///    echten App-Bundle und sieht das.
/// 2. **Der TMDB-Pflichtsatz steht in beiden Tabellen, das Logo im Bundle, und der Link ist die
///    Adresse von TMDB.** TMDB verlangt Logo und Satz „prominent in der Anwendung“ (API-Bedingungen,
///    Abschnitt „Attribution“); die englische Fassung ist der Satz wörtlich. Der Wortlaut ist ein
///    freigegeben am 2026-11-21 (B-902, PR 7).
/// 3. **Jeder Schlüssel der Seite ist in Deutsch UND Englisch übersetzt.** Ein fehlender Eintrag
///    zeigt in der App den deutschen Schlüssel statt der englischen Fassung — sichtbar nur, wenn
///    jemand die App auf Englisch öffnet.
@Suite struct LegalNoticesHostedTests {

    /// Der Pflichtsatz aus den API-Bedingungen von TMDB (`themoviedb.org/api-terms-of-use`, abgerufen
    /// 2026-11-21) mit „product“ als Gattung, wörtlich. Ändert jemand die Tabelle, bricht dieser Test —
    /// das ist der Zweck.
    private static let tmdbAttributionEnglish =
        "This product uses TMDB and the TMDB APIs but is not endorsed, certified, or otherwise approved by TMDB."

    private static let tmdbAttributionKey = """
        Dieses Produkt nutzt TMDB und die TMDB-APIs, wird von TMDB aber weder unterstützt noch zertifiziert \
        noch anderweitig genehmigt.
        """

    // MARK: - 1. Lizenz-Volltext im Bundle

    @Test func bundledLicenseTextIsPresentAndIsTheLGPL() throws {
        let text = try #require(
            BundledLicenseText.vlcKit(),
            "Der LGPL-Volltext fehlt im App-Bundle — Apple/Shared/Legal/VLCKit-LGPL-2.1.txt ist nicht in der Kopierphase."
        )
        #expect(text.contains("GNU LESSER GENERAL PUBLIC LICENSE"))
        #expect(text.contains("Version 2.1, February 1999"))
        // Die vollständige Lizenz ist rund 26 KB. Eine abgeschnittene oder ersetzte Datei fiele
        // sonst nur an der Kopfzeile nicht auf.
        #expect(text.count > 20_000)
    }

    /// B-911: Die GPL von LuminaTV liegt vollständig im Bundle; sie ist Byte für Byte die `LICENSE` des
    /// öffentlichen Repos.
    @Test func bundledGPLIsPresentAndComplete() throws {
        let text = try #require(
            BundledLicenseText.luminaTV(),
            "Die GPL fehlt im App-Bundle — Apple/Shared/Legal/LuminaTV-GPL-3.0.txt ist nicht in der Kopierphase."
        )
        #expect(text.contains("GNU GENERAL PUBLIC LICENSE"))
        #expect(text.contains("Version 3, 29 June 2007"))
        #expect(text.count > 30_000)
    }

    @Test func sourceCodeLinkAndDisplayNameTheSameRepository() {
        #expect(LuminaTVWebLinks.sourceCode == "https://github.com/Biggie239/LuminaTV")
        #expect("https://" + LuminaTVWebLinks.sourceCodeDisplay == LuminaTVWebLinks.sourceCode)
    }

    /// Der freigegebene Wortlaut (2026-12-18) in beiden Sprachen, wörtlich.
    @Test func openSourceSummaryIsVerbatimInBothLanguages() throws {
        // Derselbe Schlüssel, aus dem beide Ansichten den Kurztext erzeugen; der Sollwortlaut steht unabhängig hier.
        let key = LegalNoticesText.openSourceSummaryKey
        #expect(try Self.localizedString(forKey: key, language: "de") == """
            LuminaTV ist freie Software: Sie dürfen den Quellcode unter der GNU General Public License, Version 3 oder \
            später, nutzen, verändern und weitergeben. Name und App-Icon von LuminaTV sind davon ausgenommen. Den \
            Quellcode jeder Version finden Sie auf GitHub.
            """)
        #expect(try Self.localizedString(forKey: key, language: "en") == """
            LuminaTV is free software: you may use, modify and share its source code under the GNU General Public \
            License, version 3 or later. The LuminaTV name and app icon are excluded. The source code of every version \
            is available on GitHub.
            """)
    }

    @Test func missingResourceIsReportedAsNilInsteadOfEmptyText() {
        // Ein Bundle ohne die Datei — der Aufrufer muss `nil` bekommen und den Fehlertext zeigen,
        // nicht eine leere Fläche, die wie ein geladener Text aussieht.
        #expect(BundledLicenseText.vlcKit(bundle: Bundle(for: EmptyBundleAnchor.self)) == nil)
        #expect(BundledLicenseText.luminaTV(bundle: Bundle(for: EmptyBundleAnchor.self)) == nil)
    }

    /// B-930 D2-5: Der Quellcode-Verweis zeigt auf die exakt per SwiftPM festgenagelte
    /// VLCKit-Distribution (`4.0.0-a26`), nicht bloß auf eine allgemeine Projektstartseite.
    @Test func vlcKitSourceLinkPointsToPinnedDistribution() {
        #expect(LuminaTVWebLinks.vlcKitSource == "https://github.com/videolan/vlckit/tree/4.0.0-a26")
    }

    // MARK: - 1b. Zerlegung fuer die Apple TV verliert nichts

    /// Geraetebefund 2026-09-04: Auf der Apple TV war der Lizenztext festgenagelt und nur der
    /// erste Bildschirm lesbar, weil der Bildschirm kein fokussierbares Element hatte. Die
    /// Reparatur zerlegt ihn in fokussierbare Bloecke — und diese Zerlegung darf unter keinen
    /// Umstaenden Text verlieren oder einen Absatz zerreissen.
    @Test func chunkingKeepsEveryLineOfTheLicense() throws {
        let text = try #require(BundledLicenseText.vlcKit())
        let chunks = BundledLicenseText.chunked(text)

        #expect(chunks.count > 1, "Ein einziger Block waere genau der Zustand, der auf der Apple TV nicht scrollte.")
        #expect(chunks.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })

        // Entscheidend: wieder zusammengefuegt muss dieselbe Absatzfolge herauskommen. Verglichen
        // wird ueber die Absaetze, nicht ueber die Rohzeichen — die Trennung normalisiert
        // ausschliesslich die Leerzeilen ZWISCHEN Absaetzen, nichts innerhalb.
        let originalParagraphs = text
            .components(separatedBy: "\n\n")
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let rejoinedParagraphs = chunks
            .joined(separator: "\n\n")
            .components(separatedBy: "\n\n")
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        #expect(rejoinedParagraphs == originalParagraphs)
    }

    /// Ein Block soll etwa eine Bildschirmhoehe tragen. Ueberschreiten darf er die Grenze nur,
    /// wenn ein EINZELNER Absatz schon laenger ist — der wird bewusst nicht mitten im Satz
    /// getrennt. Dieser Test fand den Rechenfehler, der die Leerzeile ZWISCHEN zwei Absaetzen
    /// nicht mitzaehlte: zehn Bloecke waren dadurch hoeher als eine Bildschirmseite.
    @Test func noChunkExceedsTheLimitUnlessASingleParagraphDoes() throws {
        let text = try #require(BundledLicenseText.vlcKit())
        let limit = BundledLicenseText.tvChunkMaxLines
        for chunk in BundledLicenseText.chunked(text) {
            let lines = chunk.components(separatedBy: "\n").count
            guard lines > limit else { continue }
            let paragraphs = chunk.components(separatedBy: "\n\n")
            #expect(paragraphs.count == 1, "Ein zu langer Block darf nur aus EINEM Absatz bestehen, hier waren es \(paragraphs.count).")
        }
    }

    /// Kanten, die der echte Lizenztext nicht abdeckt.
    @Test func chunkingHandlesEmptyAndSingleParagraphInput() {
        #expect(BundledLicenseText.chunked("").isEmpty)
        #expect(BundledLicenseText.chunked("   \n\n  ").isEmpty)
        #expect(BundledLicenseText.chunked("Nur ein Absatz.") == ["Nur ein Absatz."])
    }

    // MARK: - 2. TMDB-Quellenangabe

    /// Die englische Fassung ist der vorgeschriebene Satz, ohne jeden Zusatz — insbesondere ohne den
    /// früheren Vorbehalt „If … is turned on“, denn TMDB ist ab Werk an und der Block immer sichtbar.
    @Test func tmdbAttributionIsTheMandatorySentenceInEnglish() throws {
        let english = try Self.localizedString(forKey: Self.tmdbAttributionKey, language: "en")
        #expect(english == Self.tmdbAttributionEnglish)
    }

    /// Der deutsche Satz trägt keinen Vorbehalt und nennt TMDB.
    @Test func tmdbAttributionHasNoConditionInGerman() throws {
        let german = try Self.localizedString(forKey: Self.tmdbAttributionKey, language: "de")
        #expect(german == Self.tmdbAttributionKey)
        #expect(!german.contains("Sofern"))
        #expect(german.contains("TMDB"))
    }

    /// Der Link der Zeile „TMDB im Web" ist die Adresse von TMDB ohne Pfad, Query oder Fragment.
    @Test func tmdbLinkTargetIsTheTMDBAddress() {
        #expect(LuminaTVWebLinks.tmdb == "https://www.themoviedb.org")
    }

    /// TMDB verlangt das Logo zusammen mit dem Satz. Es liegt als `TMDBLogo` im Asset-Katalog der
    /// iOS-App (und der tvOS-App); fehlt es, zeichnet `Image("TMDBLogo")` still nichts.
    @Test func tmdbLogoIsInTheBundle() {
        #expect(UIImage(named: "TMDBLogo", in: .main, with: nil) != nil, "Asset TMDBLogo fehlt im App-Bundle.")
    }

    /// B-909: Die von IMDb verlangte Zeile steht wörtlich und unverändert in beiden Sprachen.
    @Test func imdbTrademarkLineIsVerbatimInBothLanguages() throws {
        let line = "IMDb, IMDbPro, STARmeter and all related logos are trademarks of IMDb.com, Inc. or its affiliates."
        for language in ["de", "en"] {
            #expect(try Self.localizedString(forKey: line, language: language) == line)
        }
    }

    /// B-909: Der Markenhinweis nennt alle vier gezeigten Dienste, die Danksagung MDBList.
    @Test func trademarkNoticeNamesAllFourServicesInBothLanguages() throws {
        let notice = """
            Namen und Logos von IMDb, Rotten Tomatoes, Metacritic und Letterboxd sind Marken ihrer jeweiligen \
            Inhaber. LuminaTV ist mit diesen Unternehmen nicht verbunden.
            """
        for language in ["de", "en"] {
            let text = try Self.localizedString(forKey: notice, language: language)
            for name in ["IMDb", "Rotten Tomatoes", "Metacritic", "Letterboxd"] { #expect(text.contains(name)) }
        }
        #expect(try Self.localizedString(forKey: "Zusätzliche Wertungen über MDBList (mdblist.com)", language: "en").contains("MDBList"))
    }

    /// B-907 PR 5b (D3, freigegeben 2026-12-01): Die Quellenangabe steht deutsch wörtlich und englisch sinngemäß.
    @Test func introdbCreditIsVerbatimInGerman() throws {
        let key = "Zeitmarken für Intro, Rückblick und Abspann: IntroDB (introdb.app)"
        #expect(try Self.localizedString(forKey: key, language: "de") == key)
        #expect(try Self.localizedString(forKey: key, language: "en").contains("IntroDB"))
    }

    /// B-907 PR 5b (D1): Die Kurzfassung „Datenschutz“ nennt IntroDB samt IMDb-Nummer, Staffel und Folge.
    @Test func privacySummaryNamesIntroDBInBothLanguages() throws {
        let key = legalNoticeKeys.first { $0.hasPrefix("LuminaTV führt kein Nutzerkonto") } ?? ""
        #expect(key.contains("IntroDB") && key.contains("IMDb-Nummer"))
        #expect(try Self.localizedString(forKey: key, language: "en").contains("IntroDB"))
    }

    /// B-905 PR 6d (E10, freigegeben 2026-12-06): Die Datenschutz-Ergänzung zu eigenen EPG-Quellen steht
    /// wörtlich in beiden Sprachen, die Kurzfassung davor bleibt unverändert ein eigener Schlüssel.
    @MainActor @Test func privacyAddendumIsVerbatimInBothLanguages() throws {
        let german = "Eigene EPG-Quellen ruft die App direkt bei den von Ihnen eingetragenen Adressen ab; deren Betreiber "
            + "sehen dabei Ihre IP-Adresse und die Abrufzeiten. Die Abrufe laufen nicht über Server von LuminaTV."
        let english = "The app fetches your own EPG sources directly from the addresses you enter; their operators can see "
            + "your IP address and the times of access. These requests do not pass through LuminaTV servers."
        // Der Schlüssel kommt aus der Produktion (Weg 4 der Klasse „Zusatz im Freigabezweig“): Ein dort
        // geänderter Schlüssel fällt hier auf, auch wenn der Katalog unverändert bleibt.
        let key = LegalNoticesText.privacyEPGSourcesAddendumKey
        #expect(key == german)
        #expect(try Self.localizedString(forKey: key, language: "de") == german)
        #expect(try Self.localizedString(forKey: key, language: "en") == english)
        let summary = legalNoticeKeys.first { $0.hasPrefix("LuminaTV führt kein Nutzerkonto") } ?? ""
        #expect(!summary.contains("EPG"), "die Kurzfassung selbst bleibt unverändert")
    }

    /// B-905 PR 6d: Die Ergänzung erscheint nur mit dem Freigabeschalter (sonst beschriebe sie eine
    /// Funktion, die dieser Build nicht anbietet). iPhone/iPad und Apple TV fragen dieselbe Funktion.
    @Test func privacyAddendumAppearsOnlyWhenOffered() {
        #expect(LegalNoticesText.showsPrivacyEPGSourcesAddendum(epgSourcesOffered: true))
        #expect(!LegalNoticesText.showsPrivacyEPGSourcesAddendum(epgSourcesOffered: false))
        #expect(LegalNoticesText.showsPrivacyEPGSourcesAddendum(epgSourcesOffered: EPGSourcesReleaseGate.isOfferedInThisBuild),
                "der Schalter ist in 2.0 geöffnet")
    }

    // MARK: - 2b. Anzeige der Datenschutz-Ergänzung (B-905 PR 6d)

    private static let addendumGerman = "Eigene EPG-Quellen ruft die App direkt bei den von Ihnen eingetragenen Adressen ab; "
        + "deren Betreiber sehen dabei Ihre IP-Adresse und die Abrufzeiten. Die Abrufe laufen nicht über Server von LuminaTV."

    /// **Die Texte, die eine Ansicht tatsächlich ausgibt**: Der Test wertet die echte `body`-Kette der
    /// Ansicht aus (Bedingungen, Verzweigungen und Aufrufe laufen wirklich) und sammelt die Zeichenketten aller `Text`-
    /// Werte im Ergebnis; bei lokalisierten Texten ist das der Schlüssel. Ein Rendern bringt hier nichts: SwiftUI-Text
    /// ist weder `UILabel` noch ohne eingeschaltete Bedienungshilfen im Zugänglichkeitsbaum zu lesen (belegt: 0 Texte).
    /// Nicht erfasst werden Texte in noch nicht ausgewerteten Schließungen (`ForEach`); die Datenschutz-Zeilen
    /// stehen unmittelbar im Aufbau und sind damit erfasst.
    @MainActor private static func outputTexts(_ view: some View) -> [String] {
        var out: [String] = []
        func strings(in value: Any, depth: Int) -> [String] {
            guard depth < 8 else { return [] }
            if let string = value as? String { return [string] }
            return Mirror(reflecting: value).children.flatMap { strings(in: $0.value, depth: depth + 1) }
        }
        func bodyOf<V: View>(_ view: V) -> Any { view.body }
        func hasBody<V: View>(_ view: V) -> Bool { V.Body.self != Never.self }
        func walk(_ value: Any, depth: Int) {
            guard depth < 80 else { return }
            if value is Text {
                out += strings(in: value, depth: 0)
            } else if let view = value as? any View, hasBody(view) {
                walk(bodyOf(view), depth: depth + 1)
            } else {
                for child in Mirror(reflecting: value).children { walk(child.value, depth: depth + 1) }
            }
        }
        walk(view, depth: 0)
        return out
    }

    /// Die tatsächliche Datenschutz-Ausgabe der iPhone-/iPad-Rechtsseite: offen steht der Absatz (mit dem
    /// produktiven Schlüssel, wörtlich) in der Ausgabe, geschlossen nicht. Das schließt die Klasse „Zusatz fehlt,
    /// nur im Kommentar, außerhalb der Bedingung, hinter widersprechender innerer Bedingung, falscher Schlüssel“.
    @MainActor @Test func legalScreenShowsTheAddendumOnlyWhenOffered() {
        let open = Self.outputTexts(LegalNoticesScreen(epgSourcesOffered: true))
        let closed = Self.outputTexts(LegalNoticesScreen(epgSourcesOffered: false))
        #expect(open.contains { $0.contains(Self.addendumGerman) }, "offen fehlt der Absatz; gelesen: \(open.count) Texte")
        #expect(!closed.contains { $0.contains(Self.addendumGerman) }, "geschlossen darf der Absatz nicht stehen")
        // Gegenprobe: Das Lesen kommt bis zur Datenschutz-Kurzfassung (sonst wäre „fehlt“ wertlos).
        #expect(closed.contains { $0.contains("LuminaTV führt kein Nutzerkonto") })
        #expect(open.contains { $0.contains("LuminaTV führt kein Nutzerkonto") })
    }

    /// Die gemeinsame Ausgabestelle, die auch die Apple-TV-Seite nutzt: gleiche Bedingung, gleicher Schlüssel.
    @MainActor @Test func sharedAddendumViewShowsTheKeyOnlyWhenOffered() {
        let open = Self.outputTexts(PrivacyEPGSourcesAddendumView(epgSourcesOffered: true) { Text($0) })
        let closed = Self.outputTexts(PrivacyEPGSourcesAddendumView(epgSourcesOffered: false) { Text($0) })
        #expect(open.contains { $0.contains(Self.addendumGerman) })
        #expect(closed.isEmpty)
    }

    // MARK: - 3. Beide Sprachen vollständig

    @Test(arguments: legalNoticeKeys)
    func everyKeyIsTranslatedInBothLanguages(key: String) throws {
        for language in ["de", "en"] {
            let value = try Self.localizedString(forKey: key, language: language)
            #expect(!value.isEmpty, "Leerer Eintrag fuer \(key) in \(language).")
            if language == "en", !keysIdenticalInBothLanguages.contains(key) {
                // Deutsch ist die Schlüsselsprache — dort ist Wert == Schlüssel korrekt.
                // In Englisch bedeutet dasselbe: der Eintrag fehlt und die App zeigt Deutsch.
                #expect(value != key, "Englische Uebersetzung fehlt fuer \(key).")
            }
        }
    }

    // MARK: - Hilfsmittel

    /// Liest einen Schlüssel aus der Tabelle EINER Sprache — nicht über `Bundle.main`, das die
    /// Sprache des laufenden Simulators nähme und den Test damit von der Geräteeinstellung
    /// abhängig machte.
    private static func localizedString(forKey key: String, language: String) throws -> String {
        let path = try #require(
            Bundle.main.path(forResource: language, ofType: "lproj"),
            "Sprachordner \(language).lproj fehlt im App-Bundle."
        )
        let bundle = try #require(Bundle(path: path))
        return bundle.localizedString(forKey: key, value: nil, table: nil)
    }
}

/// Anker, um an ein Bundle OHNE die Lizenzressource zu kommen: das Testbündel selbst.
private final class EmptyBundleAnchor {}

/// Schlüssel, deren englische Fassung ABSICHTLICH gleich lautet — Eigennamen. Ohne diese Liste
/// wäre die Regel „englischer Wert darf nicht gleich dem Schlüssel sein" hier ein Fehlalarm; mit
/// ihr steht schwarz auf weiß, welche Gleichheit gewollt ist. Zurzeit: der Eigenname des Logos.
private let keysIdenticalInBothLanguages: Set<String> = [
    "The Movie Database",
    // B-911: Fachbegriff, in beiden Sprachen gleich.
    "Open Source",
    // B-909: die von IMDb wörtlich verlangte englische Zeile.
    "IMDb, IMDbPro, STARmeter and all related logos are trademarks of IMDb.com, Inc. or its affiliates."
]

/// Alle deutschen Schlüssel der Seite „Rechtliches". Bewusst als Literale hier wiederholt und
/// nicht aus `LegalNoticesText` gelesen: `LocalizedStringKey` gibt seinen Schlüssel nicht
/// heraus, und ein Test, der denselben Wert wie der Produktionscode holt, prüfte nichts.
private let legalNoticeKeys: [String] = [
    "Rechtliche Hinweise",
    "Öffnet Open Source, Danksagungen, Lizenzen, Nutzungsbedingungen, Datenschutz und Impressum.",
    // B-911
    "Open Source",
    "LuminaTV ist freie Software: Sie dürfen den Quellcode unter der GNU General Public License, Version 3 oder später, "
        + "nutzen, verändern und weitergeben. Name und App-Icon von LuminaTV sind davon ausgenommen. Den Quellcode jeder "
        + "Version finden Sie auf GitHub.",
    "Quellcode auf GitHub",
    "Lizenztext von LuminaTV",
    "Rechtliches",
    "Danksagungen und Lizenzen",
    "LuminaTV nutzt Software und Daten Dritter.",
    """
    VLCKit — Wiedergabe-Bibliothek des VideoLAN-Projekts, verwendet unter der GNU Lesser General Public License, \
    Version 2.1. Der vollständige Lizenztext liegt dieser App bei.
    """,
    """
    TMDB — Poster, Szenenbilder, Beschreibungen, Besetzungsangaben und Wertungen zu Filmen und Serien \
    sowie die Wochenlisten der Trend-Reihen.
    """,
    // B-909 PR 2 (Plan 9): Danksagung, Markenhinweis und die von IMDb verlangte Zeile.
    "Zusätzliche Wertungen über MDBList (mdblist.com)",
    // B-907 PR 5b (D3, freigegeben 2026-12-01): Quellenangabe der Zeitmarken.
    "Zeitmarken für Intro, Rückblick und Abspann: IntroDB (introdb.app)",
    """
    Namen und Logos von IMDb, Rotten Tomatoes, Metacritic und Letterboxd sind Marken ihrer jeweiligen \
    Inhaber. LuminaTV ist mit diesen Unternehmen nicht verbunden.
    """,
    "IMDb, IMDbPro, STARmeter and all related logos are trademarks of IMDb.com, Inc. or its affiliates.",
    "Lizenztext von VLCKit",
    "Quellcode von VLCKit",
    "Der Lizenztext konnte nicht geladen werden.",
    "Hinweis zu TMDB",
    """
    Dieses Produkt nutzt TMDB und die TMDB-APIs, wird von TMDB aber weder unterstützt noch zertifiziert \
    noch anderweitig genehmigt.
    """,
    "TMDB im Web",
    "The Movie Database",
    "Nutzungsbedingungen",
    """
    LuminaTV ist ein reiner Abspieler. Die App liefert selbst keine Sender, Filme oder Serien und vermittelt auch \
    keine Zugänge zu solchen Angeboten.
    """,
    """
    Alle Inhalte stammen aus Quellen, die Sie selbst einrichten — eine eigene Playlist oder die Zugangsdaten eines \
    Anbieters, mit dem Sie eine Vereinbarung haben. Sie sind allein dafür verantwortlich, dass Sie zur Nutzung \
    dieser Quellen berechtigt sind und die abgespielten Inhalte rechtmäßig beziehen. Die App für den Zugriff auf \
    rechtswidrige Angebote zu nutzen, ist untersagt.
    """,
    """
    Senderlogos sowie Cover, Beschreibungen und Wertungen, die der IPTV-Anbieter liefert, stammen von dem \
    Anbieter, dessen Playlist oder Zugang Sie in LuminaTV eintragen; Senderlogos können außerdem aus der \
    Programmdatei (EPG) Ihrer Quelle stammen. LuminaTV lädt diese Daten unverändert von den Adressen, die \
    der Anbieter oder die Programmdatei nennt, und prüft weder Inhalt noch Herkunft noch Rechte daran. Für \
    Richtigkeit, Vollständigkeit und Lizenzierung dieser Daten ist allein der Anbieter beziehungsweise der \
    Herausgeber der Programmdatei verantwortlich. Ergänzende Bilder, Beschreibungen und Wertungen stammen \
    von TMDB (siehe „Hinweis zu TMDB“).
    """,
    """
    Für Verfügbarkeit, Qualität, Inhalt und Rechtmäßigkeit fremder Angebote wird keine Verantwortung übernommen; \
    Support für die Dienste Dritter gibt es nicht.
    """,
    """
    Die App wird ohne Gewähr für ununterbrochene Verfügbarkeit oder Fehlerfreiheit bereitgestellt. Gehaftet wird \
    unbeschränkt für Vorsatz und grobe Fahrlässigkeit; bei leichter Fahrlässigkeit nur für die Verletzung \
    wesentlicher Vertragspflichten und begrenzt auf den vertragstypischen, vorhersehbaren Schaden. Die Haftung für \
    Schäden aus der Verletzung von Leben, Körper oder Gesundheit sowie nach dem Produkthaftungsgesetz bleibt \
    unberührt.
    """,
    "Es gilt deutsches Recht.",
    """
    LuminaTV führt kein Nutzerkonto und bindet keine Analyse-, Werbe- oder Tracking-Dienste ein. Quellen, \
    Favoriten und Wiedergabefortschritt bleiben auf dem Gerät und – sofern iCloud aktiv ist – in Ihrer privaten \
    iCloud. Zugangsdaten liegen ausschließlich im Apple-Schlüsselbund. Für Bilder und Beschreibungen fragt \
    die App ab dem ersten Start ohne weiteres Zutun bei TMDB an und übermittelt dabei Titel und Jahr oder \
    die TMDB-Kennung des Anbieters sowie die Sprache; Konto-, Geräte- oder Zugangsdaten werden nicht \
    übertragen. Beim Start einer Serienfolge fragt die App außerdem bei IntroDB nach Zeitmarken und \
    übermittelt dabei die IMDb-Nummer der Serie sowie Staffel- und Folgennummer; das lässt sich in den \
    Wiedergabe-Einstellungen abschalten.
    """,
    // B-905 PR 6d (E10): Ergänzung zu eigenen EPG-Quellen, eigener Schlüssel hinter der Kurzfassung.
    """
    Eigene EPG-Quellen ruft die App direkt bei den von Ihnen eingetragenen Adressen ab; deren Betreiber \
    sehen dabei Ihre IP-Adresse und die Abrufzeiten. Die Abrufe laufen nicht über Server von LuminaTV.
    """,
    "Vollständige Datenschutzerklärung",
    "Impressum",
    "LuminaTV ist ein Angebot von BuildingVibes. Anbieterangaben und Kontakt stehen im Impressum auf buildingvibes.de.",
    "Impressum im Web",
    "E-Mail"
]

// MARK: - Einstellungen „Metadaten“ (B-902, PR 7)

/// Alle Zustände der Auskunft des Abholwegs: kein Hinweis und jeder der drei Störfälle.
private let allNoticeStates: [MetadataKeyVendingNotice?] = [nil] + MetadataKeyVendingNotice.allCases.map { $0 }

/// Was der Abschnitt „Metadaten“ zeigt: Quellenhinweis immer, Störfall-Hinweis nur bei aufgegebenem
/// Abholweg. Die Oberfläche (iOS-Abschnitt und tvOS-Pane) liest dieselbe reine Funktion
/// (`TMDBSettingsPresentation`); ein Test der Zustände ist deshalb ein Test dessen, was auf dem Bildschirm
/// steht. Ein Schalter existiert nicht mehr (ADR 0013).
@Suite struct TMDBSettingsPresentationHostedTests {

    /// **Der Einstieg:** Beide Ansichten zeichnen genau die Zeilen aus `rows(for:)`. Logo samt Pflichtsatz
    /// und der Weg zu TMDB stehen ohne Hinweis und in allen drei terminalen Zuständen; der Hinweis kommt
    /// nur im Störfall dazu — und genau einmal, als letzte Zeile.
    @Test(arguments: allNoticeStates)
    func phoneRowsCarryAttributionAndLinkInEveryState(notice: MetadataKeyVendingNotice?) {
        let rows = TMDBSettingsPresentation(notice: notice).rows(for: .phone)
        #expect(rows.starts(with: [.attribution, .webLink]))
        #expect(!rows.contains(.addressAndQR))
        #expect(Array(rows.dropFirst(2)) == Self.expectedNoticeRows(for: notice))
    }

    @Test(arguments: allNoticeStates)
    func tvRowsCarryAttributionAndAddressWithQRInEveryState(notice: MetadataKeyVendingNotice?) {
        let rows = TMDBSettingsPresentation(notice: notice).rows(for: .tv)
        #expect(rows.starts(with: [.attribution, .addressAndQR]))
        #expect(!rows.contains(.webLink))
        #expect(Array(rows.dropFirst(2)) == Self.expectedNoticeRows(for: notice))
    }

    @Test(arguments: [TMDBSettingsPresentation.Platform.phone, .tv])
    func noNoticeRowWhileEverythingIsFine(platform: TMDBSettingsPresentation.Platform) {
        let rows = TMDBSettingsPresentation(notice: nil).rows(for: platform)
        #expect(rows.count == 2)
        #expect(!rows.contains { if case .notice = $0 { true } else { false } })
    }

    /// Die drei Störfall-Texte müssen in beiden Tabellen ausdrücklich stehen — ein fehlender Eintrag
    /// bricht den Test (der Platzhalter als Rückfallwert macht ihn sichtbar, anders als
    /// `localizedString`, das bei fehlendem Eintrag den Schlüssel zurückgibt).
    @Test(arguments: MetadataKeyVendingNotice.allCases)
    func noticeTextsArePresentInBothTables(notice: MetadataKeyVendingNotice) throws {
        try Self.expectExplicitEntries(forKey: notice.localizationKey)
    }

    @Test(arguments: ["Metadaten", "QR-Code zu themoviedb.org"])
    func settingsKeyIsTranslatedInBothLanguages(key: String) throws {
        try Self.expectExplicitEntries(forKey: key)
    }

    /// Die Adresszeile der Apple TV und der Link stammen aus derselben festen Konstante.
    @Test func linkAndAddressLineShareOneConstant() {
        #expect(LuminaTVWebLinks.tmdb == TMDBAttribution.urlString)
        #expect(TMDBAttribution.url.host() == "www." + TMDBAttribution.displayAddress)
    }

    /// Der Rest hinter Attribution und Weg: genau der Hinweis, wenn es einen gibt, sonst nichts.
    private static func expectedNoticeRows(
        for notice: MetadataKeyVendingNotice?
    ) -> [TMDBSettingsPresentation.Row] {
        guard let notice else { return [] }
        return [TMDBSettingsPresentation.Row.notice(notice)]
    }

    private static let missing = "\u{1}fehlt\u{1}"

    private static func expectExplicitEntries(forKey key: String) throws {
        for language in ["de", "en"] {
            let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try #require(Bundle(path: path))
            let value = bundle.localizedString(forKey: key, value: missing, table: nil)
            #expect(value != missing, "Eintrag fehlt in \(language).lproj für \(key)")
            if language == "en" {
                #expect(value != key, "Englische Übersetzung fehlt für \(key).")
            }
        }
    }
}

// MARK: - Bewerten im App Store

/// Der Bewerten-Link unter „Über LuminaTV“: Er muss auf die Bewertungsseite GENAU dieser App zeigen
/// (App-ID 6791659238) — eine vertippte Ziffer führte still auf eine fremde oder leere Seite.
@Suite struct AppStoreReviewLinkHostedTests {

    @Test func linkOpensTheWriteReviewPageOfLuminaTV() throws {
        let components = try #require(URLComponents(string: LuminaTVWebLinks.appStoreReview))
        #expect(components.scheme == "https")
        #expect(components.host == "apps.apple.com")
        #expect(components.path == "/app/id6791659238")
        #expect(components.queryItems == [URLQueryItem(name: "action", value: "write-review")])
    }

    @Test func rowTitleIsTranslatedInBothLanguages() throws {
        for (language, expected) in [("de", "LuminaTV bewerten"), ("en", "Rate LuminaTV")] {
            let path = try #require(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try #require(Bundle(path: path))
            #expect(bundle.localizedString(forKey: "LuminaTV bewerten", value: "\u{1}", table: nil) == expected)
        }
    }
}
