# Architektur

Überblick über den Aufbau von LuminaTV für Leser des Quelltexts. Einzelheiten stehen als Kommentare an den jeweiligen Stellen im Code.

## Grundsätze

| Grundsatz | Umsetzung |
|-----------|-----------|
| Nur Abspieler | Die App bringt keine Inhalte mit; alles stammt aus den Quellen des Nutzers. |
| Fachlogik getrennt von der Oberfläche | Logik liegt in `Packages/IPTVCore`, Ansichten liegen in `Apple`. |
| Geheimnisse nie im Datenmodell | Modelle speichern nur einen Verweis (`credentialRef`); Zugangsdaten liegen im Schlüsselbund. |
| Wenig Abgleich | Nur Nutzerdaten gehen über die private iCloud. Kataloge, Programmdaten und Metadaten bleiben auf dem Gerät. |
| Große Datenmengen | Kataloge und Programmdaten werden über Indizes, mit Obergrenzen und seitenweise gelesen. |

## Ordner

```text
Packages/IPTVCore/              Fachlogik als Swift Package
Packages/IPTVCorePackageTests/  eigenes Projekt für die Tests der Fachlogik, ohne App und ohne VLCKit
Apple/Shared/                   gemeinsame Ansichten und Abläufe
Apple/iOS/                      iPhone und iPad
Apple/tvOS/                     Apple TV
Apple/TopShelf/                 Erweiterung für die oberste Reihe des Apple-TV-Startbildschirms
Apple/HostedTests/              Tests, die innerhalb der App laufen
```

`IPTVPlayer.xcodeproj` ist eingecheckt; `project.yml` beschreibt dasselbe Projekt für XcodeGen.

## Module in `IPTVCore`

| Modul | Aufgabe |
|-------|---------|
| `IPTVModels` | Wertetypen und SwiftData-Modelle |
| `IPTVParsing` | Lesen von M3U und XMLTV, ohne Netzwerk |
| `IPTVProviders` | Xtream-Schnittstelle und HTTP-Transport |
| `IPTVEPG` | Programmdaten: Jetzt/Danach, Zuordnung zu Sendern, Zeitrechnung |
| `IPTVSync` | Speicher, iCloud-Abgleich, Import, Schlüsselbund, Zurücksetzen der App |
| `IPTVPlayback` | Schnittstelle der Wiedergabe, Wahl der Engine, AVKit-Engine |
| `IPTVPlayerSession` | Ablauf einer Wiedergabe: Laden, Fortschritt, nächste Folge, Umschalten |
| `IPTVDownloads` | Downloads für die Wiedergabe ohne Netz |
| `IPTVMetadata` | Metadaten der Quelle, Anreicherung und ihr lokaler Zwischenspeicher |
| `IPTVKeyVending` | Bezug des Metadaten-Schlüssels, abgesichert über App Attest |
| `IPTVDesignSystem` | Farben, Maße, Schriftrollen und Bausteine der Oberfläche |
| `IPTVPresentation` | reine Darstellungsregeln, etwa für eine Senderzeile |
| `IPTVPairing` | Übertragen einer Quelle vom iPhone auf das Apple TV per QR-Code |
| `IPTVPresence`, `IPTVPresenceCloud`, `IPTVPresenceLocal` | Abstimmung eigener Geräte, wenn ein Zugang nur eine Verbindung erlaubt |
| `IPTVTopShelf` | Datenformat und Sprungziele für die oberste Reihe des Apple TV |

## Daten und Abgleich

Es gibt zwei SwiftData-Speicher. Der abgeglichene enthält Quellen, Favoriten, Fortschritt und ausgeblendete Kategorien und nutzt die private CloudKit-Datenbank des Nutzers. Der lokale enthält Kataloge, Programmdaten, Metadaten und den Stand der Downloads. Das abgeglichene Schema wächst nur: CloudKit erlaubt keine eindeutigen Felder und kein Entfernen bestehender.

Ein Import schreibt den neuen Katalog neben den alten und schaltet erst um, wenn er vollständig ist. Bricht er ab, bleibt der bisherige Bestand sichtbar. Zu jeder Zeit ist genau eine Quelle aktiv.

Auf dem Apple TV synchronisiert der Schlüsselbund nicht über iCloud. Zugangsdaten werden dort eingegeben oder vom iPhone übertragen und bleiben auf dem Gerät. PIN und Sperrliste des Jugendschutzes bleiben auf allen Geräten lokal.

## Wiedergabe

Ab Werk spielt VLCKit alle Formate. Auf Wunsch übernimmt AVKit die Formate, die das System selbst beherrscht. Beide Engines stehen hinter derselben Schnittstelle (`PlaybackEngine`), die Wahl trifft `EngineRouter`. Viele Zugänge erlauben nur eine gleichzeitige Verbindung; Wiedergabe, Downloads und Abrufe stimmen sich deshalb ab.

## Metadaten

Die App zeigt zuerst, was die Quelle liefert, und ergänzt Bilder und Texte von TMDB. Den Schlüssel dafür gibt ein Dienst des Herausgebers nur an Apps, die Apple über App Attest als unverändert bestätigt. Ohne Schlüssel funktioniert die App mit den Daten der Quelle. Zusätzliche Wertungen von MDBList nutzen einen Schlüssel, den der Nutzer selbst einträgt; Zeitmarken für das Überspringen von Vorspännen kommen von IntroDB.
