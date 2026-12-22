import IPTVDesignSystem
import SwiftUI

/// **Der Fassungsknopf auf dem Apple TV** (B-908 P4d-2, Nutzerentscheide TV1 und TV2): ein rundes Symbol (`square.stack`)
/// in der Knopfreihe der Bühne, **ganz rechts neben dem Stern** (B-972), im Sekundärstil der Leinwand-Sprache wie dieser
/// (Fokusring statt Vergrößern). Er steht nur mit Darstellung der Seite (fachliches `if` beim Aufrufer — nie `.disabled`).
///
/// Ein Druck öffnet das Systemmenü (erster Versuch, Plan §27.3): Haken an der gezeigten Fassung, zwei Zeilen je Eintrag
/// (Kurzform und Kategorie) in EINEM Text. VoiceOver: Beschriftung „Fassung“, Wert die Kurzform, Hinweis wie auf iPhone und iPad.
/// Eingabe und Rückruf sind dieselben wie bei `DetailVersionMenu`; **jeder Eintrag erfasst Besuch, Deck-Lauf und Stempel seiner
/// Entstehung** (`DetailVersionToken`), die Seite löst den Tipp erst gegen den Stand von jetzt auf (`DetailVersionChoice.resolve`).
///
/// `showsTitle` ist für die Zustände ohne Bühne (Fehler- und Leerseite der Serie, TV6): Dort steht der Knopf unter dem
/// vorhandenen Knopf mit Beschriftung „Fassung wählen“ statt als rundes Symbol.
struct TVVersionButton: View {
    let version: DetailVersionPresentation
    let onSelect: (DetailVersionChoice) -> Void
    var showsTitle = false

    var body: some View {
        let token = version.token
        let selected = version.options.first(where: \.isSelected)?.id ?? ""
        Menu {
            Section {
                Picker(selection: Binding(
                    get: { selected },
                    set: { onSelect(DetailVersionChoice(streamID: $0, token: token)) }
                )) {
                    // Zwei Zeilen je Eintrag in EINEM Text: Zwei Texte je Zeile würden im Systemmenü zu zwei Einträgen.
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
            if showsTitle {
                Label("Fassung wählen", systemImage: "square.stack")
            } else {
                Image(systemName: "square.stack")
            }
        }
        .buttonStyle(.leinwandSecondary(controls: .tv))
        .accessibilityLabel(showsTitle ? Text("Fassung wählen") : Text("Fassung"))
        .accessibilityValue(Text(verbatim: version.activeTitle))
        .accessibilityHint(Text("Wählt eine andere Fassung dieses Titels"))
    }
}
