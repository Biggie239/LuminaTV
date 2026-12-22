import SwiftUI
import IPTVDesignSystem
import IPTVModels
import IPTVSync

/// Anzeige-Eingabe für `TVCategoryCardGrid` (B-533 ②, Task 1) — schlankes, typneutrales Struct.
/// Weder `CatalogGroupRow` (Filme/Serien, `CatalogCategoryStyle.swift`) noch das künftige
/// `LiveGroupRow`-Pendant (Task 2, LiveTV) müssen dieser Karte als konkreter Typ bekannt sein;
/// beide Aufrufer bauen stattdessen dieses Struct. `id` übernimmt denselben stabilen Schlüssel wie
/// die jeweilige Ursprungszeile (`"<sourceID>|<groupTitle>"`), damit die Aufrufer-Closures
/// (`onSelect`/`onHide`) anhand der ID auf die konkrete Zeile zurückschließen können, ohne dass
/// diese Datei deren Typ kennen muss.
struct TVCategoryCardModel: Identifiable, Hashable {
    let id: String
    let title: String
    let count: Int
    let isFavorites: Bool
    /// B-834: die Kategorie trägt einen Stern. Bewusst getrennt von `isFavorites` (die
    /// „Favoriten"-Pseudo-Karte): Diese Karte bleibt eine normale, ausblendbare Kategorie.
    let isFavoriteGroup: Bool
    /// B-876: gesperrt, aber die Sitzung ist offen — Schloss-Symbol und „gesperrt" für VoiceOver.
    let isLocked: Bool
    /// B-876 PR 8: Unter diesem Schlüssel bietet das Kontextmenü „Kategorie sperren/entsperren" an
    /// (nur in offener Sitzung). `nil` für die Favoriten-Karte.
    /// Seit B-906 PR C mit der Erkennung aus der Gruppenabfrage (`GroupLockSubject`).
    let lockSubject: GroupLockSubject?

    init(
        id: String, title: String, count: Int, isFavorites: Bool = false, isFavoriteGroup: Bool = false,
        isLocked: Bool = false, lockSubject: GroupLockSubject? = nil
    ) {
        self.lockSubject = lockSubject
        self.id = id
        self.title = title
        self.count = count
        self.isFavorites = isFavorites
        self.isFavoriteGroup = isFavoriteGroup
        self.isLocked = isLocked
    }
}

/// Liest den tatsächlichen tvOS-Fokus aus der Button-Umgebung. Der übergeordnete Aufbau darf den
/// nächsten Layoutschritt erst starten, nachdem eine Karte wirklich den Fokus erhalten hat.
private struct TVCategoryFocusChangeReporter: ViewModifier {
    @Environment(\.isFocused) private var isFocused
    let id: String
    let onChange: (String, Bool) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: isFocused) { _, newValue in
            onChange(id, newValue)
        }
    }
}

/// Generisches 2-Spalten-Karten-Grid für die tvOS-Kategorien-Übersichten (Handoff 7b/8e/8c)
/// — löst NUR auf tvOS die bisherige
/// 1-Spalten-Endlosliste (`CatalogCategoryList`/`CatalogCategoryRow`) ab; iOS/iPadOS bleiben
/// unverändert bei dieser Liste (`CatalogGridScreen.swift`, `#if os(tvOS)`-Verzweigung).
///
/// Task 1 (Filme/Serien, `CatalogGridScreen+TVLayout.swift`) verdrahtet dieses Grid aus
/// `CatalogGroupRow`; Task 2 (LiveTV) liefert exakt denselben `TVCategoryCardModel`-Typ aus
/// `LiveGroupRow` — die Karte selbst bleibt für beide Aufrufer identisch (kein Typ-Bezug zu einer
/// der beiden Ursprungszeilen).
///
/// Produktentscheide: #3 „Anpinnen"
/// ist seit B-834 durch „Als Favorit markieren" abgelöst — das Kontextmenü bietet den
/// Favoriten-Eintrag ZUERST (nicht destruktiv) und danach „Kategorie ausblenden" (destruktiv, so
/// bleibt „nie vorfokussiert" gewahrt — Muster `CatalogGridScreen.hideGroupButton`, seit B-426).
/// #2 Jugendschutz-Sperre entfällt ebenfalls: Erwachsenen-Gruppen laufen wie bisher
/// ausschließlich über das Ausblenden.
struct TVCategoryCardGrid: View {
    let rows: [TVCategoryCardModel]
    let favoritesEntry: TVCategoryCardModel?
    let onSelect: (TVCategoryCardModel) -> Void
    let onHide: (TVCategoryCardModel) -> Void
    /// B-834: Favorit setzen/entfernen; LiveTV und die Favoriten-Karte brauchen es nicht.
    var onToggleFavorite: (TVCategoryCardModel) -> Void = { _ in }
    var focusedCardID: FocusState<String?>.Binding?
    var onCardFocusChanged: ((String, Bool) -> Void)?
    /// Die Karte wurde so lange gedrückt, dass das Kontextmenü erscheint.
    var onCardLongPress: (() -> Void)?
    /// B-876: Letzte Karte der Liste — „Gesperrte Inhalte anzeigen" bzw. „Wieder sperren". Neutral:
    /// weder Namen noch Zahlen des Verborgenen. Hat dieselbe Kennung in beiden Zuständen, damit der
    /// Fokus nach der PIN auf derselben Karte bleibt.
    var footer: ParentalListFooter?
    /// Die Aktion der letzten Karte. Der Aufrufer hält die PIN-Eingabe **weit oben** (am Bildschirm),
    /// nicht an der Karte: Eine Vollbild-Ebene an einer Karte im Raster gab den Fokus an die
    /// Standard-Fokus-Regel des Rasters zurück, und die Fernbedienung erreichte das Ziffernfeld nicht.
    var onFooterAction: ((ParentalListFooter) -> Void)?

    @Environment(\.colorScheme) private var colorScheme

    /// B-898 R7e: Maße aus der Skala. Radius 16 (`Radius.tv.card`), Abstände 40 waagerecht und senkrecht
    /// (`GridMetrics.columnGap`), Mindesthöhe der Zeile aus `ControlMetrics` (96 = 1,5 × Fokusziel 64).
    private static let cardHeight: CGFloat = Spacing.s96
    private static let cornerRadius: CGFloat = Radius.tv.card
    private static let columnGap: CGFloat = GridMetrics(windowWidth: 1_920, isTV: true).columnGap
    private static let rowGap: CGFloat = GridMetrics(windowWidth: 1_920, isTV: true).columnGap

    private var columns: [GridItem] {
        [GridItem(.flexible(), spacing: Self.columnGap), GridItem(.flexible())]
    }

    var body: some View {
        LazyVGrid(columns: columns, spacing: Self.rowGap) {
            if let favoritesEntry {
                card(for: favoritesEntry)
            }
            ForEach(rows) { row in
                card(for: row)
            }
            if let footer {
                ParentalFooterCard(footer: footer, focusedCardID: focusedCardID) { onFooterAction?(footer) }
            }
        }
        // B-566 (Apple-TV-Geräteabnahme 2026-07-23): Bei GENAU EINER sichtbaren Kategorie war die
        // Karte mit der Siri Remote nicht erreichbar. Ursache ist die geometrische Suche der
        // tvOS-Fokus-Engine: Die Kopfzeilen-Aktionen (Sprach-Chips, „★ Favoriten", „Ausgeblendete
        // Kategorien verwalten") liegen RECHTS, eine einzelne Karte belegt im Zweispalten-Raster
        // aber nur die LINKE Spalte — unterhalb der rechten Kopfzeilen-Elemente lag damit kein
        // Fokusziel, und der Fokus blieb oben hängen. Ab zwei Karten füllt die zweite die rechte
        // Spalte, deshalb trat der Fehler nur im Ein-Karten-Fall auf.
        //
        // `.focusSection()` macht das Raster zu EINER Fokus-Einheit: Die Engine wechselt beim
        // Abwärts-Navigieren in die Sektion und wählt dort das nächstgelegene Ziel, auch ohne
        // direkte geometrische Überdeckung.
        //
        // GENAU EINE Ebene — B-530-Lehre aus der früheren Live-Zeitschiene: eine zusätzliche
        // `.focusSection()` je Karte INNERHALB dieser Sektion erzeugte auf tvOS einen
        // AttributeGraph-Zyklus mit `DynamicContainer`-Fatal-Error. Die Karten bleiben deshalb
        // normale Buttons.
        //
        // NUR bei genau einer Karte: Auf dem Apple TV (4K 2. Gen., tvOS 27.2) lag der Hauptthread
        // beim Scrollen durch „Alle" (~800 Live-Kategorien) im Zeitprofil zu ~70 % in der
        // Verdeckungsberechnung der Fokus-Suche (`_UIFocusRegionEvaluator`), mit Sprachfilter
        // unter 1 % — sichtbares Stottern. Ohne die Sektion scrollte dieselbe Liste am Gerät
        // flüssig; der tvOS-27.0-Simulator zeigte den Effekt nicht. Ab zwei Karten füllt die
        // zweite die rechte Spalte, die Sektion wird dort nicht gebraucht (B-566 oben).
        .singleCardFocusSection(rows.count + (favoritesEntry == nil ? 0 : 1) + (footer == nil ? 0 : 1) == 1)
    }

    @ViewBuilder
    private func card(for model: TVCategoryCardModel) -> some View {
        Button {
            onSelect(model)
        } label: {
            if let onCardFocusChanged {
                cardLabel(for: model)
                    .modifier(TVCategoryFocusChangeReporter(id: model.id, onChange: onCardFocusChanged))
            } else {
                cardLabel(for: model)
            }
        }
        // Der Fokus gehört zur gesamten Karte, nicht nur zu Chevron oder Zähler.
        .buttonStyle(.iptvTvFocus)
        .optionalCardFocus(focusedCardID, equals: model.id)
        // Nur der Katalog meldet den langen Druck (LiveTV ohne Rückmeldung bleibt unberührt).
        // Ohne Rückmeldung `.subviews`, NICHT `.none`: `.none` schaltet auch alle Gesten
        // darunter ab — also den Klick der Karte selbst; LiveTV-Kategorien ließen sich so
        // nicht mehr öffnen.
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.35).onEnded { _ in onCardLongPress?() },
            including: onCardLongPress == nil ? .subviews : .all
        )
        .accessibilityLabel(accessibilityLabel(for: model))
        .contextMenu {
            // Favoriten-Karte hat weder „Favorit" noch „Ausblenden" — sie ist kein Ziel (kein
            // `HiddenGroup`/`FavoriteGroup`-Eintrag existiert dafür), Muster
            // `CatalogGridScreen.favoritesRowLabel` (dort trägt die Zeile ebenfalls keinen
            // `.contextMenu`).
            if !model.isFavorites {
                Button {
                    onToggleFavorite(model)
                } label: {
                    Label(
                        model.isFavoriteGroup ? LocalizedStringKey("Favorit entfernen") : LocalizedStringKey("Als Favorit markieren"),
                        systemImage: model.isFavoriteGroup ? "star.slash" : "star"
                    )
                }
                if let lockSubject = model.lockSubject {
                    ParentalGroupLockMenuItem(subject: lockSubject)
                }
                Button(role: .destructive) {
                    onHide(model)
                } label: {
                    Label("Kategorie ausblenden", systemImage: "eye.slash")
                }
            }
        }
    }

    private func cardLabel(for model: TVCategoryCardModel) -> some View {
        HStack(spacing: Spacing.s16) {
            if model.isLocked {
                Image(systemName: "lock.fill")
                    .font(TextRole.lineTitle.font(isTV: true))
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            } else if model.isFavorites || model.isFavoriteGroup {
                Image(systemName: "star.fill")
                    .font(TextRole.lineTitle.font(isTV: true))
                    .foregroundStyle(DesignTokens.actionFill)
            }
            Text(model.title)
                .font(TextRole.lineTitle.font(isTV: true))
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .lineLimit(1)
            Spacer(minLength: Spacing.s16)
            countPill(for: model)
            // Eigener Chevron in der Zeilenschrift der 10-Fuß-Karte (der iPhone/iPad-Pfeil ist
            // `.footnote`-groß und hier zu klein).
            Image(systemName: "chevron.right")
                .font(TextRole.meta.font(isTV: true).weight(.semibold))
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        }
        .padding(.horizontal, Spacing.s24)
        .frame(height: Self.cardHeight)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                .fill(DesignTokens.elevatedBackground(for: colorScheme))
        )
        .contentShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
    }

    private func countPill(for model: TVCategoryCardModel) -> some View {
        Text(model.count.formatted())
            .font(TextRole.meta.font(isTV: true).weight(.semibold))
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .padding(.horizontal, Spacing.s16)
            .padding(.vertical, Spacing.s8)
            .background(Capsule().fill(DesignTokens.chipFill(for: colorScheme)))
    }

    /// VoiceOver „<Name>, <n> Einträge" (Brief-Vorgabe); Favoriten-Karte spricht denselben
    /// Text-Rhythmus mit ihrem eigenen Titel statt eines stummen Stern-Icons.
    private func accessibilityLabel(for model: TVCategoryCardModel) -> Text {
        if model.isLocked {
            return Text("\(String(model.title)), \(String(CountedText.entries(model.count))), gesperrt")
        }
        if model.isFavoriteGroup {
            return Text("\(String(model.title)), \(String(CountedText.entries(model.count))), Favorit")
        }
        return Text("\(String(model.title)), \(String(CountedText.entries(model.count)))")
    }
}

/// Die letzte Karte der Kategorieliste (B-876): neutral, ohne Zähler und Pfeil. Bernstein-Ring als
/// einziges Fokuszeichen (`.iptvTvFocus`), wie jede andere Karte dieser Liste.
private struct ParentalFooterCard: View {
    let footer: ParentalListFooter
    let focusedCardID: FocusState<String?>.Binding?
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button {
            action()
        } label: {
            HStack(spacing: Spacing.s16) {
                Image(systemName: footer.systemImage)
                    .font(TextRole.lineTitle.font(isTV: true))
                    .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                Text(footer.title)
                    .font(TextRole.lineTitle.font(isTV: true))
                    .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                    .lineLimit(1)
                Spacer(minLength: Spacing.s16)
            }
            .padding(.horizontal, Spacing.s24)
            .frame(height: Spacing.s96)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: Radius.tv.card, style: .continuous)
                    .fill(DesignTokens.elevatedBackground(for: colorScheme))
            )
            .contentShape(RoundedRectangle(cornerRadius: Radius.tv.card, style: .continuous))
        }
        .buttonStyle(.iptvTvFocus)
        .optionalCardFocus(focusedCardID, equals: ParentalListFooter.stableID)
        .accessibilityHint(footer.accessibilityHint)
    }
}

extension View {
    /// Fokus-Sektion nur im Ein-Karten-Fall (B-566); Begründung am Aufrufer.
    @ViewBuilder
    fileprivate func singleCardFocusSection(_ isSingleCard: Bool) -> some View {
        if isSingleCard {
            focusSection()
        } else {
            self
        }
    }

    /// LiveTV reicht keine Bindung; der Katalog braucht sie für den Rückweg zur Bühne.
    @ViewBuilder
    fileprivate func optionalCardFocus(
        _ binding: FocusState<String?>.Binding?,
        equals value: String
    ) -> some View {
        if let binding {
            id(value).focused(binding, equals: value)
        } else {
            self
        }
    }
}
