import SwiftUI
import IPTVDesignSystem

#if !os(tvOS)
/// **Der Fassungsknopf** (B-908, Nutzerentscheid 2026-12-01; Platz B-972, 2026-12-19): ein runder Symbol-Knopf ohne Schrift
/// in der Werkzeugleiste, **ganz links** vor Download und Stern, auf Film- und Serienseite (iPhone und iPad). Größe und
/// Glas-Stil kommen vom System wie beim Stern (Leiste, 44 pt); „Abspielen“ steht allein in der Knopfreihe.
///
/// Ein Tipp öffnet das Systemmenü: Haken an der gezeigten Fassung, zwei Zeilen je Eintrag (Kurzform und Kategorie).
/// VoiceOver: Beschriftung „Fassung“, Wert die Kurzform der gezeigten Fassung, Hinweis wie zuvor.
///
/// **Jeder Eintrag erfasst Besuch, Deck-Lauf und Stempel seiner Entstehung** (`DetailVersionToken`): Der Tipp
/// meldet sie mit, und die Seite löst ihn erst gegen den Stand von jetzt auf (`DetailVersionChoice.resolve`).
struct DetailVersionMenu: View {
    let version: DetailVersionPresentation
    let onSelect: (DetailVersionChoice) -> Void

    var body: some View {
        let token = version.token
        let selected = version.options.first(where: \.isSelected)?.id ?? ""
        Menu {
            Section {
                Picker(selection: Binding(
                    get: { selected },
                    set: { onSelect(DetailVersionChoice(streamID: $0, token: token)) }
                )) {
                    // Zwei Zeilen je Eintrag in EINEM Text: Zwei Texte je Zeile würden im Systemmenü zu
                    // zwei getrennten Einträgen.
                    ForEach(version.options) { option in
                        Text(verbatim: option.subtitle.map { "\(option.title)\n\($0)" } ?? option.title)
                    }
                } label: {
                    Text("Fassung")
                }
                .pickerStyle(.inline)
            } header: {
                Text(verbatim: String(format: String(localized: "Fassung: %@"), version.activeTitle))
            }
        } label: {
            // Wie der Favoriten-Stern: ungefärbt. Ein `Menu` in der Leiste übernimmt sonst den Akzent (Amber),
            // deshalb setzt `.tint(.primary)` unten die Farbe des Sterns (Sichtprüfung 2026-12-01).
            Image(systemName: "square.stack").foregroundStyle(.primary)
        }
        .tint(.primary)
        .accessibilityLabel(Text("Fassung"))
        .accessibilityValue(Text(verbatim: version.activeTitle))
        .accessibilityHint(Text("Wählt eine andere Fassung dieses Titels"))
        .designMeasured("detail.version")
    }
}

/// Der Fassungsknopf als Inhalt der Werkzeugleiste, vor allen anderen Knöpfen: Erscheint er später, verschiebt er keinen. Ohne Wahl (`nil`: eine Fassung, Tor zu,
/// Apple TV) steht hier nichts — kein leerer Platz. Hoch priorisiert: Er ist der Rückweg, auch aus Fehlerzuständen.
struct DetailVersionToolbarItem: ToolbarContent {
    let version: DetailVersionPresentation?
    let onSelect: (DetailVersionChoice) -> Void

    @ToolbarContentBuilder
    var body: some ToolbarContent {
        if let version {
            // Fester Abstand danach: ein eigener runder Knopf statt einer gemeinsamen Glas-Kapsel mit seinem Nachbarn
            // (Nutzerentscheid „rundes Icon“, Sichtprüfung 2026-12-01).
            ToolbarItem(placement: .primaryAction) {
                DetailVersionMenu(version: version, onSelect: onSelect)
            }
            .duoVisibilityPriority(.high)
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
    }
}
#endif
