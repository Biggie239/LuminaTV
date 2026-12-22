import SwiftUI
import IPTVDesignSystem
import IPTVMetadata

extension ArtworkPresentationStyle {
    /// Beschriftung in der Auswahl und im Kurzwert der Einstellungen (B-882). „Szenenbild" ist der
    /// Name der bisherigen Darstellung.
    var label: LocalizedStringKey {
        switch self {
        case .poster: "Plakat"
        case .backdrop: "Szenenbild"
        }
    }
}

extension ArtworkPresentationChoice {
    /// Beschriftung der Wahl in der Auswahl und im Kurzwert der Einstellungen (B-898 R3b).
    var label: LocalizedStringKey {
        switch self {
        case .automatic: "Automatisch"
        case .poster: ArtworkPresentationStyle.poster.label
        case .backdrop: ArtworkPresentationStyle.backdrop.label
        }
    }
}

extension ArtworkPresentation.Area {
    /// Beschriftung der Zeile in den Einstellungen (Nutzerentscheid 2026-11-14).
    var label: LocalizedStringKey {
        switch self {
        case .stage: "Startseite"
        case .detail: "Detailseite"
        }
    }
}

struct SettingsAppearanceSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(AppearanceMode.storageKey) private var appearanceModeRaw = AppearanceMode.defaultMode.rawValue
    #if !os(tvOS)
    /// B-882: Rohwert der gerätelokalen Wahl.
    @AppStorage(ArtworkPresentation.key) private var presentationRaw = ""
    /// Detailseiten getrennt von der Startseite (Nutzerentscheid 2026-11-14).
    @AppStorage(ArtworkPresentation.detailKey) private var detailPresentationRaw = ""
    /// B-898 R3b: Wird „Automatisch“ auf diesem Gerät angeboten, und ist es die Vorgabe?
    @Environment(\.artworkContext) private var artworkContext
    #endif

    var body: some View {
        appearanceModeSection
        #if !os(tvOS)
        // B-882: Solange der Freigabeschalter aus ist, fehlt der Wähler vollständig (kein
        // Abschnitt, kein Leerraum) — die Seite bleibt wie bisher.
        if ArtworkPresentation.isOffered {
            presentationSection
        }
        #endif
    }

    private var appearanceModeSection: some View {
        Section("Darstellung") {
            Picker("Erscheinungsbild", selection: $appearanceModeRaw) {
                ForEach(AppearanceMode.allCases) { mode in
                    Text(mode.label).tag(mode.rawValue)
                }
            }
            .accessibilityLabel(Text("Erscheinungsbild auswählen"))
            #if os(tvOS)
            .pickerStyle(.inline)
            #else
            .pickerStyle(.segmented)
            #endif
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }

    #if !os(tvOS)
    /// Die Wahl dieser Fläche (nicht das Ergebnis: Unter „Automatisch“ steht dort „Automatisch“); Schreiben legt
    /// die eigene Wahl fest (danach folgt sie nicht mehr der Vorgabe).
    private func presentationSelection(for area: ArtworkPresentation.Area) -> Binding<ArtworkPresentationChoice> {
        Binding(
            get: {
                let raw = area == .stage ? presentationRaw : detailPresentationRaw
                return ArtworkPresentation.choice(raw: raw, context: artworkContext)
            },
            set: { choice in
                switch area {
                case .stage: presentationRaw = choice.rawValue
                case .detail: detailPresentationRaw = choice.rawValue
                }
            }
        )
    }

    /// Die angebotenen Wahlen, „Automatisch“ zuerst — nur dort, wo es angeboten wird (iPad, iPhone Duo).
    private var offeredChoices: [ArtworkPresentationChoice] {
        artworkContext.offersAutomatic ? ArtworkPresentationChoice.allCases : [.poster, .backdrop]
    }

    /// Hinweis zu den Titelbildern (Wortlaut bleibt bis zur separaten Wortlautentscheidung).
    private var titleImagesHint: LocalizedStringKey {
        "Plakat zeigt Titel im Hochformat. Szenenbild zeigt Querbilder des Anbieters, sonst das Plakat."
    }

    private var presentationSection: some View {
        Section {
            ForEach(ArtworkPresentation.Area.allCases, id: \.self) { area in
                Picker(area.label, selection: presentationSelection(for: area)) {
                    ForEach(offeredChoices, id: \.self) { choice in
                        Text(choice.label).tag(choice)
                    }
                }
                .accessibilityLabel(Text("Titelbilder \(Text(area.label)) auswählen"))
                .accessibilityHint(
                    artworkContext.offersAutomatic
                        ? Text("Automatisch wählt je nach Fensterform zwischen Plakat und Szenenbild.")
                        : Text(verbatim: "")
                )
            }
        } header: {
            Text("Titelbilder")
        } footer: {
            VStack(alignment: .leading, spacing: Spacing.s8) {
                if artworkContext.offersAutomatic {
                    Text("Automatisch richtet sich nach der Fensterform: Im breiten Fenster steht das Szenenbild, im hohen das Plakat.")
                }
                Text(titleImagesHint)
            }
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }
    #endif
}

/// **Der Poster-Speicher, sichtbar und leerbar** (B-723; seit B-837 auf der Seite „Speicher &
/// Downloads" statt bei „Darstellung").
///
/// Bewusst nicht bei der Anreicherung (TMDB): Der Speicher hält auch die Bilder der Anbieter,
/// nicht nur die der Anreicherung — dort einsortiert sähe er nach einer Eigenschaft der
/// Anreicherung aus, die er nicht ist.
///
/// Der Messstand kommt von außen (`SettingsView` hält ihn), damit die Übersichtszeile
/// „Speicher & Downloads" nach dem Leeren denselben Wert zeigt wie diese Seite.
///
/// **Kein Rückfrage-Dialog.** Leeren ist verlustfrei: Jedes Bild kommt beim nächsten Ansehen
/// von allein zurück. Eine Sicherheitsfrage stellte eine Gefahr dar, die es nicht gibt.
struct SettingsPosterCacheSection: View {
    /// `occupiedBytes == nil` heißt „noch nicht gemessen" — die Zeile behauptet dann nichts,
    /// statt eine Null zu zeigen, die es so nie gab (B-723).
    let status: PosterDiskCacheStatus

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Section("Zwischenspeicher") {
            LabeledContent("Poster-Zwischenspeicher") {
                if let occupiedBytes = status.occupiedBytes {
                    Text(occupiedBytes.formatted(.byteCount(style: .file)))
                } else {
                    // `verbatim`, weil ein Gedankenstrich kein übersetzbarer Text ist — als Literal
                    // verlangte ihn die Lokalisierungsprüfung zu Recht in beiden Tabellen.
                    Text(verbatim: "—")
                }
            }
            .accessibilityValue(posterCacheValue)
            .accessibilityHint(Text("Platz, den zwischengespeicherte Poster auf dem Gerät belegen."))

            Button {
                Task { await status.clear() }
            } label: {
                SettingsActionRowLabel(title: "Poster-Zwischenspeicher leeren", leadingSymbol: "trash")
            }
            .leinwandFocusableButtonStyle()
            .settingsActionRowInsets()
            .disabled(status.isClearing || status.occupiedBytes == 0)
            .accessibilityHint(Text("Gibt den Platz frei. Poster werden beim nächsten Ansehen neu geladen."))
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
        .task { await status.refresh() }
    }

    /// Ein Gedankenstrich ist für VoiceOver ein Geräusch; die echte Größe muss hörbar bleiben.
    private var posterCacheValue: Text {
        guard let occupiedBytes = status.occupiedBytes else { return Text("Wird ermittelt") }
        return Text(occupiedBytes.formatted(.byteCount(style: .file)))
    }
}
