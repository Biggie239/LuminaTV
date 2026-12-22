// `logQuietFailure` wohnt seit PR #469 einmalig in `IPTVSync`
// (`Packages/IPTVCore/Sources/IPTVSync/QuietFailureLogging.swift`). Vorher stand dieselbe
// Funktion zweimal byte-identisch im Repo — einmal hier, einmal im Player-Sitzungsmodul. Beide
// schrieben denselben Kanal im selben Format, aber nichts erzwang den Gleichlauf.
//
// Alle Aufrufer im App-Ziel importieren `IPTVSync` ohnehin; an den Aufrufstellen ändert sich
// deshalb nichts.
//
// **Warum die Datei stehen bleibt statt gelöscht zu werden:** Sie ist im pbxproj beider
// App-Targets einzeln referenziert. Ein Löschen verlangt entweder einen Handeingriff am
// pbxproj oder einen `xcodegen generate`-Lauf (seit B-930 D2-2 ohne CocoaPods ungefährlich,
// das erzeugte pbxproj wird mitcommittet). Für eine reine Aufräumarbeit bleibt es ein Eingriff in die
// Projektdatei, den das nächste ohnehin nötige Generieren miterledigt.
//
// **Von allein verschwindet sie nicht.** XcodeGen nimmt auf, was im Dateibaum liegt — eine
// vorhandene Datei bleibt im Projekt, egal wie oft generiert wird. Wer das nächste Mal ohnehin
// generiert, löscht sie im selben Zug.
