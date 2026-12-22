import SwiftUI

/// **Meta-Zeile des Detailkopfs** (B-898 R5a, Plan R5 3.1): eine Zeile aus Jahr, Laufzeit,
/// FSK-Abzeichen und Genre, getrennt durch „·". Die Zeile reserviert ihre Höhe immer (auch ohne
/// Angaben) — der Titelblock springt nicht, wenn die Angaben nachkommen.
///
/// Passt nicht alles in die Breite, entfallen zuerst Genre, dann Laufzeit, dann Jahr
/// (`DetailChipDropOrder`); **die Altersfreigabe bleibt immer** (für Eltern die wichtigste Angabe,
/// Nutzerentscheid 2026-10-28). Ab den Bedienungshilfe-Größen entfällt das Genre von vornherein. Die
/// Wertung steht nicht hier, sondern in `DetailRatingRow`.
///
/// Auch auf dem Apple TV (B-898 R6a): dort ohne Bedienungshilfe-Größen, mit Tokens für das Abzeichen. Serien
/// ergänzen ein vorformatiertes Staffelfeld („2 Staffeln"), das nie entfällt.
///
/// VoiceOver: je sichtbarer Fassung **ein** Element mit den Angaben als Satz („Jahr 2024, Laufzeit
/// 1 Std 58 Min, Altersfreigabe 12, Genre Drama"); `ViewThatFits` baut nur die gewählte Fassung auf,
/// VoiceOver liest also genau, was sichtbar ist.
public struct DetailMetaRow: View {
    /// Die Angaben der Zeile; jede fehlt, wenn sie nicht bekannt ist.
    public struct Content: Equatable, Sendable {
        public var year: Int?
        public var runtimeMinutes: Int?
        public var ageRating: String?
        public var genre: String?
        /// Vorformatierte Staffelangabe der Serie („2 Staffeln"); `nil` bei Filmen und auf iPhone/iPad.
        /// Entfällt in der Wegfall-Reihenfolge nie.
        public var seasonsText: String?

        /// Gibt es überhaupt eine Angabe für die Zeile?
        public var hasAny: Bool {
            year != nil || (runtimeMinutes ?? 0) > 0 || ageRating?.isEmpty == false || genre?.isEmpty == false
                || seasonsText?.isEmpty == false
        }

        public init(
            year: Int? = nil, runtimeMinutes: Int? = nil, ageRating: String? = nil, genre: String? = nil,
            seasonsText: String? = nil
        ) {
            self.year = year
            self.runtimeMinutes = runtimeMinutes
            self.ageRating = ageRating
            self.genre = genre
            self.seasonsText = seasonsText
        }
    }

    /// Ein Teil der Zeile; `id` ist die Rolle (`DetailChipDropOrder` kennt „genre", „runtime", „year").
    struct Segment: Identifiable, Equatable {
        let id: String
        let text: String
        let accessibility: String
        var isBadge: Bool { id == "age" }
    }

    public let content: Content
    /// Genre entfällt (Bedienungshilfe-Größen, `DetailStageMetrics.dropsGenre`).
    public let dropsGenre: Bool
    /// Höhe der Zeile (`StageTextMetrics.metaLineHeight`); `DetailStageView` reicht sie durch.
    public let lineHeight: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.textOnImage) private var textOnImage

    public init(content: Content, dropsGenre: Bool = false, lineHeight: CGFloat) {
        self.content = content
        self.dropsGenre = dropsGenre
        self.lineHeight = lineHeight
    }

    public var body: some View {
        let segments = Self.segments(for: content)
        Group {
            if segments.isEmpty {
                Color.clear
            } else {
                // Vier Fassungen von „alle" bis „nur Freigabe (und was bleibt)"; die erste, die in die
                // Breite passt, gewinnt. Bei Bedienungshilfe-Größen fehlt das Genre schon in der ersten.
                ViewThatFits(in: .horizontal) {
                    row(Self.visible(segments, dropping: 0, dropsGenre: dropsGenre))
                    row(Self.visible(segments, dropping: 1, dropsGenre: dropsGenre))
                    row(Self.visible(segments, dropping: 2, dropsGenre: dropsGenre))
                    row(Self.visible(segments, dropping: 3, dropsGenre: dropsGenre))
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: lineHeight, maxHeight: lineHeight, alignment: .leading)
        .designMeasured("detail.meta")
    }

    private func row(_ segments: [Segment]) -> some View {
        HStack(spacing: Spacing.s8) {
            ForEach(Array(segments.enumerated()), id: \.element.id) { index, segment in
                if index > 0 {
                    Text(verbatim: "·").stageHalo().accessibilityHidden(true)
                }
                if segment.isBadge {
                    Text(verbatim: segment.text)
                        .font(TextRole.meta.font.weight(.semibold))
                        .foregroundStyle(DetailChipPalette.foreground(.ageRating, scheme: colorScheme))
                        .padding(.horizontal, CardMetrics.badgePadding.horizontal)
                        .padding(.vertical, CardMetrics.badgePadding.vertical)
                        .background(
                            DetailChipPalette.fill(.ageRating, scheme: colorScheme),
                            in: RoundedRectangle(cornerRadius: Radius.current.small, style: .continuous)
                        )
                        .accessibilityHidden(true)
                } else {
                    Text(verbatim: segment.text)
                        .stageHalo()
                        .accessibilityHidden(true)
                }
            }
        }
        .font(TextRole.meta.font)
        .foregroundStyle(DesignTokens.stageSecondaryText(for: colorScheme, onImage: textOnImage))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: segments.map(\.accessibility).joined(separator: ", ")))
    }

    // MARK: - Rechnung

    /// Die Teile in der festen Reihenfolge Jahr, Laufzeit, Freigabe, Genre; nur vorhandene.
    static func segments(for content: Content) -> [Segment] {
        var result: [Segment] = []
        if let year = content.year {
            let text = String(year)
            result.append(Segment(id: "year", text: text, accessibility: String(localized: "Jahr \(String(text))", bundle: .main)))
        }
        if let seasons = content.seasonsText, !seasons.isEmpty {
            result.append(Segment(id: "seasons", text: seasons, accessibility: seasons))
        }
        if let minutes = content.runtimeMinutes, minutes > 0 {
            let text = runtimeText(minutes)
            result.append(Segment(id: "runtime", text: text, accessibility: String(localized: "Laufzeit \(String(text))", bundle: .main)))
        }
        if let age = content.ageRating, !age.isEmpty {
            result.append(Segment(id: "age", text: age, accessibility: String(localized: "Altersfreigabe \(String(age))", bundle: .main)))
        }
        if let genre = content.genre, !genre.isEmpty {
            result.append(Segment(id: "genre", text: genre, accessibility: String(localized: "Genre \(String(genre))", bundle: .main)))
        }
        return result
    }

    /// Die Teile ohne die ersten `count` Einträge der Wegfall-Reihenfolge; bei `dropsGenre` fehlt das
    /// Genre in jedem Fall.
    static func visible(_ segments: [Segment], dropping count: Int, dropsGenre: Bool) -> [Segment] {
        let effective = dropsGenre ? max(count, 1) : count
        return DetailChipDropOrder.dropping(effective, from: segments, id: \.id)
    }

    /// „1 Std 58 Min" / „2 Std" / „58 Min" — nur vorhandene Teile.
    static func runtimeText(_ minutes: Int) -> String {
        let hours = minutes / 60
        let mins = minutes % 60
        if hours > 0 && mins > 0 {
            return String(localized: "\(hours.formatted()) Std \(mins.formatted()) Min", bundle: .main)
        } else if hours > 0 {
            return String(localized: "\(hours.formatted()) Std", bundle: .main)
        }
        return String(localized: "\(mins.formatted()) Min", bundle: .main)
    }
}

/// Eine Wertung der Wertungsreihe: Wert und, wenn bekannt, die Quelle.
///
/// **Mit `logo`** (B-909 PR 3) zeichnet die Kapsel das Bild des Dienstes statt des Sterns und kein sichtbares
/// Quellenwort; `source` trägt den Namen des Dienstes — für VoiceOver und als Wort, falls das Asset im Bundle
/// fehlt. `spoken` ist die vollständige Ansage („Bewertung IMDb 7,8 von 10“); fehlt sie,
/// gilt wie bisher „Bewertung“ plus `source` und `value`.
public struct DetailRating: Identifiable, Equatable, Sendable {
    public let id: String
    public let value: String
    public let source: String?
    /// Name des Bild-Assets im App-Katalog (`bundle: .main`).
    public let logo: String?
    public let spoken: String?

    public init(id: String, value: String, source: String? = nil, logo: String? = nil, spoken: String? = nil) {
        self.id = id
        self.value = value
        self.source = source
        self.logo = logo
        self.spoken = spoken
    }

    /// Die Ansage als Zeichenkette: `spoken`, sonst „Bewertung“ mit Quelle und Wert.
    var announcement: String {
        if let spoken { return spoken }
        let phrase = [source, value].compactMap { $0 }.joined(separator: " ")
        return String(localized: "Bewertung \(String(phrase))", bundle: .main)
    }

    /// Der Wert in der Sprache des Geräts (B-898 R6a): Anbieterwerte kommen locale-unabhängig mit Punkt
    /// („7.4“), Deutsch zeigt „7,4“. Eine Nachkommastelle; Unlesbares („87 %“) bleibt unverändert. Der
    /// Apple TV nutzt diese Darstellung; iPhone und iPad zeigen `value` wie bisher.
    ///
    /// **Nur für die Stern-Kapsel** (Anbieter- oder TMDB-Wert ohne Logo): Fremdwertungen kommen fertig
    /// formatiert („7,8“, „93 %“, „74“) und bleiben unverändert — sonst würde aus der Metacritic-Zahl
    /// „74“ ein „74,0“ (B-909 PR 5).
    public func displayValue(locale: Locale = .current) -> String {
        guard logo == nil, let number = Double(value.replacingOccurrences(of: ",", with: ".")) else { return value }
        return number.formatted(.number.precision(.fractionLength(1)).locale(locale))
    }
}

#if !os(tvOS)
/// **Wertungsreihe des Detailkopfs** (B-898 R5a, Plan R5 3.1): `RatingCapsule`n in einer Reihe, die bei
/// zu wenig Breite waagerecht scrollt. Die Reihe reserviert ihre Höhe (`DetailStageMetrics
/// .ratingRowHeight`) **auch ohne Wertung** — Knopfreihe und erster Abschnitt bewegen sich nicht, wenn
/// die Wertung nachkommt (Nutzerentscheid 2026-11-22: leer reserviert).
///
/// VoiceOver (Fassung 2, Punkt 13): ein Element je Kapsel („Bewertung TMDB 7,6"); die leere Reihe hat
/// keinen Fokus. Die Trefferfläche der Kapsel ist mindestens 44 hoch, die Inhaltshöhe bleibt 32.
public struct DetailRatingRow: View {
    public let ratings: [DetailRating]
    /// Höhe der Reihe (`DetailStageMetrics.ratingRowHeight`).
    public let rowHeight: CGFloat
    /// Randlinien: Die Reihe läuft randlos, ihr Inhalt beginnt an der linken Randlinie.
    public let leading: CGFloat
    public let trailing: CGFloat

    public init(ratings: [DetailRating], rowHeight: CGFloat, leading: CGFloat = 0, trailing: CGFloat = 0) {
        self.ratings = ratings
        self.rowHeight = rowHeight
        self.leading = leading
        self.trailing = trailing
    }

    public var body: some View {
        Group {
            if ratings.isEmpty {
                Color.clear
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: GridMetrics(windowWidth: 0).chip.gap) {
                        ForEach(ratings) { rating in
                            RatingCapsule(value: rating.value, source: rating.source, logo: rating.logo)
                                .designMeasured("detail.rating.\(rating.id)")
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(Self.accessibilityLabel(for: rating))
                                // Trefferfläche für Bedienungshilfen: mindestens 44 hoch bei 32 Inhalt.
                                .frame(minHeight: DetailStageMetrics.ratingRowHitHeight)
                        }
                    }
                    .padding(.leading, leading)
                    .padding(.trailing, trailing)
                    .frame(height: rowHeight)
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: rowHeight, maxHeight: rowHeight, alignment: .leading)
        .designMeasured("detail.ratings")
    }

    /// „Bewertung TMDB 7,6" beziehungsweise „Bewertung 7,6" — aus dem bestehenden Schlüssel
    /// „Bewertung %@" (kein neuer Text); mit `spoken` die fertige Ansage der Kapsel.
    static func accessibilityLabel(for rating: DetailRating) -> Text {
        Text(verbatim: rating.announcement)
    }
}
#endif
