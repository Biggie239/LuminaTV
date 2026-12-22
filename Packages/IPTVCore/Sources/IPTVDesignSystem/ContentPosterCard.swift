import SwiftUI

/// DES-0012: Meta-Zeile unter dem Plakat. Verbindet nur die tatsächlich gefüllten Teile, damit
/// kein hängender Trenner („Filme ·") entsteht.
public enum PosterMetaLine {
    /// `nil`, wenn kein Teil Text trägt — dann entfällt die Zeile.
    public static func text(parts: [String?]) -> String? {
        let filled = parts.compactMap { part -> String? in
            guard let trimmed = part?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty else { return nil }
            return trimmed
        }
        return filled.isEmpty ? nil : filled.joined(separator: " · ")
    }
}

/// Fortschrittsbalken am unteren Bildrand einer Karte: 4 pt (Apple TV 8 pt), Amber flach auf einer
/// Spur in Fläche 2 (B-898 R2, Plan 4.1/5.1). Amber ist hier erlaubt: Fortschritt ist eine der
/// fünf Amber-Rollen. Der Fortschritt steht zusätzlich als Restzeit im Text (Zustand nie nur
/// Farbe); der Balken selbst ist für VoiceOver stumm.
public struct CardProgressBar: View {
    public let progress: Double

    public init(progress: Double) {
        self.progress = progress
    }

    public var body: some View {
        let value = progress.isFinite ? min(max(progress, 0), 1) : 0
        let bar = Rectangle()
            .fill(DesignTokens.surface2(for: .dark))
            .frame(height: CardMetrics.progressHeight)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(DesignTokens.actionFill)
                    .scaleEffect(x: value, anchor: .leading)
            }
        #if os(tvOS)
        // B-576: Auf dem Apple TV liegt der Fokusring AUF dem Kartenrand. Der Balken läuft deshalb
        // nicht bis in die runden Ecken, sondern ist seitlich um die Rundung und unten um die
        // Ringbreite eingerückt — konstant, damit nichts beim Fokussieren springt.
        bar
            .clipShape(Capsule())
            .padding(.horizontal, CardMetrics.radius)
            .padding(.bottom, TVFocusMetrics.borderWidth)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
        #else
        bar
            .accessibilityHidden(true)
            .allowsHitTesting(false)
        #endif
    }
}

/// Plakatkarte (2:3, Radius „Karte“, kein Rahmen, kein Schatten) mit Kartentext in **reservierter
/// Höhe** (B-898 R2, Plan 4.3/6.3). Die Breite kommt vom Aufrufer aus `GridMetrics` (einmal je
/// Fensterbreite gerechnet, nicht je Zelle); die Höhe folgt aus dem Verhältnis.
///
/// Zellen-Regel (Plan 9): kein Glas, keine Unschärfe, kein Schatten, kein `GeometryReader` und kein
/// `ViewThatFits` je Zelle — Abzeichen sind deckende Flächen (`PosterBadge`), der Platzhalter ist
/// eine flache Fläche 2.
public struct ContentPosterCard: View {
    public let item: CatalogItem
    public let width: CGFloat
    public let height: CGFloat
    public let showMeta: Bool
    public let isLive: Bool
    /// B-602: „NEU"-Marke oben links — nur bei ehrlichem Provider-Datum innerhalb des
    /// 14-Tage-Fensters (`HeroNewBadgeDecision`). Die Entscheidung fällt an der Aufrufstelle aus
    /// dem ohnehin geladenen Kanal/Snapshot; die Karte bekommt nur das Ergebnis.
    public let showsNewBadge: Bool
    /// B-833: Favoriten-Marke oben rechts. Der Zustand steht zusätzlich im Karten-Label, nicht nur
    /// in der Marke.
    public let isFavorite: Bool
    public let showsTitleOverlay: Bool
    /// B-783: Die Wertung als Marke **unten links** auf dem Plakat, fertig formatiert vom Aufrufer
    /// (`PosterRatingBadge`) — die Karte entscheidet nicht, was eine Wertung ist. Oben links liegt
    /// LIVE/NEU/Rang, oben rechts der Favorit; unten links stehen alle gleichzeitig.
    public var ratingText: String?
    /// B-780 PR 3: Rangziffer der Trend-Reihen, oben links. Trend-Karten tragen nie NEU und nie LIVE.
    public var rankText: String?
    /// Restzeit oder andere Unterzeile (Weiterschauen: „Noch 31 Min“) statt der Meta-Zeile. Nur
    /// sichtbar, wenn die Karte keinen Titel zeigt (`showMeta == false`) und `reservesCaptionLine`
    /// gesetzt ist.
    public var caption: String?
    /// Reserviert die Unterzeile auch ohne Titel — die Reihe soll auf einer Linie stehen, ob eine
    /// Karte eine Restzeit trägt oder nicht (Plan 4.3).
    public var reservesCaptionLine: Bool
    /// B-753: Meldet die Adresse, die kein Bild liefern konnte, an den Aufrufer zurück — der
    /// entscheidet, ob es dafür einen Ersatz gibt (Katalog-Raster: TMDB statt totem Anbieter-Cover).
    public var onPosterUnavailable: ((String, PosterFailureKind) -> Void)?
    public var onSelect: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    /// Rundung des Plakats — dieselbe Zahl trägt der tvOS-Fokus-Umriss, damit er die Ecken nicht
    /// anschneidet.
    static var artworkCornerRadius: CGFloat { CardMetrics.radius }

    public init(
        item: CatalogItem,
        width: CGFloat,
        height: CGFloat,
        showMeta: Bool = false,
        isLive: Bool = false,
        showsNewBadge: Bool = false,
        isFavorite: Bool = false,
        showsTitleOverlay: Bool = true,
        ratingText: String? = nil,
        rankText: String? = nil,
        caption: String? = nil,
        reservesCaptionLine: Bool = false,
        // **Reihenfolge ist hier nicht kosmetisch** (B-753): Der Rueckruf MUSS hinter `onSelect`
        // stehen. Swift ordnet eine abschliessende Closure dem ERSTEN passenden Parameter zu,
        // nicht dem letzten — davor gestellt schluckte er an jeder Aufrufstelle die
        // Auswahl-Closure und der Bau brach ab.
        onSelect: @escaping () -> Void = {},
        onPosterUnavailable: ((String, PosterFailureKind) -> Void)? = nil
    ) {
        self.item = item
        self.width = width
        self.height = height
        self.showMeta = showMeta
        self.isLive = isLive
        self.showsNewBadge = showsNewBadge
        self.isFavorite = isFavorite
        self.showsTitleOverlay = showsTitleOverlay
        self.ratingText = ratingText
        self.rankText = rankText
        self.caption = caption
        self.reservesCaptionLine = reservesCaptionLine
        self.onSelect = onSelect
        self.onPosterUnavailable = onPosterUnavailable
    }

    public var body: some View {
        #if os(tvOS)
        // Apple TV: Der Ring liegt um das Bild (Radius der Karte), der Text steht darunter.
        VStack(alignment: .leading, spacing: CardMetrics.cardToText) {
            Button(action: onSelect) { artwork }
                .buttonStyle(.iptvTvFocus(cornerRadius: CardMetrics.radius))
                .accessibilityLabel(accessibilityLabel)
                .accessibilityValue(accessibilityValue)
            textBlock.accessibilityHidden(true)
        }
        .frame(width: width, alignment: .leading)
        #else
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: CardMetrics.cardToText) {
                artwork
                textBlock
            }
            .frame(width: width, alignment: .leading)
            // B-814: Trefferfläche = sichtbare Karte. `.fill`-Poster können optisch geclippt sein
            // und trotzdem Nachbarn „stehlen" (Gerätebefund: Plakat von *Chicago P.D* öffnete
            // *New Mexico*, Titelzeile darunter blieb korrekt).
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        #endif
    }

    // MARK: - Kartentext

    private enum TextStyle {
        case none
        case captionOnly
        case titleAndMeta
    }

    private var textStyle: TextStyle {
        if showMeta { return .titleAndMeta }
        return reservesCaptionLine ? .captionOnly : .none
    }

    @ViewBuilder
    private var textBlock: some View {
        switch textStyle {
        case .none:
            EmptyView()
        case .captionOnly:
            PosterCardText(text: caption, style: .meta, width: width)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        case .titleAndMeta:
            VStack(alignment: .leading, spacing: CardMetrics.textLines) {
                PosterCardText(
                    text: isLive ? (item.channelName ?? item.title) : item.title,
                    style: .title, width: width
                )
                PosterCardText(text: metaText, style: .meta, width: width)
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        }
    }

    private var metaText: String? {
        PosterMetaLine.text(
            parts: isLive ? [String(localized: "Jetzt"), item.airTime] : [item.genre, item.year]
        )
    }

    /// Die Marken sind selbst `accessibilityHidden` — sie gehören in das EINE Label der Karte,
    /// sonst läse VoiceOver sie als eigenes Element vor dem Titel.
    private var accessibilityLabel: Text {
        // Aus Teilen zusammengesetzt statt aus verketteten `Text`-Werten: Die Verkettung ist seit
        // iOS 26 abgekündigt. „Rang %@" steht VOR dem Titel („Rang 3, Titel, …"). `rankText` bleibt
        // eine Zeichenkette bis in die Einsetzung (Projektregel B-598/B-593, `check-
        // localizations.sh`): Die Tabellen führen ausschließlich `%@`. Dasselbe Muster trägt die
        // tvOS-Karte (`TVFocusPosterCard.voiceOverLabel`).
        var parts: [String?] = []
        if let rankText {
            parts.append(String(localized: "Rang \(String(rankText))"))
        }
        parts.append(item.title)
        // Meta und Restzeit, soweit die Karte sie zeigt: ein Element mit allem Sichtbaren.
        if showMeta { parts.append(metaText) }
        if showMeta || reservesCaptionLine { parts.append(caption) }
        if showsNewBadge { parts.append(String(localized: "Neu")) }
        if isFavorite { parts.append(String(localized: "Favorit")) }
        if let ratingText {
            parts.append(String(localized: "Wertung \(String(ratingText)) von 10"))
        }
        return Text(verbatim: CardAccessibility.label(parts: parts))
    }

    /// Fortschritt als Wert („37 Prozent gesehen“), nicht im Label: VoiceOver trennt Name und Wert.
    private var accessibilityValue: Text {
        Text(verbatim: CardAccessibility.progressValue(item.watchProgress) ?? "")
    }

    // MARK: - Bild

    private var artwork: some View {
        ZStack(alignment: .bottomLeading) {
            artworkBackground

            // Oben links liegt entweder LIVE, NEU oder der Rang, nie mehrere: Ein Live-Sender
            // trägt kein Einstelldatum (B-602), Trend-Karten weder NEU noch LIVE. Die Reihenfolge
            // ist trotzdem festgelegt — LIVE ist die dringendere Aussage und gewinnt.
            // Marken sind rein dekorativ (das Label trägt den Zustand) und ohne Hit-Test, sonst
            // füllen die Vollflächen-Frames unsichtbare Trefferzonen über dem Plakat (B-814).
            if isLive {
                badge(.live, alignment: .topLeading)
            } else if showsNewBadge {
                badge(.new, alignment: .topLeading)
            } else if let rankText {
                badge(.rank(rankText), alignment: .topLeading)
            }

            if isFavorite {
                badge(.favorite, alignment: .topTrailing)
            }

            if let ratingText {
                badge(.rating(ratingText), alignment: .bottomLeading)
                    // Über dem Fortschrittsbalken, wenn die Karte einen trägt.
                    .padding(.bottom, item.watchProgress == nil ? 0 : CardMetrics.progressHeight)
            }

            if let progress = item.watchProgress {
                CardProgressBar(progress: progress)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: CardMetrics.radius, style: .continuous))
        // clipShape begrenzt nur das Zeichnen — Hit-Testing braucht die explizite Form (B-814).
        .contentShape(RoundedRectangle(cornerRadius: CardMetrics.radius, style: .continuous))
    }

    private func badge(_ kind: PosterBadge.Kind, alignment: Alignment) -> some View {
        PosterBadge(kind)
            .padding(CardMetrics.badgeInset)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
    }

    /// Echtes Artwork, falls `item.posterURLString` gesetzt ist — sonst (kein Cache-Treffer,
    /// Bild-Ladefehler) die flache Fläche 2. Der Titel-Overlay lebt bewusst HIER innerhalb der
    /// Bild-Phase (B-445): nur über einem TATSÄCHLICH gerenderten Poster darf er entfallen —
    /// schlägt das Laden fehl (offline, CDN-Fehler, ungültige URL), kommt der Titel zurück, sonst
    /// wären alle Start-Kacheln offline anonym.
    ///
    /// `CachedPosterImage` statt nacktem `AsyncImage` (B-455): `AsyncImage` hat keinen Bild-Cache
    /// über seine View-Lebenszeit hinaus — verwirft `LazyVGrid` eine weit weggescrollte Karte und
    /// baut sie neu, blitzt sonst bei jedem Zell-Neubau der Platzhalter auf.
    @ViewBuilder
    private var artworkBackground: some View {
        if let posterURLString = item.posterURLString, let url = URL(string: posterURLString) {
            CachedPosterImage(
                url: url, targetSize: CGSize(width: width, height: height),
                onUnavailable: onPosterUnavailable.map { report in { report(posterURLString, $0) } }
            ) { image in
                image
                    .resizable()
                    .scaledToFill()
                    .frame(width: width, height: height)
                    // Zusätzlich zu clipShape: `.clipped()` hält auch die Trefferfläche im Rahmen
                    // (B-814 — Nachbarkarten im LazyVGrid liegen später in der Z-Ordnung).
                    .clipped()
                    .overlay(alignment: .bottomLeading) {
                        if showsTitleOverArtwork { titleOverlay }
                    }
            } placeholder: {
                placeholderSurface
            }
            .id(url)
        } else {
            placeholderSurface
        }
    }

    /// Titel über einem WIRKLICH gerenderten Bild: nur, wenn er ohnehin bleiben soll — außerhalb
    /// des Start-Tabs (`showsTitleOverlay`) oder bei Karten ohne echtes Artwork (Logo-Fallback,
    /// der als „Bild" rendert). Echtes Artwork im Start-Tab blendet den Titel aus (B-445).
    private var showsTitleOverArtwork: Bool {
        !showMeta && (showsTitleOverlay || !item.posterIsArtwork)
    }

    /// Titel über der flachen Fläche (kein echtes Bild sichtbar): jede Plakatkarte wird
    /// beschriftet, damit keine anonyme Kachel entsteht (Offline, Ladefehler).
    private var placeholderSurface: some View {
        DesignTokens.surface2(for: colorScheme)
            .frame(width: width, height: height)
            .overlay(alignment: .bottomLeading) {
                if !showMeta {
                    Text(item.title)
                        .font(TextRole.description.font.weight(.semibold))
                        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
                        .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                        .lineLimit(3)
                        .padding(Spacing.s12)
                }
            }
    }

    /// Titel über echtem Bild (Anbieter-Logo als Cover): heller Text auf dem Bild mit Schatten am
    /// Text — kein Schatten um die Zelle.
    private var titleOverlay: some View {
        Text(item.title)
            .font(TextRole.description.font.weight(.heavy))
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .foregroundStyle(DesignTokens.primaryText(for: .dark))
            .shadow(color: DesignTokens.background(for: .dark), radius: Spacing.s4)
            .padding(Spacing.s12)
    }
}
