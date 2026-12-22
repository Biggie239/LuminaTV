# LuminaTV

LuminaTV ist ein nativer IPTV-Player für iPhone, iPad und Apple TV. Die App ist [im App Store](https://apps.apple.com/app/id6791659238) erhältlich; dieses Repository enthält ihren Quelltext ab Version 2.0.

**LuminaTV ist nur ein Abspieler.** Die App liefert keine Sender, Filme oder Serien und vermittelt keine Zugänge. Du richtest eigene Quellen ein und bist dafür verantwortlich, dass du sie nutzen darfst.

_English below._

## Was LuminaTV kann

- Quellen als M3U-Playlist oder über einen Xtream-Zugang
- Live-TV mit Programmführer, Filme und Serien mit Wiedergabefortschritt
- Favoriten, ausgeblendete Kategorien und Jugendschutz mit PIN
- Downloads für unterwegs auf iPhone und iPad
- Abgleich über die eigene private iCloud; Zugangsdaten liegen im Schlüsselbund

LuminaTV hat kein Nutzerkonto, kein Tracking und keine Analyse-Werkzeuge.

## Technik

- Swift 6 mit strenger Nebenläufigkeitsprüfung, SwiftUI und SwiftData, ab iOS, iPadOS und tvOS 26
- `Packages/IPTVCore`: lokales Swift Package mit der Fachlogik in 17 Modulen
- `Apple/Shared`, `Apple/iOS`, `Apple/tvOS`: Oberflächen; `Apple/TopShelf`: Erweiterung für die oberste Reihe des Apple TV
- Fremdcode: [VLCKit](https://github.com/videolan/vlckit) (LGPL 2.1), eingebunden über Swift Package Manager

Aufbau und Designsprache stehen in [Architecture.md](Architecture.md) und [Design.md](Design.md). „IPTVPlayer“ ist der interne Projektname. Kürzel wie „B-“ oder „PR“ mit einer Nummer sowie „ADR“, „Plan“ und „Handoff“ in Kommentaren verweisen auf Unterlagen des privaten Arbeits-Repositorys, die nicht veröffentlicht sind.

## Bauen

Voraussetzungen: ein Mac mit Apple Silicon und Xcode 27.2 oder neuer. Beim ersten Bau lädt Xcode VLCKit, rund 910 MB.

```sh
# iPhone- und iPad-App für den Simulator, ohne Signierung
xcodebuild build -project IPTVPlayer.xcodeproj -scheme IPTVPlayer-iOS \
  -destination 'generic/platform=iOS Simulator' CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO

# Apple-TV-App für den Simulator, ohne Signierung
xcodebuild build -project IPTVPlayer.xcodeproj -scheme IPTVPlayer-tvOS \
  -destination 'generic/platform=tvOS Simulator' CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO

# Tests der Fachlogik; den Simulatornamen an dein Xcode anpassen
xcodebuild test -project Packages/IPTVCorePackageTests/IPTVCorePackageTests.xcodeproj -scheme IPTVCore \
  -destination 'platform=iOS Simulator,name=iPhone 17' -parallel-testing-enabled NO \
  -skip-testing:IPTVSyncTests/ChannelGroupPerformanceTests \
  -skip-testing:IPTVSyncTests/CatalogGenerationIndexMeasurementTests
```

Am schnellsten probierst du die App im Simulator aus: Das Startargument `-LuminaTestData demo` legt in Debug-Builds eine frei nutzbare Demo-Playlist an und lässt iCloud aus.

Für eigene Geräte brauchst du eine Mitgliedschaft im Apple Developer Program und eigene Kennungen. Die Kennungen in diesem Repository (`de.lokalwerk.iptv` und Ableitungen, Entwicklerteam, iCloud-Container, App-Gruppe) gehören zur veröffentlichten App und funktionieren nur mit dem Team des Herausgebers. Das Schema `IPTVCore-Hosted` (Tests innerhalb der App) braucht ebenfalls eine gültige Signierung.

**Was einer selbst gebauten App fehlt:** Poster, Beschreibungen und Trend-Reihen von TMDB. Den Zugang dazu gibt ein Dienst des Herausgebers nur an die unveränderte App aus dem App Store. Selbst gebaute Apps zeigen die Daten, die deine Quelle liefert.

## Mitwirken

Dieses Repository ist ein Schaufenster: Fehlerberichte und Vorschläge sind als Issue willkommen, Pull Requests werden nicht angenommen. Details in [CONTRIBUTING.md](CONTRIBUTING.md), Sicherheitslücken nach [SECURITY.md](SECURITY.md).

## Lizenz

Alle Dateien stehen unter der [GNU General Public License](LICENSE), Version 3 oder später. Die Lizenz gibt keine Markenrechte an Name und App-Icon „LuminaTV“; diese Zusatzbedingung nach §7(e) steht in [NOTICE](NOTICE) und gilt für jede Datei dieses Repositorys. Wer eine veränderte Fassung weitergibt, ersetzt daher Name und App-Icon durch eigene.

---

# LuminaTV (English)

LuminaTV is a native IPTV player for iPhone, iPad and Apple TV. The app is [available on the App Store](https://apps.apple.com/app/id6791659238); this repository contains its source code from version 2.0 on.

**LuminaTV is a player only.** It does not supply channels, movies or series and does not arrange access to any. You set up your own sources and are responsible for being allowed to use them.

**Features:** M3U playlists and Xtream accounts; live TV with a program guide, movies and series with playback progress; favorites, hidden categories and parental controls with a PIN; downloads on iPhone and iPad; sync through your own private iCloud, with credentials kept in the keychain. There is no user account, no tracking and no analytics.

**Technology:** Swift 6 with strict concurrency checking, SwiftUI and SwiftData, iOS, iPadOS and tvOS 26 or later. `Packages/IPTVCore` is a local Swift package with the domain logic in 17 modules; the folders in `Apple` hold the user interface. Third-party code: VLCKit (LGPL 2.1), resolved through Swift Package Manager. “IPTVPlayer” is the internal project name. Code comments and the architecture and design documents are written in German; short references such as “B-” or “PR” with a number, “ADR”, “Plan” and “Handoff” point to documents of the private working repository that are not published.

**Building:** requires a Mac with Apple silicon and Xcode 27.2 or later. The commands in the German section above build both apps for the simulator without signing and run the domain logic tests. The quickest way to try the app is the simulator with the launch argument `-LuminaTestData demo`, which sets up a freely usable demo playlist in Debug builds and leaves iCloud off. Your own devices need an Apple Developer Program membership and your own identifiers; the ones in this repository belong to the published app and only work with the publisher's team.

**What a self-built app lacks:** posters, descriptions and trending rows from TMDB. A service run by the publisher grants access to them only to the unmodified App Store app. Self-built apps show the data your source provides.

**Contributing:** issues with bug reports and suggestions are welcome; pull requests are not accepted. See [CONTRIBUTING.md](CONTRIBUTING.md) and, for vulnerabilities, [SECURITY.md](SECURITY.md).

**License:** all files are licensed under the [GNU General Public License](LICENSE), version 3 or later. The license grants no trademark rights to the name and app icon “LuminaTV”; this additional term under section 7(e) is stated in [NOTICE](NOTICE) and applies to every file in this repository. If you distribute a modified version, replace the name and app icon with your own.
