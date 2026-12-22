import Foundation
import IPTVMetadata
import IPTVModels
import IPTVTopShelf

/// Poster für die tvOS-Bühne — B-747, gefunden bei der Geräteabnahme am 2026-08-31.
///
/// **Seit B-868 ungenutzt (bewusst im Code belassen, Nutzerentscheid 2026-11-10).** Die Bühne
/// holt ihre Bilder nicht mehr über diesen TMDB-Nachschlag, sondern lädt `card.item.posterURLString`
/// — dasselbe Bild wie die Karte in der App — und legt es lokal ab (`TopShelfImageStore`). Der
/// Publisher ruft diesen Typ nicht mehr auf; er bleibt samt `StagePosterStoreHostedTests` stehen,
/// bis entschieden ist, ob er entfällt.
///
/// **Warum es diesen zweiten Weg gibt.** `RailArtworkStore.posterURL(for:)` überspringt den
/// Nachschlag, sobald der Anbieter ein eigenes Bild mitliefert. Für die App ist das
/// richtig und seit Langem so gewollt — dort darf das Anbieter-Cover erscheinen.
///
/// Die Bühnen-Datei ließ aber in Fassung 1 ausschließlich den Bild-Host der Anreicherung zu
/// (Invariante I2 des Top-Shelf-Plans; seit B-868 gilt I2′, siehe `TopShelfStageEntry`): Ein
/// Anbieter-Host darin ginge an einen fremden Systemprozess, der ihn ans Netz weiterreicht. Beides zusammen heißt: **Bei jedem Anbieter, der Cover mitliefert, bleibt
/// die Bühne leer.** Genau so am Gerät beobachtet — die Erweiterung lief nachweislich, und
/// trotzdem war kein einziger Eintrag da, in beiden Abschnitten.
///
/// **Eigener Speicher statt eines Zweigs in `RailArtworkStore`**, aus zwei Gründen:
///
/// 1. Ein Treffer, der nur für die Bühne geholt wurde, darf nie beeinflussen, was die App
///    anzeigt. Sonst wechselte ein Anbieter-Cover in der Rail unbemerkt zum TMDB-Bild.
/// 2. `RailArtworkStore.swift` liegt exakt an der Längengrenze des Projekts; jede Zeile dort
///    hätte sie gerissen (T-007-Muster).
///
/// **Die Schlüsselregel bleibt geteilt.** Der Schlüssel kommt aus `EnrichmentIdentity.displayKey`
/// (IPTVMetadata) — zwei Kopien derselben Regel wären genau die Sorte Duplikat, die irgendwann
/// auseinanderläuft und dann zwei verschiedene Bilder für denselben Titel liefert. Mit Anbieter-
/// Kennung liegen gleichnamige Titel getrennt; die Bühne fragt den Lader per
/// Identität und liest dieselbe Zeile wie die Karte.
@MainActor
@Observable
final class StagePosterStore {
    private var urls = ArtworkURLCache<EnrichmentDisplayKey>()
    private let flight = ArtworkSingleFlight<EnrichmentDisplayKey>()
    private let loader: CardArtworkLoader
    private let policy: () -> EnrichmentPolicy

    init(
        loader: CardArtworkLoader,
        policy: @escaping () -> EnrichmentPolicy = { EnrichmentPolicy.standard }
    ) {
        self.loader = loader
        self.policy = policy
    }

    /// Das gecachte TMDB-Poster, oder `nil`. Kein Netz.
    func posterURL<Channel: CatalogDisplayable>(for channel: Channel) -> String? {
        guard let identity = identity(for: channel) else { return nil }
        return urls[identity.displayKey]
    }

    /// Holt fehlende Poster nach — **ohne** den `logoURL`-Riegel, das ist der ganze Unterschied
    /// zum Weg der App. Die Produktions-Policy ist seit B-796 fest aktiv; Tests können den
    /// injizierten Policy-Wert weiterhin gezielt einschränken.
    ///
    /// **Zwei Abschnitte, zwei Kontingente — und beide kommen aus `TopShelfStageFile`**.
    /// Die erste Fassung hatte einen gemeinsamen Deckel von 18 auf
    /// einer zusammengeworfenen Liste. Die Weiterschauen-Reihe trägt aber bis zu 40 Karten:
    /// Ab 18 davon bekam „Entdecken" **keinen einzigen** Nachschlag, während gleichzeitig acht
    /// Weiterschauen-Abrufe ins Leere liefen, weil die Datei ohnehin nur zehn aufnimmt.
    ///
    /// Die Grenzen stehen deshalb hier und werden aus der Datei abgeleitet, nicht beim Aufrufer
    /// wiederholt — eine zweite Zahl derselben Bedeutung liefe irgendwann auseinander.
    func loadIfNeeded<Channel: CatalogDisplayable>(
        continueChannels: [Channel],
        discoverChannels: [Channel]
    ) async {
        await loadIfNeeded(for: continueChannels.prefix(TopShelfStageFile.maxContinueEntries))
        await loadIfNeeded(for: discoverChannels.prefix(TopShelfStageFile.maxDiscoverEntries))
    }

    /// **Abbruch wird an jeder Wartegrenze geprueft**.
    ///
    /// Der Home-Neuaufbau haengt an `.task(id:)`. Aendert sich die Quelle oder der Datenstand,
    /// bricht SwiftUI den alten Lauf ab — aber ein Abbruch beendet keine bereits laufende
    /// Funktion, und der Lader kann eine schon abgebrochene Anfrage noch mit einem Ergebnis
    /// zurueckkommen lassen. Ohne diese Riegel legte der alte Lauf sein Ergebnis ab, arbeitete
    /// die restlichen Kandidaten ab, und der Schreiber setzte anschliessend einen ueberholten
    /// Stand ueber den frischen. Dieselbe Fehlerklasse wie bei PR #429, an neuer Stelle.
    ///
    /// Deshalb drei Stellen: am Einstieg, vor jedem weiteren Kandidaten und — die wichtigste —
    /// unmittelbar vor dem Ablegen im Speicher, also nach dem `await` auf den Lader.
    private func loadIfNeeded<Channel: CatalogDisplayable>(
        for channels: ArraySlice<Channel>
    ) async {
        guard policy().allowsArtwork, !Task.isCancelled else { return }
        for channel in channels {
            guard !Task.isCancelled else { return }
            guard let identity = identity(for: channel) else { continue }
            let key = identity.displayKey
            guard urls[key] == nil else { continue }
            await flight.runMeasured(
                key,
                hasStoredValue: { urls[key] != nil },
                work: { [self] in
                    guard urls[key] == nil else { return }
                    // `providerPosterURL: nil` ist der Kern der Sache: So sucht der Lader
                    // wirklich bei TMDB, statt das Anbieter-Bild durchzureichen.
                    let poster = await loader.posterURL(identity, providerPosterURL: nil)
                    // NACH dem await: Ein Ergebnis, das niemand mehr braucht, wird verworfen
                    // statt abgelegt.
                    guard !Task.isCancelled, let poster else { return }
                    urls.insert(poster, forKey: key)
                }
            )
        }
    }

    private func identity<Channel: CatalogDisplayable>(for channel: Channel) -> EnrichmentIdentity? {
        guard policy().allowsArtwork else { return nil }
        return EnrichmentIdentity(channel: channel)
    }
}
