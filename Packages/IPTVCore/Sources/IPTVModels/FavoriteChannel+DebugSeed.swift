#if DEBUG
import Foundation

/// **Prüfnaht für den Prüfstand (nur DEBUG, B-908 P6-7b-2):** setzt die Titelkennung einer Favoritenzeile, damit der
/// tvOS-Prüfstand einen Favoriten auf einer **entfernten** Fassung säen kann (eine Zeile mit gesetzter Kennung, deren Anker keine
/// Katalogzeile führt). Der Release-Build hat sie nicht: Die Datei ist ganz unter `#if DEBUG`, `titleKey` bleibt dort
/// `internal(set)`, und der Trichter (`SyncedTitleFields`) ist weiter der einzige Schreiber der Produktion. Sie öffnet kein Tor und
/// bindet keine Testnaht. **Aufrufer: nur der tvOS-Prüfstand (`TVVersionHarness`)** — das hält der Quelltext-Wächter
/// `TitleGroupingWriteGateTests` fest; jede andere Datei, die den Namen nennt, macht ihn rot.
extension FavoriteChannel {
    public func debugSeedTitleKey(_ key: String?) {
        titleKey = key
    }
}
#endif
