# Design

Überblick über „Leinwand“, die Designsprache von LuminaTV ab Version 2.0. Die Werte stehen im Modul `IPTVDesignSystem`.

## Leitlinien

- **Bild zuerst.** Plakate und Szenenbilder tragen die Ansicht; sie bekommen weder Rahmen noch Schatten.
- **Dunkel als Vorgabe**, hell und „System“ sind wählbar. Beide Fassungen nutzen warme, neutrale Flächen.
- **Amber hat eine Aufgabe:** Aktion, Fortschritt, aktiver Tab und Fokus. Als Schmuck kommt es nicht vor. In Einstellungen und Dialogen sind Knöpfe und Auswahl neutral.
- **Glas nur für Systemflächen** wie Leisten und die Steuerung im Player, nie auf Karten oder Zeilen.
- **Zurückhaltende Bewegung**, die „Bewegung reduzieren“ beachtet.

## Farben

| Rolle | Dunkel | Hell |
|-------|--------|------|
| Boden | `#15120F` | `#F6F4F0` |
| Erhöhte Fläche | `#2A2520` | `#FFFDF9` |
| Platzhalter, gedrückt | `#3A332B` | `#ECE8E2` |
| Primärknopf und seine Schrift | `#FFB54D` / `#1A140C` | `#FFB54D` / `#1A140C` |
| Akzent für Text und Fortschritt | `#FFB54D` | `#A04E00` |
| Fehler | `#FF453A` | `#B81C17` |

Ansichten verwenden nur die Rollen aus `DesignTokens`, keine freien Farbwerte. Tests prüfen die Kontraste.

## Raster

- Grundeinheit 4 pt; erlaubt sind 4 · 8 · 12 · 16 · 20 · 24 · 32 · 40 · 48 · 64 · 80 · 96.
- Die Breite des Fensters entscheidet über Ränder, Abstände und Spaltenzahl, nicht der Gerätetyp.
- Vier Kartenformen: Plakat 2:3, Querkarte 16:9, Logofeld 3:2, Kreis 1:1.
- Reihen zeigen ganze Karten und eine halbe, damit sichtbar bleibt, dass es weitergeht.

Bewusste Abweichungen tragen im Code die Marke `raster-ausnahme` mit einem Grund.

## Plattformen

- **iPhone** im Hochformat, der Player auch quer. **iPad** frei drehbar.
- **Apple TV** hat eigene Maße und Schriftgrößen. Der Fokus ist immer ein Ring; Karten werden nicht größer.
- Der Player ist auf allen Geräten schwarz.

## Barrierefreiheit

- Schrift auf iPhone und iPad folgt der eingestellten Textgröße.
- Eine Karte ist für VoiceOver ein Element mit Titel, Zusatzangaben und Fortschritt.
- Zustände werden nie nur über Farbe gezeigt: LIVE trägt Punkt und Wort, Fehler tragen ein Symbol und Text.
