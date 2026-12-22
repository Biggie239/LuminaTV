import SwiftUI
import IPTVDesignSystem

/// tvOS-Poster-Karte für die 7-spaltigen Grids (B-533 ②, Task 3, Spec 7c/8f):
/// 2:3-Plakat,
/// Radius „Karte“ (B-898 R2: 16, aus `CardMetrics`). Titel (zwei Zeilen, B-898 R4) + Meta erscheinen NUR unter dem FOKUSSIERTEN Poster — unfokussierte
/// Karten bleiben reiner Poster-Look (kein Dauertitel, Handoff-Vorgabe).
///
/// **Jitter-Fix (Spec-Risiko „Fokus-Meta kann Layout-Jitter erzeugen"):** der Titel/Meta-Block
/// wird IMMER gerendert (auch unfokussiert) und reserviert dabei über ein festes
/// `.frame(height:)` STETS dieselbe Höhe — nur `.opacity` wechselt mit `isFocused`. Da `.opacity`
/// nie das Layout ändert, bleibt die Kartenhöhe (und damit jede `LazyVGrid`-Zeile) beim
/// Fokuswechsel konstant, egal ob `metaLine` `nil` ist oder Text trägt.
///
/// **Fokus (B-898 R2, E8):** Der bestehende Fokusring (`iptvTvFocusRing`, Radius der Karte) ist das
/// einzige Fokuszeichen. Der frühere Lift (Skalieren, Schatten) entfällt; der Titel/Meta-Block
/// blendet weiter beim Fokus ein. Die Optik des Rings auf Plakat-Artwork ist Geräte-Sichtabnahme.
///
/// Bildladen via `CachedPosterImage` (Gradient-Fallback bei fehlendem/kaputtem Artwork) — NICHT
/// `AsyncImage` (Projekt-Konvention, Muster `ContentPosterCard.artworkBackground`).
struct TVFocusPosterCard: View {
    let item: CatalogItem
    let width: CGFloat
    let height: CGFloat
    let isFavorite: Bool
    /// Vorformatierte Meta-Zeile, z. B. „2019 · ★ 7.8" (Film) oder „3 Staffeln · ★ 8.1" (Serie) —
    /// Formatierung liegt beim AUFRUFER (kennt die Film-/Serien-Unterscheidung), `nil` wenn keines
    /// der Felder vorliegt. B-538 liefert diese Werte cache-only pro sichtbarer Karte nach.
    let metaLine: String?
    /// B-602: „NEU"-Kapsel oben links — Muster und Begründung wie bei `ContentPosterCard`.
    /// Die Entscheidung fällt an der Aufrufstelle aus dem ohnehin geladenen Datensatz.
    let showsNewBadge: Bool
    /// B-753: Muster und Begruendung wie bei `ContentPosterCard.onPosterUnavailable` — die
    /// tvOS-Karte meldet ein endgueltig gescheitertes Bild an dieselbe Stelle.
    let onPosterUnavailable: ((String, PosterFailureKind) -> Void)?
    /// B-783: Die TMDB-Wertung als Abzeichen **unten links** auf dem Plakat — Muster und
    /// Begruendung wie bei `ContentPosterCard.ratingText`.
    ///
    /// **Warum das neben der Meta-Zeile steht, die dieselbe Zahl traegt** (Nutzerentscheid
    /// 2026-09-04): Die Meta-Zeile erscheint nur unter der FOKUSSIERTEN Karte. Beim Ueberfliegen
    /// eines Rasters ist genau eine Kachel fokussiert — die Wertung aller uebrigen bliebe
    /// unsichtbar. Das Abzeichen steht dagegen auf jeder Kachel.
    let ratingText: String?
    let onSelect: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    private static var cornerRadius: CGFloat { CardMetrics.radius }

    init(
        item: CatalogItem,
        width: CGFloat,
        height: CGFloat,
        isFavorite: Bool,
        metaLine: String?,
        showsNewBadge: Bool = false,
        ratingText: String? = nil,
        // Reihenfolge wie bei `ContentPosterCard.init` — Begruendung dort.
        onSelect: @escaping () -> Void,
        onPosterUnavailable: ((String, PosterFailureKind) -> Void)? = nil
    ) {
        self.item = item
        self.width = width
        self.height = height
        self.isFavorite = isFavorite
        self.metaLine = metaLine
        self.showsNewBadge = showsNewBadge
        self.ratingText = ratingText
        self.onSelect = onSelect
        self.onPosterUnavailable = onPosterUnavailable
    }

    var body: some View {
        Button(action: onSelect) {
            poster
                // B-814: Trefferfläche = sichtbares Poster (siehe `ContentPosterCard`).
                .contentShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        }
        .buttonStyle(TVFocusPosterButtonStyle(title: item.title, metaLine: metaLine, width: width))
        // VoiceOver hört Titel + Meta + Favorit IMMER, unabhängig vom optischen Fokus-Reveal —
        // das Label darf sich mit dem Fokuszustand NICHT ändern (Brief-Vorgabe).
        .accessibilityLabel(Text(voiceOverLabel))
    }

    private var voiceOverLabel: String {
        var parts = [item.title]
        if let metaLine, !metaLine.isEmpty { parts.append(metaLine) }
        if showsNewBadge { parts.append(String(localized: "Neu")) }
        if isFavorite { parts.append(String(localized: "Favorit")) }
        // B-783: Nur ansagen, was die Meta-Zeile nicht ohnehin schon nennt — sie traegt die
        // Wertung als „★ 7.8". Sonst hoerte VoiceOver dieselbe Zahl zweimal im selben Label.
        if let ratingText, !ratingText.isEmpty, metaLine?.contains(ratingText) != true {
            parts.append(String(localized: "Wertung \(String(ratingText)) von 10"))
        }
        return parts.joined(separator: ", ")
    }

    private var poster: some View {
        posterArtwork
            // B-588: Fortschrittsbalken, wenn die Karte einen trägt — Produktentscheid des Users
            // („Balken immer, Restzeit erst bei Fokus"). Die Kategorie-Grids bauen ihre Items OHNE
            // `watchProgress`, dort ändert sich also nichts; nur die Weiterschauen-Übersicht
            // liefert einen Wert. B-898 R2: der gemeinsame Baustein (8 pt Amber auf Fläche 2).
            .overlay(alignment: .bottom) {
                if let progress = item.watchProgress {
                    // Die Restzeit steht als `metaLine` bereits im VoiceOver-Label.
                    CardProgressBar(progress: progress)
                }
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
            // B-814: clipShape allein begrenzt kein Hit-Testing.
            .contentShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
            // B-602: „NEU" oben links — die gegenüberliegende Ecke des Favoriten-Sterns, es kann
            // also nichts kollidieren. Bereits Teil von `voiceOverLabel`, deshalb stumm (der
            // Baustein ist selbst `accessibilityHidden`). B-898 R2: deckende Fläche statt Amber-Verlauf.
            .overlay(alignment: .topLeading) {
                if showsNewBadge {
                    PosterBadge(.new).padding(CardMetrics.badgeInset)
                }
            }
            // B-783: Wertung unten links — die einzige freie Ecke (oben links „NEU", oben rechts
            // der Favoriten-Stern). Der Fortschrittsbalken klebt am unteren Rand und bleibt frei.
            .overlay(alignment: .bottomLeading) {
                if let ratingText {
                    PosterBadge(.rating(ratingText))
                        .padding(CardMetrics.badgeInset)
                        .padding(.bottom, item.watchProgress == nil ? 0 : CardMetrics.progressHeight)
                }
            }
            // B-428: Favoriten-Marke (Muster `CatalogGroupGridScreen.card`). Bereits Teil von
            // `voiceOverLabel` — kein doppeltes VoiceOver-Element.
            .overlay(alignment: .topTrailing) {
                if isFavorite {
                    PosterBadge(.favorite).padding(CardMetrics.badgeInset)
                }
            }
    }

    @ViewBuilder
    private var posterArtwork: some View {
        if let posterURLString = item.posterURLString, let url = URL(string: posterURLString) {
            CachedPosterImage(
                url: url, targetSize: CGSize(width: width, height: height),
                onUnavailable: onPosterUnavailable.map { report in { report(posterURLString, $0) } }
            ) { image in
                image
                    .resizable()
                    .scaledToFill()
                    .frame(width: width, height: height)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
            } placeholder: {
                gradientFallback
            }
            .id(url)
        } else {
            gradientFallback
        }
    }

    /// Flache Fläche 2 statt Farbverlauf (B-898 R2, Plan 5.1: Platzhalter) — ohne Schatten, ohne
    /// Material.
    private var gradientFallback: some View {
        DesignTokens.surface2(for: colorScheme)
            .frame(width: width, height: height)
    }
}

/// Fokus-getriebene Titel/Meta-Einblendung (Muster `IPTVGlassButtonStyle`, liest
/// `@Environment(\.isFocused)`) — ersetzt NICHT `configuration.label` (das bleibt exakt der
/// Poster-Inhalt inkl. Stern-Badge, unverändert in Größe/Form), sondern hängt den Titel/Meta-Block
/// darunter an. So bleiben Fokus-Hit-Region und Poster-Geometrie identisch zum reinen Poster,
/// während der Block darunter fest reserviert bleibt (s. Typ-Doku „Jitter-Fix").
private struct TVFocusPosterButtonStyle: ButtonStyle {
    let title: String
    let metaLine: String?
    let width: CGFloat

    @Environment(\.isFocused) private var isFocused
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Reservierte Höhe des Blocks unter dem Poster (B-898 R4: aus `CardMetrics`, **zweizeiliger**
    /// Titel plus Meta — lange Titel brechen um und enden bei Bedarf in Auslassungspunkten).
    private static var metaBlockHeight: CGFloat { CardMetrics.reservedTwoLineTextHeight }

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // B-898 R2 (E8): Der bestehende Fokusring ist das EINZIGE Fokuszeichen — kein Anheben,
            // kein Skalieren, kein Schatten. Der Ring folgt dem Radius der Karte.
            configuration.label
                .iptvTvFocusRing(
                    RoundedRectangle(cornerRadius: CardMetrics.radius, style: .continuous),
                    isFocused: isFocused, scheme: colorScheme
                )
            metaBlock
        }
        .animation(Motion.focusPressAnimation(reduceMotion: reduceMotion), value: isFocused)
    }

    /// IMMER gerendert (auch bei `metaLine == nil`) mit fixer `.frame(height:)` — nur `.opacity`
    /// wechselt mit `isFocused`. Siehe Typ-Doku „Jitter-Fix": das ist der ganze Trick gegen
    /// springende Grid-Zeilen beim Fokuswechsel.
    private var metaBlock: some View {
        VStack(alignment: .leading, spacing: CardMetrics.textLines) {
            Text(title)
                .font(TextRole.description.font.weight(.bold))
                .foregroundStyle(DesignTokens.primaryText(for: colorScheme))
                .lineLimit(2)
                .truncationMode(.tail)
                .frame(width: width, height: CardMetrics.twoLineTitleHeight, alignment: .topLeading)
            Text(metaLine ?? " ")
                .font(TextRole.meta.font)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
                .lineLimit(1)
        }
        .frame(width: width, height: Self.metaBlockHeight, alignment: .topLeading)
        .padding(.top, CardMetrics.cardToText)
        .opacity(isFocused ? 1 : 0)
    }
}
