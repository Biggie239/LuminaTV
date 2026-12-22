import Testing
import SwiftData
import Foundation
import IPTVModels
@testable import IPTVSync

/// Nachbau des Anreicherungs-Modells VOR B-753 Schritt ②: dieselben Felder, derselber alte
/// Index, aber **ohne** `alternateSearchKey`. Dient allein dazu, einen Alt-Speicher anzulegen.
///
/// Der Trick liegt im Namen: SwiftData benennt die Tabelle nach dem **unqualifizierten** Typnamen,
/// ein verschachtelter Typ traegt also denselben Tabellennamen wie das Produktionsmodell. Weil
/// die ganze Aussagekraft des Migrationstests daran haengt, prueft
/// `derNachbauIstWirklichDerVorgaengerUndTraegtDenselbenTabellennamen` das zuerst.
enum Vorgaenger {
    @Model
    final class CachedEnrichment {
        #Index<CachedEnrichment>([\.tmdbID, \.mediaTypeRawValue], [\.searchKey])

        var tmdbID: Int = 0
        var mediaTypeRawValue: String = ""
        var posterURL: String?
        var backdropURL: String?
        var plot: String?
        var genre: String?
        var rating: String?
        var year: Int?
        var searchKey: String?
        var fetchedAt: Date = Date()
        var hasFullDetails: Bool = false
        var contentLanguageRawValue: String?

        init(
            tmdbID: Int, mediaTypeRawValue: String, posterURL: String?, searchKey: String?,
            contentLanguageRawValue: String?
        ) {
            self.tmdbID = tmdbID
            self.mediaTypeRawValue = mediaTypeRawValue
            self.posterURL = posterURL
            self.searchKey = searchKey
            self.contentLanguageRawValue = contentLanguageRawValue
        }
    }
}

/// B-753 Schritt ②: die Schema-Seite des Zweitnamens.
///
/// `CachedEnrichment` bekommt ein zusaetzliches, optionales Feld und einen zweiten Index. Beides
/// ist additiv, und der Anreicherungs-Cache ist rein lokal (Architekturregel 3) — er geht nie
/// ueber CloudKit, also entsteht hier keine Sync-Frage.
///
/// **Der Bestandsweg wird wirklich gelaufen**: Ein Speicher, der die Spalte noch
/// nicht hat, wird angelegt, befuellt, geschlossen — und dann mit dem neuen Schema geoeffnet. Das
/// ist der Weg, auf dem ein Fehlschlag den App-Start auf jedem Bestandsgeraet kostete. Wie sich
/// der Alt-Stand nachstellen laesst, steht an `Vorgaenger`.
@Suite struct EnrichmentAlternateKeySchemaTests {

    /// Die **beiden Voraussetzungen** des Migrationstests, zuerst geprueft. Ohne sie koennte er
    /// bestehen, ohne irgendetwas zu belegen:
    ///
    /// 1. Beide Modelle beschreiben dieselbe Tabelle — sonst legt der zweite Schritt schlicht
    ///    eine neue an, statt eine bestehende zu migrieren.
    /// 2. Der Nachbau kennt die neue Spalte wirklich NICHT — sonst waere der „Alt"-Speicher in
    ///    Wahrheit schon der neue, und die Migration faende gar nicht statt. Genau dieser Fall
    ///    entstuende still, wenn die Ersetzung in `alteTypen` einmal nicht mehr greift.
    @Test func derNachbauIstWirklichDerVorgaengerUndTraegtDenselbenTabellennamen() {
        let alt = Schema([Vorgaenger.CachedEnrichment.self]).entities
        let neu = Schema([IPTVModels.CachedEnrichment.self]).entities

        #expect(alt.map(\.name) == neu.map(\.name), "Ohne gleichen Tabellennamen belegt nichts.")

        let alteFelder = Set(alt.flatMap { $0.properties.map(\.name) })
        let neueFelder = Set(neu.flatMap { $0.properties.map(\.name) })
        #expect(alteFelder.contains("alternateSearchKey") == false, "Der Nachbau waere kein Alt.")
        #expect(neueFelder.contains("alternateSearchKey"), "Sonst pruefte der Test die falsche Spalte.")
    }

    /// **Der eigentliche Risikopfad.** Ein Speicher aus der Zeit vor diesem PR wird mit dem neuen
    /// Schema geoeffnet: Der Bestand muss unveraendert zurueckkommen, und danach muss sich der
    /// Zweitname nachtragen und abfragen lassen.
    @Test func einBestandsSpeicherOeffnetUndBehaeltSeinenInhalt() throws {
        let directory = try makeTemporaryDirectory()
        let storeURL = directory.appending(path: "local.store")

        // 1) Alt-Speicher anlegen — das komplette lokale Schema, nur mit dem Vorgaenger-Modell
        //    an der Stelle des erweiterten. So entsteht derselbe Stand wie auf einem Geraet.
        let alteTypen: [any PersistentModel.Type] = ModelContainerFactory.localTypes.map {
            ObjectIdentifier($0) == ObjectIdentifier(IPTVModels.CachedEnrichment.self)
                ? Vorgaenger.CachedEnrichment.self : $0
        }
        let altesSchema = Schema(alteTypen)
        do {
            let container = try ModelContainer(
                for: altesSchema,
                configurations: ModelConfiguration(schema: altesSchema, url: storeURL)
            )
            let context = ModelContext(container)
            context.insert(Vorgaenger.CachedEnrichment(
                tmdbID: 603, mediaTypeRawValue: "movie",
                posterURL: "https://image.tmdb.org/t/p/w500/matrix.jpg",
                searchKey: "movie|the matrix|1999",
                contentLanguageRawValue: "de"
            ))
            try context.save()
        }

        // 2) Mit dem NEUEN Schema oeffnen — hier wuerde eine misslungene Migration auffliegen.
        let neuesSchema = ModelContainerFactory.localSchema
        let container = try ModelContainer(
            for: neuesSchema, configurations: ModelConfiguration(schema: neuesSchema, url: storeURL)
        )
        let context = ModelContext(container)

        let bestand = try context.fetch(FetchDescriptor<IPTVModels.CachedEnrichment>())
        #expect(bestand.count == 1, "Der Bestand darf die Erweiterung nicht kosten.")
        let zeile = try #require(bestand.first)
        #expect(zeile.tmdbID == 603)
        #expect(zeile.searchKey == "movie|the matrix|1999")
        #expect(zeile.posterURL == "https://image.tmdb.org/t/p/w500/matrix.jpg")
        #expect(zeile.alternateSearchKey == nil, "Die neue Spalte kommt leer an.")

        // 3) Und der Nachtrag funktioniert auf der Bestandszeile — genau das tut die App beim
        //    naechsten Detail-Besuch.
        zeile.alternateSearchKey = "movie|the matrix|-"
        try context.save()

        let name = "movie|the matrix|-"
        let treffer = try context.fetch(FetchDescriptor<IPTVModels.CachedEnrichment>(
            predicate: #Predicate { $0.searchKey == name || $0.alternateSearchKey == name }
        ))
        #expect(treffer.map(\.tmdbID) == [603])
    }

    /// Rein lokal, nie in `syncedTypes` — der Anreicherungs-Cache ist ein Lesecache, kein
    /// Nutzerdatum (Architekturregel 3).
    @Test func enrichmentCacheBleibtReinLokal() {
        let lokal = Set(ModelContainerFactory.localTypes.map { ObjectIdentifier($0) })
        let synchronisiert = Set(ModelContainerFactory.syncedTypes.map { ObjectIdentifier($0) })

        #expect(lokal.contains(ObjectIdentifier(CachedEnrichment.self)))
        #expect(synchronisiert.contains(ObjectIdentifier(CachedEnrichment.self)) == false)
    }

    /// Ein Speicher auf der Platte nimmt den Zweitnamen an, gibt ihn nach dem Schliessen und
    /// erneuten Oeffnen unveraendert zurueck, und beide Namen finden dieselbe Zeile.
    @Test func einPlattenSpeicherTraegtBeideNamenUeberEinenNeustart() throws {
        let directory = try makeTemporaryDirectory()
        let storeURL = directory.appending(path: "local.store")
        let schema = ModelContainerFactory.localSchema

        do {
            let container = try ModelContainer(
                for: schema, configurations: ModelConfiguration(schema: schema, url: storeURL)
            )
            let context = ModelContext(container)
            context.insert(CachedEnrichment(
                tmdbID: 603, mediaTypeRawValue: "movie",
                posterURL: "https://image.tmdb.org/t/p/w500/matrix.jpg",
                searchKey: "movie|the matrix|1999",
                alternateSearchKey: "movie|the matrix|-"
            ))
            try context.save()
        }

        let container = try ModelContainer(
            for: schema, configurations: ModelConfiguration(schema: schema, url: storeURL)
        )
        let context = ModelContext(container)

        for name in ["movie|the matrix|1999", "movie|the matrix|-"] {
            let treffer = try context.fetch(FetchDescriptor<CachedEnrichment>(
                predicate: #Predicate { $0.searchKey == name || $0.alternateSearchKey == name }
            ))
            #expect(treffer.map(\.tmdbID) == [603], "Unter \(name) muss die Zeile kommen.")
        }
    }
}
