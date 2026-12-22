import Foundation
import IPTVModels

/// Ein Eintrag der tvOS-Bühne (Top Shelf) — B-747 PR 2.
///
/// **Warum dieser Typ nichts anderes tragen kann als das hier Aufgezählte.** Die Datei, in der
/// diese Einträge landen, liegt im geteilten Bereich und wird von einem FREMDEN Prozess gelesen,
/// der sie ans System weiterreicht. Deshalb gelten die Invarianten aus Plan §2b nicht als
/// Absicht, sondern als Bauart:
///
/// - **I1 — keine Abrufbarkeit.** Dieser Typ trägt **gar keine URL** (seit Fassung 2, B-868).
///   Zugangsdaten, Stream-Adressen, Anbieter-Hosts und Pfade haben hier keine Spalte, in der sie
///   stehen könnten. `sourceID` ist eine lokal vergebene UUID, `streamID` ist ohne Serveradresse
///   und Schlüsselbund bedeutungslos — aus dem Inhalt lässt sich keine Abrufadresse bauen.
/// - **I2′ — nur ein Token, kein Bild-Host.** Das Bild ist ein `TopShelfImageFile`: genau 64
///   Zeichen `[0-9a-f]`, der SHA-256 der Quelladresse. Die Erweiterung bildet daraus einen Pfad in
///   genau einem festen Verzeichnis (`TopShelfStage.imageURL(inContainer:file:)`) und erhält nie
///   einen Pfad aus der Datei. Die App hat das Bild vorher geladen, verkleinert und neu kodiert
///   (`TopShelfImageStore`); der Anbieter-Host verlässt die App nie Richtung Systemprozess.
///   Vorher (Fassung 1) galt I2 als Positivliste „nur `artworks.thetvdb.com`" — das schloss
///   Anbieter-Cover aus und ließ die Bühne bei jedem Anbieter mit eigenen Covern leer.
/// - **I3 — Erzwingung statt Konvention.** Der Initializer ist `init?` und alle Felder sind
///   `let`. Ein Eintrag, der I1/I2′ verletzt, kann nicht entstehen — und ein entstandener kann
///   nicht nachträglich verdorben werden. Aufrufer, die etwas Unpassendes anbieten, bekommen
///   `nil` und lassen den Eintrag weg (eine Bühne mit Bildlöchern sieht kaputt aus).
public struct TopShelfStageEntry: Sendable, Equatable {
    public enum Section: String, Sendable, Codable, CaseIterable {
        /// Die App nennt das „Weiterschauen".
        case continueWatching = "continue"
        /// Die App nennt das „Entdecken".
        case discover
    }

    /// Titel sind Katalogtexte, die ohnehin auf dem Bildschirm stehen. Der Deckel begrenzt nur
    /// die Dateigröße und schneidet Unfug ab.
    public static let maxTitleLength = 200

    public let section: Section
    public let title: String
    /// Verweis auf das lokale Bild im Bildverzeichnis (Fassung 2) — keine Adresse.
    public let imageFile: TopShelfImageFile
    /// Nur in `continueWatching` und dann echt zwischen 0 und 1. Ein Eintrag bei 1.0 ist fertig
    /// geschaut und gehört gar nicht auf die Bühne; ein Eintrag bei 0.0 wurde nie begonnen.
    /// `nil` heißt „angefangen, Position unbekannt" — die Erweiterung zeigt dann keinen Balken.
    public let progress: Double?
    /// Das Sprungziel. Derselbe Typ, den die Erweiterung zur URL baut und die App wieder parst.
    public let link: TopShelfDeepLink

    public init?(
        section: Section,
        title: String,
        imageFile: TopShelfImageFile,
        progress: Double?,
        link: TopShelfDeepLink
    ) {
        let sauberer = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sauberer.isEmpty, sauberer.count <= Self.maxTitleLength else { return nil }

        // Ohne Fortschritt ist in Ordnung; nur ein Entdecken-Eintrag MIT Fortschritt nicht.
        if let progress {
            guard section == .continueWatching, progress > 0, progress < 1 else { return nil }
        }

        self.section = section
        self.title = sauberer
        self.imageFile = imageFile
        self.progress = progress
        self.link = link
    }
}

// MARK: - Codable

/// Der Link wird in seine drei Bestandteile zerlegt, statt `TopShelfDeepLink` selbst `Codable`
/// zu machen: Eine synthetisierte Ableitung umginge dessen prüfenden Initializer, und damit
/// stünde beim Lesen wieder ein ungeprüfter Wert im Typ. So läuft auch das Dekodieren durch
/// dieselbe Tür wie das Bauen — ein manipuliertes oder halbes Feld wirft, und der Leser liefert
/// nach Invariante N3 `nil` statt eines faulen Eintrags.
extension TopShelfStageEntry: Codable {
    private enum CodingKeys: String, CodingKey {
        case section, title, imageFile, progress, kind, source, stream
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(section, forKey: .section)
        try container.encode(title, forKey: .title)
        try container.encode(imageFile, forKey: .imageFile)
        try container.encodeIfPresent(progress, forKey: .progress)
        try container.encode(link.kind.rawValue, forKey: .kind)
        try container.encode(link.sourceID, forKey: .source)
        try container.encode(link.streamID, forKey: .stream)
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kindRaw = try container.decode(String.self, forKey: .kind)
        let sourceID = try container.decode(UUID.self, forKey: .source)
        let streamID = try container.decode(String.self, forKey: .stream)
        guard let kind = ChannelKind(rawValue: kindRaw),
              let link = TopShelfDeepLink(kind: kind, sourceID: sourceID, streamID: streamID)
        else {
            throw DecodingError.dataCorruptedError(
                forKey: .kind, in: container, debugDescription: "Kein gültiges Sprungziel."
            )
        }
        let section = try container.decode(Section.self, forKey: .section)
        let title = try container.decode(String.self, forKey: .title)
        let imageFile = try container.decode(TopShelfImageFile.self, forKey: .imageFile)
        let progress = try container.decodeIfPresent(Double.self, forKey: .progress)
        guard let entry = TopShelfStageEntry(
            section: section, title: title, imageFile: imageFile, progress: progress, link: link
        ) else {
            throw DecodingError.dataCorruptedError(
                forKey: .title, in: container, debugDescription: "Eintrag verletzt I1/I2′."
            )
        }
        self = entry
    }
}
