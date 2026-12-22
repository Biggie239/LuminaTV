import Foundation
import IPTVSync

/// **Wann der Kopf ein Ergebnis übernehmen darf** (B-908 P6-5-1, Plan §30.b Grundsatz 7): nicht abgebrochen, **gleiche
/// Lese-Epoche** und **gleicher Auslöser der Titel-Listen** wie beim Start des Aufbaus. Der Auslöser trägt Betriebsart samt
/// Tor-Generation, Sperrzähler, Katalogzähler und Katalog-Generation (`TitleListTrigger`) und steht zugleich im
/// Aufgabenschlüssel (`CatalogHeroTaskID.titleList`): Jede Größe, deren Änderung ein Ergebnis verwirft, startet damit
/// auch einen neuen Lauf, der Kopf bleibt nie ohne Nachfolger leer. Rein, damit jede Größe einzeln prüfbar ist.
enum CatalogHeroAdoption {
    static func mayAdopt(
        isCancelled: Bool, startEpoch: ContentLockEpoch, nowEpoch: ContentLockEpoch,
        startTitleList: TitleListTrigger?, nowTitleList: TitleListTrigger?
    ) -> Bool {
        !isCancelled && startEpoch == nowEpoch && startTitleList == nowTitleList
    }
}

#if DEBUG
/// **Prüfnaht des Kopfes** (nur Debug, je Quelle): meldet das Ende jedes Aufbaus als „übernommen“ oder „verworfen“. Ohne
/// eingetragenen Haken ändert sie nichts; sie trägt weder Protokollzeilen noch Signposts (Plan §30.o, F-2).
@MainActor enum CatalogHeroProbe {
    static var onFinished: [UUID: (Bool) -> Void] = [:]

    static func finished(sourceID: UUID, adopted: Bool) { onFinished[sourceID]?(adopted) }
}
#else
@MainActor enum CatalogHeroProbe {
    static func finished(sourceID: UUID, adopted: Bool) {}
}
#endif
