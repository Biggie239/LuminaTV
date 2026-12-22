import SwiftUI
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels

/// Wiedergabe-Pane des tvOS-Split-Views (B-604) — heute genau eine Karte: der Autoplay-Schalter.
/// Eigener Bereich statt eines Anbaus an „Darstellung", weil Autoplay Verhalten steuert und keine
/// Darstellungs-Wahl ist. Karten-Muster, Maße und A11y-Regeln identisch zu
/// `TVSettingsSectionsVisibilityCard` (Häkchen als Zustandssignal, nie nur Farbe);
/// der Rail-Chip liest denselben `@AppStorage`-Schlüssel und reagiert automatisch.
struct TVSettingsPlaybackPane: View {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(AutoplayNextEpisodeSetting.key) private var isAutoplayEnabled = true
    // **Kein Privat-Relay-Hinweis auf der Apple TV** (B-675): iCloud Privat-Relay
    // gibt es nur auf iOS, iPadOS, visionOS und macOS — auf tvOS kann es die Wiedergabe gar nicht
    // beeinflussen. Der Hinweis stand hier trotzdem, weil ich ihn vom iPhone übernommen habe,
    // ohne die Verfügbarkeit zu prüfen. Er hätte Nutzer zu einer Einstellung geschickt, die es
    // auf ihrem Gerät nicht gibt — schlechter als gar kein Hinweis.
    /// B-672: Bis dahin gab es den Schalter nur auf dem iPhone — auf der Apple TV war die
    /// Engine-Wahl unbeeinflussbar. Mit der umgekehrten Vorgabe wäre das gravierender geworden:
    /// VLC für alles, ohne jede Möglichkeit, den Systemweg zurückzuholen.
    @AppStorage(PlaybackEngineOverride.key) private var prefersNativePlayer = false
    /// B-907 PR 5b: „Überspringen-Knopf anzeigen“ — gerätelokal, ab Werk an. Aus heißt: kein Kontakt zu IntroDB.
    @AppStorage(SkipOfferSetting.key) private var showsSkipOffer = SkipOfferSetting.defaultValue
    /// Das Freigabefenster des Dienstes: Der Schalter wird unter seiner Sperre geschrieben (`SkipOfferSetting.set`).
    @Environment(\.episodeSegmentClearance) private var episodeSegmentClearance
    @AppStorage(LiveZapSetting.key) private var allowsLiveZap = true
    /// B-671: dieselbe Wahl wie auf dem iPhone. Auf der Apple TV als Zeilen mit Häkchen statt als
    /// Picker — Muster von `TVSettingsAppearancePane`, weil der Default-Picker auf tvOS 27 eine
    /// leere Seite pusht (Klasse B-416).
    @AppStorage(PlaybackBufferSetting.key) private var bufferLevelRaw = PlaybackBufferLevel.default.rawValue
    /// B-785: Werkzeuge fuer defekte Streams. Als Haekchen-Zeilen wie der Puffer darueber, aus
    /// demselben Grund — der Default-Picker pusht auf tvOS eine leere Seite (Klasse B-416).
    @AppStorage(HardwareDecodingPreference.key) private var hardwareDecodingRaw = HardwareDecodingSetting.default.rawValue
    @AppStorage(DeinterlacePreference.key) private var deinterlaceRaw = DeinterlaceSetting.default.rawValue
    @AppStorage(PreferredAudioLanguagePreference.key) private var preferredAudioLanguageRaw =
        PreferredAudioLanguage.default.rawValue

    private var bufferLevel: PlaybackBufferLevel {
        PlaybackBufferLevel(rawValue: bufferLevelRaw) ?? .default
    }

    private var preferredAudioLanguage: PreferredAudioLanguage {
        PreferredAudioLanguage(rawValue: preferredAudioLanguageRaw) ?? .default
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.s16) {
                sectionCaption
                autoplayRow
                skipOfferRow
                skipOfferFootnote
                nativePlayerRow
                preferredAudioCaption
                ForEach(PreferredAudioLanguage.allCases) { language in
                    preferredAudioRow(for: language)
                }
                preferredAudioFootnote
                liveZapRow
                bufferCaption
                ForEach(PlaybackBufferLevel.allCases) { level in
                    bufferRow(for: level)
                }
                bufferFootnote
                advancedCaption
                hardwareDecodingCaption
                ForEach(HardwareDecodingSetting.allCases) { setting in
                    advancedRow(
                        title: Self.label(for: setting),
                        isSelected: hardwareDecodingRaw == setting.rawValue
                    ) { hardwareDecodingRaw = setting.rawValue }
                }
                hardwareDecodingFootnote
                deinterlaceCaption
                ForEach(DeinterlaceSetting.allCases) { setting in
                    advancedRow(
                        title: Self.label(for: setting),
                        isSelected: deinterlaceRaw == setting.rawValue
                    ) { deinterlaceRaw = setting.rawValue }
                }
                deinterlaceFootnote
            }
            // Der Innenabstand bleibt, obwohl der Fokus seit B-754 nicht mehr anhebt: Er haelt die
            // buendig breiten Karten samt Fokusrand innerhalb der ScrollView, statt sie am Rand
            // anzuschneiden. Ob er in dieser Hoehe noch noetig ist, klaert die Geraeteabnahme.
            .padding(.horizontal, Spacing.s32)
            .padding(.bottom, Spacing.s24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var sectionCaption: some View {
        Text("Wiedergabe")
            .font(TextRole.small.font)
            .tracking(TextRole.smallTracking)
            .textCase(.uppercase)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
    }

    private var autoplayRow: some View {
        settingRow(
            title: "Nächste Folge automatisch abspielen",
            explanation: "Startet nach dem Ende einer Serienfolge die nächste — mit Countdown zum Abbrechen.",
            isOn: isAutoplayEnabled
        ) {
            isAutoplayEnabled.toggle()
        }
    }

    /// B-907 PR 5b: dieselbe Kartenzeile mit Häkchen als Zustandssignal; der erklärende Text steht darunter als
    /// Fußnote (`skipOfferFootnote`), nicht in der Karte.
    private var skipOfferRow: some View {
        settingRow(title: "Überspringen-Knopf anzeigen", explanation: nil, isOn: showsSkipOffer) {
            SkipOfferSetting.set(!showsSkipOffer, clearance: episodeSegmentClearance)
        }
        .accessibilityHint(Text("Aus bedeutet: kein Kontakt zu IntroDB."))
    }

    private var skipOfferFootnote: some View {
        footnote(SkipOfferSettingText.footnote)
    }

    /// B-672: derselbe Schalter wie auf dem iPhone, gleiche Werkseinstellung (aus). Der Text nennt
    /// die Folge statt der Engine-Namen — „AVKit" und „VLC" sagen niemandem etwas.
    private var nativePlayerRow: some View {
        settingRow(
            title: "Nativen Player nutzen wenn möglich",
            explanation: "Nutzt den Systemplayer, wo das Format es erlaubt — mit Bild-im-Bild und AirPlay. Aus spielt alles über VLC.",
            isOn: prefersNativePlayer
        ) {
            prefersNativePlayer.toggle()
        }
    }

    /// B-718: gerätelokal, ab Werk an. Sperrt nur Links/Rechts, nicht die Senderliste.
    private var liveZapRow: some View {
        settingRow(
            title: "Live-Sender per Fernbedienung wechseln",
            explanation: "Links und Rechts wechseln den Sender, solange die Knöpfe ausgeblendet sind. Aus bleibt nur dieser Sender.",
            isOn: allowsLiveZap
        ) {
            allowsLiveZap.toggle()
        }
    }

    /// B-810: eigene Überschrift wie beim Startverhalten — hier ist eine Wahl aus mehreren
    /// Sprachen, kein weiterer Ein/Aus-Schalter.
    private var preferredAudioCaption: some View {
        caption("Bevorzugte Sprache")
    }

    private func preferredAudioRow(for language: PreferredAudioLanguage) -> some View {
        let isSelected = preferredAudioLanguage == language
        return Button {
            preferredAudioLanguageRaw = language.rawValue
        } label: {
            TVSelectionRowLabel(title: Text(Self.label(for: language)), isSelected: isSelected)
        }
        .tvActionRowButtonStyle()
        .accessibilityLabel(Text(Self.label(for: language)))
        .accessibilityValue(isSelected ? Text("Ausgewählt") : Text(""))
        .accessibilityHint(Text("Gilt für Film und Serie auf diesem Apple TV, ab dem nächsten Titel und nur dort, wo VLC abspielt."))
    }

    private var preferredAudioFootnote: some View {
        footnote(
            "Wählt bei Film und Serie die passende Tonspur, wenn der Stream sie anbietet. Fehlt sie, ändert sich nichts. Gilt ab dem nächsten Titel und nur dort, wo VLC abspielt."
        )
    }

    /// Eigene Überschrift, weil hier eine **Wahl** aus drei Stufen beginnt und nicht ein weiterer
    /// Schalter — ohne sie stünden drei Karten unter den Schaltern, die aussähen, als könnte man
    /// sie einzeln ein- und ausschalten.
    private var bufferCaption: some View {
        Text("Startverhalten")
            .font(TextRole.small.font)
            .tracking(TextRole.smallTracking)
            .textCase(.uppercase)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .padding(.top, Spacing.s12)
    }

    /// B-671: Muster identisch zu `TVSettingsAppearancePane.row(for:)` — Haken rechtsbündig als
    /// eigentliches Zustandssignal in Text primär (A11y-Vorgabe: Zustand nie ausschließlich über Farbe).
    private func bufferRow(for level: PlaybackBufferLevel) -> some View {
        let isSelected = bufferLevel == level
        return Button {
            bufferLevelRaw = level.rawValue
        } label: {
            TVSelectionRowLabel(title: Text(Self.label(for: level)), isSelected: isSelected)
        }
        .tvActionRowButtonStyle()
        .accessibilityLabel(Text(Self.label(for: level)))
        .accessibilityValue(isSelected ? Text("Ausgewählt") : Text(""))
        // **Die Ansage muss dieselbe Grenze nennen wie der sichtbare Text**: Ich hatte
        // die Fußnote unten korrigiert und diesen Hinweis daneben vergessen — VoiceOver hätte
        // weiter das breitere Versprechen vorgelesen. Zwei Texte über dieselbe Sache laufen
        // auseinander, sobald man nur einen anfasst.
        .accessibilityHint(Text("Gilt nur auf diesem Apple TV, ab dem nächsten Titel und nur dort, wo VLC abspielt."))
    }

    /// **Nennt beide Grenzen, nicht die Technik** (B-671): Der Wert geht in den Aufbau
    /// des Players und ist nur beim Start wählbar — und er wird ausschließlich vom VLC-Weg gelesen.
    /// Steht der Schalter darüber auf „nativen Player nutzen", laufen die dafür geeigneten Titel am
    /// Wert vorbei. Beides muss dastehen, sonst wirkt die Einstellung kaputt.
    private var bufferFootnote: some View {
        Text("Mehr Vorlauf überbrückt Aussetzer bei schwachem Netz, startet dafür später. Gilt ab dem nächsten Titel und nur dort, wo VLC abspielt.")
            .font(TextRole.meta.font)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .padding(.horizontal, Spacing.s40)
            .accessibilityElement(children: .combine)
    }

    /// **Eigener Block am Ende, bewusst nicht zwischen den Alltagseinstellungen** (B-785): Beide
    /// Regler machen die Wiedergabe im Normalfall schlechter, nicht besser — sie sind Werkzeuge
    /// fuer Sender, die nicht sauber laufen.
    private var advancedCaption: some View {
        caption("Erweitert")
    }

    private var hardwareDecodingCaption: some View {
        caption("Hardware-Dekodierung")
    }

    private var deinterlaceCaption: some View {
        caption("Halbbild-Glättung")
    }

    /// Gemeinsame Ueberschrift statt drei Kopien derselben acht Zeilen; `bufferCaption` und
    /// `sectionCaption` bleiben unangetastet, damit dieser PR nur ergaenzt.
    private func caption(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(TextRole.small.font)
            .tracking(TextRole.smallTracking)
            .textCase(.uppercase)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .padding(.top, Spacing.s12)
    }

    private var hardwareDecodingFootnote: some View {
        footnote("Aus hilft bei Klötzchen, grünem Flackern oder Standbild bei Ton. Kostet Rechenzeit. Gilt ab dem nächsten Titel, nur wo VLC spielt.")
    }

    private var deinterlaceFootnote: some View {
        footnote("Automatisch glättet nur gekennzeichnetes Halbbild-Material. Immer aus bei unnötig weichem Bild, immer an bei Kämmen an Bewegungskanten.")
    }

    private func footnote(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(TextRole.meta.font)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .padding(.horizontal, Spacing.s40)
            .accessibilityElement(children: .combine)
    }

    /// Muster identisch zu `bufferRow(for:)` — Haekchen als Zustandssignal, Farbe nur Verstaerkung.
    private func advancedRow(
        title: LocalizedStringKey, isSelected: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            TVSelectionRowLabel(title: Text(title), isSelected: isSelected)
        }
        .tvActionRowButtonStyle()
        .accessibilityLabel(Text(title))
        .accessibilityValue(isSelected ? Text("Ausgewählt") : Text(""))
        .accessibilityHint(Text("Gilt nur auf diesem Apple TV, ab dem nächsten Titel und nur dort, wo VLC abspielt."))
    }

    static func label(for setting: HardwareDecodingSetting) -> LocalizedStringKey {
        switch setting {
        case .automatic: "Vorgabe"
        case .disabled: "Aus (Software)"
        }
    }

    static func label(for setting: DeinterlaceSetting) -> LocalizedStringKey {
        switch setting {
        case .automatic: "Automatisch"
        case .alwaysOn: "Immer an"
        case .alwaysOff: "Immer aus"
        }
    }

    /// Dieselben Texte wie auf dem iPhone (`SettingsPlaybackSection.label(for:)`) — bewusst
    /// dupliziert wie die Schalter-Titel darüber, weil beide Plattformen ihre Oberflächentexte in
    /// diesem Projekt selbst tragen.
    static func label(for language: PreferredAudioLanguage) -> LocalizedStringKey {
        switch language {
        case .automatic: "Vorgabe"
        case .de: "Deutsch"
        case .en: "Englisch"
        case .fr: "Französisch"
        case .es: "Spanisch"
        case .it: "Italienisch"
        case .tr: "Türkisch"
        case .pl: "Polnisch"
        case .ru: "Russisch"
        case .nl: "Niederländisch"
        case .pt: "Portugiesisch"
        case .ar: "Arabisch"
        }
    }

    /// Dieselben Texte wie auf dem iPhone (`SettingsPlaybackSection.label(for:)`) — bewusst
    /// dupliziert wie die Schalter-Titel darüber, weil beide Plattformen ihre Oberflächentexte in
    /// diesem Projekt selbst tragen.
    static func label(for level: PlaybackBufferLevel) -> LocalizedStringKey {
        switch level {
        case .fastStart: "Schneller Start"
        case .standard: "Standard"
        case .stable: "Stabil bei schwachem Netz"
        }
    }

    /// Gemeinsame Kartenzeile beider Schalter — vorher lag sie ausgeschrieben in `autoplayRow`.
    /// Zusammengefasst, damit der zweite Schalter nicht dieselben dreißig Zeilen dupliziert und
    /// beide garantiert dieselbe Fokus- und Vorlese-Behandlung bekommen.
    private func settingRow(
        title: LocalizedStringKey, explanation: LocalizedStringKey?, isOn: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            // Zustand nie nur über Farbe (A11y-Vorgabe): Der Haken rechts ist das Signal.
            TVSelectionRowLabel(title: Text(title), explanation: explanation, isSelected: isOn)
        }
        .tvActionRowButtonStyle()
        .accessibilityValue(Text(isOn ? "Ein" : "Aus"))
    }
}
