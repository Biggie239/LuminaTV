import Foundation
import SwiftUI
import IPTVSync

/// B-789: Wortlaut der rechtlich vorgeschriebenen Hinweise — an EINER Stelle, weil iPhone/iPad
/// (`LegalNoticesScreen`) und Apple TV (`TVLegalNoticesScreen`) dieselben Sätze zeigen müssen und
/// zwei Kopien auseinanderlaufen würden. Die Darstellung unterscheidet sich, der Text nicht.
///
/// **Freigegeben vom Nutzer am 2026-09-04** (Basis inkl. VLCKit). Änderungen an diesen Sätzen
/// sind keine Implementierungsdetails — sie brauchen eine erneute Freigabe.
///
/// **B-902 (PR 7): Der TMDB-Wortlaut (`tmdbCredit`, `tmdbNoticeTitle`, `tmdbAttribution`, `tmdbRowTitle`,
/// `tmdbLogoLabel`) ersetzt den TheTVDB-Block; **Wortlaut freigegeben 2026-11-21** (Pflichtsatz, Danksagung,
/// 1.1-Zeilen). Der Pflichtsatz folgt den aktuellen API-Bedingungen von TMDB (Abschnitt „Attribution“), nicht
/// mehr der 1.1-Fassung; das Logo und die Zeile „TMDB im Web“ sind der 1.1-Stand. Der Anbieterdaten-Absatz
/// in den Nutzungsbedingungen (F6, freigegeben 2026-10-16) bleibt unverändert.
///
/// **Immer sichtbar:** Es gibt keinen Schalter, an dem der Block hängen könnte (ADR 0013); die frühere
/// Bedingung „Sofern … eingeschaltet ist“ und die Build-Konstante `showsTVDBNotice` entfallen. Die
/// Attributionspflicht tragen allein „Rechtliches“ und die Einstellungen „Metadaten“ (Nutzerentscheid
/// 2026-11-21: kein Hinweis auf Detailseiten und an den Trend-Reihen).
///
/// Alle Werte sind `LocalizedStringKey` in WERT-Position. Sie tauchen deshalb nicht in
/// `extractLocStrings` auf — das erfasst nur Literale in Aufruf-Position. Die Einträge in
/// `Localizable.xcstrings` sind von Hand gepflegt und müssen bei jeder
/// Textänderung mitgezogen werden.
///
/// `@MainActor` wie bei `AppResetScopeText`: `LocalizedStringKey` ist nicht `Sendable`, und alle
/// Aufrufer sind ohnehin Views.
@MainActor
enum LegalNoticesText {

    // MARK: - Block 0: Open Source

    /// B-911: LuminaTV selbst unter der GPL. **Wortlaut freigegeben 2026-12-18.** Der Block steht oben, weil er die
    /// App selbst betrifft; die Danksagungen darunter betreffen fremde Bausteine.
    static let openSourceTitle: LocalizedStringKey = "Open Source"
    static let openSourceSummary = LocalizedStringKey(openSourceSummaryKey)

    /// Der Schlüssel (zugleich der deutsche Wortlaut) als Zeichenkette: Der Sprachtest liest ihn von hier und
    /// vergleicht DE und EN mit dem freigegebenen Wortlaut, statt einen eigenen Schlüssel zu wiederholen.
    nonisolated static let openSourceSummaryKey =
        "LuminaTV ist freie Software: Sie dürfen den Quellcode unter der GNU General Public License, Version 3 oder "
        + "später, nutzen, verändern und weitergeben. Name und App-Icon von LuminaTV sind davon ausgenommen. Den "
        + "Quellcode jeder Version finden Sie auf GitHub."
    static let sourceCodeRowTitle: LocalizedStringKey = "Quellcode auf GitHub"
    static let luminaTVLicenseRowTitle: LocalizedStringKey = "Lizenztext von LuminaTV"

    // MARK: - Block 1: Danksagungen und Lizenzen

    static let acknowledgementsTitle: LocalizedStringKey = "Danksagungen und Lizenzen"
    static let acknowledgementsIntro: LocalizedStringKey = "LuminaTV nutzt Software und Daten Dritter."
    static let vlcKitCredit = LocalizedStringKey(
        """
        VLCKit — Wiedergabe-Bibliothek des VideoLAN-Projekts, verwendet unter der GNU Lesser General Public License, \
        Version 2.1. Der vollständige Lizenztext liegt dieser App bei.
        """
    )
    static let tmdbCredit = LocalizedStringKey(
        """
        TMDB — Poster, Szenenbilder, Beschreibungen, Besetzungsangaben und Wertungen zu Filmen und Serien \
        sowie die Wochenlisten der Trend-Reihen.
        """
    )
    /// B-909 PR 2 (Plan 9): Danksagung für die zusätzlichen Wertungen. **Wortlaut braucht Freigabe.**
    static let mdblistCredit: LocalizedStringKey = "Zusätzliche Wertungen über MDBList (mdblist.com)"
    /// B-907 PR 5b: Quellenangabe für die Zeitmarken. **Wortlaut freigegeben 2026-12-01 (D3).**
    static let introdbCredit: LocalizedStringKey = "Zeitmarken für Intro, Rückblick und Abspann: IntroDB (introdb.app)"
    /// Markenhinweis zu den gezeigten Namen und Logos (mit den Logos Pflicht, nicht Kür).
    static let ratingsTrademarkNotice = LocalizedStringKey(
        """
        Namen und Logos von IMDb, Rotten Tomatoes, Metacritic und Letterboxd sind Marken ihrer jeweiligen \
        Inhaber. LuminaTV ist mit diesen Unternehmen nicht verbunden.
        """
    )
    /// Von IMDb verlangte Zeile, **wörtlich und in beiden Sprachen englisch** (Plan 7.2/9).
    static let imdbTrademarkLine: LocalizedStringKey =
        "IMDb, IMDbPro, STARmeter and all related logos are trademarks of IMDb.com, Inc. or its affiliates."
    static let licenseTextRowTitle: LocalizedStringKey = "Lizenztext von VLCKit"
    static let vlcKitSourceRowTitle: LocalizedStringKey = "Quellcode von VLCKit"

    // MARK: - Block 2: Hinweis zu TMDB

    static let tmdbNoticeTitle: LocalizedStringKey = "Hinweis zu TMDB"
    /// Der von TMDB vorgeschriebene Satz (API-Bedingungen, Abschnitt „Attribution“,
    /// `themoviedb.org/api-terms-of-use`, abgerufen 2026-11-21): „This [website, program, service,
    /// application, product] uses TMDB and the TMDB APIs but is not endorsed, certified, or otherwise
    /// approved by TMDB.“ Die englische Fassung in der Tabelle MUSS exakt „This product uses TMDB and the
    /// TMDB APIs but is not endorsed, certified, or otherwise approved by TMDB.“ lauten — das ist kein
    /// Übersetzungsspielraum, sondern die Bedingung selbst. Der Satz steht hier, in den Einstellungen
    /// („Metadaten“) und damit „prominent in der Anwendung“; das Logo steht jeweils daneben.
    static let tmdbAttribution = LocalizedStringKey(
        """
        Dieses Produkt nutzt TMDB und die TMDB-APIs, wird von TMDB aber weder unterstützt noch zertifiziert \
        noch anderweitig genehmigt.
        """
    )
    static let tmdbRowTitle: LocalizedStringKey = "TMDB im Web"
    /// Beschriftung des Logos für VoiceOver — das Bild trägt sonst keine Bedeutung.
    static let tmdbLogoLabel: LocalizedStringKey = "The Movie Database"

    // MARK: - Block 3: Nutzungsbedingungen

    static let termsTitle: LocalizedStringKey = "Nutzungsbedingungen"
    static let termsParagraphs: [LocalizedStringKey] = [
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
        // B-824 (F6, freigegeben 2026-10-16; auf Anbieterdaten begrenzt und TMDB-Verweis ergänzt, freigegeben 2026-11-21, B-902 PR 7; Programmdatei ergänzt, freigegeben 2026-11-30, B-904 E7): Haftungshinweis zu Anbieterdaten.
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
        "Es gilt deutsches Recht."
    ]

    // MARK: - Block 4: Datenschutz

    static let privacyTitle: LocalizedStringKey = "Datenschutz"
    /// **Freigegeben 2026-11-21 (B-902 PR 7):** Der TMDB-Satz trägt die Information über den
    /// automatischen TMDB-Datenfluss in der App (F11: kein Hinweis beim ersten Start, dafür hier und in der
    /// Datenschutzerklärung). Der IntroDB-Satz am Ende ist **freigegeben 2026-12-01 (B-907, D1)**.
    static let privacySummary = LocalizedStringKey(
        """
        LuminaTV führt kein Nutzerkonto und bindet keine Analyse-, Werbe- oder Tracking-Dienste ein. Quellen, \
        Favoriten und Wiedergabefortschritt bleiben auf dem Gerät und – sofern iCloud aktiv ist – in Ihrer privaten \
        iCloud. Zugangsdaten liegen ausschließlich im Apple-Schlüsselbund. Für Bilder und Beschreibungen fragt \
        die App ab dem ersten Start ohne weiteres Zutun bei TMDB an und übermittelt dabei Titel und Jahr oder \
        die TMDB-Kennung des Anbieters sowie die Sprache; Konto-, Geräte- oder Zugangsdaten werden nicht \
        übertragen. Beim Start einer Serienfolge fragt die App außerdem bei IntroDB nach Zeitmarken und \
        übermittelt dabei die IMDb-Nummer der Serie sowie Staffel- und Folgennummer; das lässt sich in den \
        Wiedergabe-Einstellungen abschalten.
        """
    )
    static let privacyRowTitle: LocalizedStringKey = "Vollständige Datenschutzerklärung"

    /// **Freigegeben 2026-12-06 (B-905, E10):** Die Ergänzung zu eigenen EPG-Quellen steht hinter
    /// `privacySummary`, als eigener Schlüssel (B-8) — die Kurzfassung bleibt Byte für Byte unverändert.
    /// Sie erscheint nur mit dem Freigabeschalter (`showsPrivacyEPGSourcesAddendum`): Sonst beschriebe sie
    /// eine Funktion, die dieser Build nicht anbietet. Auf iPhone, iPad und Apple TV derselbe Wortlaut.
    static let privacyEPGSourcesAddendum = LocalizedStringKey(privacyEPGSourcesAddendumKey)

    /// Der Schlüssel (zugleich der deutsche Wortlaut) als Zeichenkette: Der Sprachtest liest ihn von hier und
    /// prüft DE und EN gegen §23.15, statt einen Schlüssel im Test zu wiederholen.
    nonisolated static let privacyEPGSourcesAddendumKey =
        "Eigene EPG-Quellen ruft die App direkt bei den von Ihnen eingetragenen Adressen ab; deren Betreiber "
        + "sehen dabei Ihre IP-Adresse und die Abrufzeiten. Die Abrufe laufen nicht über Server von LuminaTV."

    /// Ob die Datenschutz-Ergänzung zu eigenen EPG-Quellen angezeigt wird: genau mit dem Freigabeschalter.
    nonisolated static func showsPrivacyEPGSourcesAddendum(epgSourcesOffered: Bool) -> Bool {
        epgSourcesOffered
    }

    // MARK: - Block 5: Impressum

    static let imprintTitle: LocalizedStringKey = "Impressum"
    /// Seit 2026-11 bewusst ohne Name und Anschrift in der App (Nutzerentscheid 2026-11-03): Die
    /// vollständige Anbieterkennzeichnung nach § 5 DDG steht im Web-Impressum von BuildingVibes und
    /// ist von hier aus mit einem Tipp (iPhone/iPad) bzw. per QR-Code (Apple TV) erreichbar.
    static let imprintSummary = LocalizedStringKey(
        """
        LuminaTV ist ein Angebot von BuildingVibes. Anbieterangaben und Kontakt stehen im Impressum auf \
        buildingvibes.de.
        """
    )
    static let imprintRowTitle: LocalizedStringKey = "Impressum im Web"
    /// Bewusst KEIN `LocalizedStringKey`: Eine E-Mail-Adresse wird nicht übersetzt. Dieselbe
    /// Markenadresse wie auf der LuminaTV-Supportseite, keine persönliche.
    static let imprintEmail = "support@buildingvibes.de"

    // MARK: - Einstieg und Hilfstexte

    static let entryRowTitle: LocalizedStringKey = "Rechtliche Hinweise"
    static let entryRowHint = LocalizedStringKey(
        """
        Öffnet Open Source, Danksagungen, Lizenzen, Nutzungsbedingungen, Datenschutz und Impressum.
        """
    )
    static let screenTitle: LocalizedStringKey = "Rechtliches"
    static let licenseTextLoadFailure: LocalizedStringKey = "Der Lizenztext konnte nicht geladen werden."
    /// Nur auf der Apple TV und nur am ERSTEN Block: Dort ist Blaettern eine Fokusbewegung und
    /// keine Wischgeste auf dem Text, das muss VoiceOver einmal sagen.
    static let licenseScrollHint: LocalizedStringKey = "Zum Weiterlesen nach unten wischen."
}

/// Welcher beiliegende Lizenztext geladen werden soll. Beide liegen unter `Apple/Shared/Legal/`.
enum BundledLicenseResource: Hashable {
    case vlcKit
    /// B-911: die GPL von LuminaTV selbst, Byte für Byte die `LICENSE` des öffentlichen Repos.
    case luminaTV

    var resourceName: String {
        switch self {
        case .vlcKit: BundledLicenseText.vlcKitResourceName
        case .luminaTV: BundledLicenseText.luminaTVResourceName
        }
    }
}

/// Lädt mitgelieferte LGPL-Volltexte aus dem App-Bundle (B-789, Nutzerentscheid 2026-09-04:
/// Volltext statt Link — die LGPL verlangt eine beiliegende Kopie, und ohne Netz wäre ein Link
/// wertlos). VLCKit: unveränderte `COPYING.txt` aus dem VLCKit-Paket.
enum BundledLicenseText {
    /// Dateiname ohne Endung im App-Bundle. Kein `LocalizedStringKey` — ein Lizenztext wird nicht
    /// übersetzt, die LGPL gilt in ihrer englischen Originalfassung.
    static let vlcKitResourceName = "VLCKit-LGPL-2.1"
    static let luminaTVResourceName = "LuminaTV-GPL-3.0"

    /// `nil`, wenn die Ressource fehlt oder nicht lesbar ist. Die Aufrufer zeigen dann
    /// `LegalNoticesText.licenseTextLoadFailure` statt einer leeren Fläche — ein stiller
    /// Leerzustand sähe wie ein fertig geladener Text ohne Inhalt aus.
    static func load(_ resource: BundledLicenseResource, bundle: Bundle = .main) -> String? {
        guard let url = bundle.url(forResource: resource.resourceName, withExtension: "txt") else {
            return nil
        }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    static func vlcKit(bundle: Bundle = .main) -> String? {
        load(.vlcKit, bundle: bundle)
    }

    static func luminaTV(bundle: Bundle = .main) -> String? {
        load(.luminaTV, bundle: bundle)
    }

    /// Obergrenze eines Blocks in Zeilen — grob eine Bildschirmhöhe bei 24 pt auf dem Fernseher.
    /// Ein Fokusschritt soll etwa eine Seite weiterblättern: deutlich kleiner hieße dauernd
    /// wischen, deutlich größer hieße, dass der Fokus auf etwas steht, das gar nicht ganz
    /// sichtbar ist.
    static let tvChunkMaxLines = 14

    /// Zerlegt den Lizenztext in Blöcke, **ohne einen Absatz zu zerreißen**.
    ///
    /// **Warum es das gibt (Gerätebefund Apple TV, 2026-09-04):** Der Bildschirm hatte kein
    /// einziges fokussierbares Element. Auf tvOS hängt daran beides — ein Scrollbereich ohne
    /// Fokus lässt sich nicht bewegen, und der Fokus betrat die gepushte Seite nie, weshalb die
    /// Zurück-Taste die App verließ statt zurückzunavigieren. Vom beiliegenden Lizenztext war
    /// damit nur der erste Bildschirm lesbar, und genau die Lesbarkeit ist die LGPL-Auflage.
    /// Fokussierbare Blöcke lösen beides an der Wurzel.
    ///
    /// Reine Funktion, damit die Zerlegung prüfbar ist: Kein Block darf leer sein, kein Absatz
    /// zerrissen, und wieder zusammengefügt muss exakt der Ausgangstext herauskommen — ein
    /// Lizenztext, dem beim Blättern eine Zeile fehlt, wäre schlimmer als gar keiner.
    static func chunked(_ text: String, maxLines: Int = tvChunkMaxLines) -> [String] {
        let paragraphs = text
            .components(separatedBy: "\n\n")
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

        var chunks: [String] = []
        var current: [String] = []
        var currentLines = 0

        for paragraph in paragraphs {
            let lines = paragraph.components(separatedBy: "\n").count
            // **Die Leerzeile zwischen zwei Absätzen zählt mit.** Ohne sie rechnete die Grenze
            // an der Wirklichkeit vorbei: Drei Absätze mit 5, 5 und 4 Zeilen ergaben rechnerisch
            // genau 14, gezeichnet aber 16 — zehn Blöcke waren dadurch höher als eine
            // Bildschirmseite, und der Fokus stand auf etwas, das nicht ganz sichtbar war.
            // Gefunden vom eigenen Test, nicht am Gerät.
            let cost = current.isEmpty ? lines : lines + 1
            // Ein einzelner überlanger Absatz bildet seinen eigenen Block, statt gekürzt oder
            // mitten im Satz getrennt zu werden.
            if !current.isEmpty, currentLines + cost > maxLines {
                chunks.append(current.joined(separator: "\n\n"))
                current = [paragraph]
                currentLines = lines
                continue
            }
            current.append(paragraph)
            currentLines += cost
        }
        if !current.isEmpty {
            chunks.append(current.joined(separator: "\n\n"))
        }
        return chunks
    }
}

/// **Die eine Ausgabestelle der Datenschutz-Ergänzung zu eigenen EPG-Quellen** (B-905 PR 6d, E10, N-8). Beide
/// Rechtsseiten (`LegalNoticesScreen` auf iPhone/iPad, `TVLegalNoticesScreen` auf Apple TV) setzen genau diese
/// Ansicht hinter die Kurzfassung und geben nur ihre Zeilenform mit (`row`): Die Bedingung (Freigabeschalter)
/// und der produktive Schlüssel stehen hier und nirgends sonst, damit ein gehosteter Anzeigetest sie belegt.
struct PrivacyEPGSourcesAddendumView<Row: View>: View {
    let epgSourcesOffered: Bool
    private let row: (LocalizedStringKey) -> Row

    init(epgSourcesOffered: Bool, @ViewBuilder row: @escaping (LocalizedStringKey) -> Row) {
        self.epgSourcesOffered = epgSourcesOffered
        self.row = row
    }

    var body: some View {
        if LegalNoticesText.showsPrivacyEPGSourcesAddendum(epgSourcesOffered: epgSourcesOffered) {
            row(LegalNoticesText.privacyEPGSourcesAddendum)
        }
    }
}
