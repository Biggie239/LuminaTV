import SwiftUI
import IPTVDesignSystem
import IPTVMetadata
import IPTVModels

/// Inhalt der Einstellungsseite „Wiedergabe" auf iPhone/iPad (B-604, gegliedert mit B-837) in drei
/// Gruppen: „Allgemein" (Autoplay, Tonspur, Zappen, Querformat), „Player" (Player-Wahl, Puffer)
/// und „Erweitert". Eine eigene Seite statt eines Anbaus an „Darstellung",
/// weil Autoplay Verhalten steuert und keine Optik (dieselbe Taxonomie-Begründung wie beim tvOS-Pane).
struct SettingsPlaybackSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(AutoplayNextEpisodeSetting.key) private var isAutoplayEnabled = true
    /// B-907 PR 5b: „Überspringen-Knopf anzeigen“ — gerätelokal, ab Werk an. Aus heißt: kein Kontakt zu IntroDB.
    @AppStorage(SkipOfferSetting.key) private var showsSkipOffer = SkipOfferSetting.defaultValue
    /// Das Freigabefenster des Dienstes: Der Schalter wird unter seiner Sperre geschrieben (`SkipOfferSetting.set`).
    @Environment(\.episodeSegmentClearance) private var episodeSegmentClearance
    @Environment(\.downloadUIController) private var downloadController
    @AppStorage(PlaybackEngineOverride.key) private var prefersNativePlayer = false
    @AppStorage(LiveZapSetting.key) private var allowsLiveZap = true
    @AppStorage(PlaybackBufferSetting.key) private var bufferLevelRaw = PlaybackBufferLevel.default.rawValue
    @AppStorage(HardwareDecodingPreference.key) private var hardwareDecodingRaw = HardwareDecodingSetting.default.rawValue
    @AppStorage(DeinterlacePreference.key) private var deinterlaceRaw = DeinterlaceSetting.default.rawValue
    @AppStorage(PreferredAudioLanguagePreference.key) private var preferredAudioLanguageRaw =
        PreferredAudioLanguage.default.rawValue
    #if os(iOS)
    @AppStorage(PlayerAutoRotateSetting.key) private var autoRotatesToLandscape = false
    #endif

    var body: some View {
        generalSection
        playerSection
        advancedSection
    }

    /// B-837: „Allgemein" — was die Wiedergabe im Alltag verhält (Autoplay, Tonspur, Zappen,
    /// Querformat). Bisher stand das gemeinsam mit den Player-Schaltern in einer Sektion
    /// „Wiedergabe"; die Seite trägt diesen Titel jetzt selbst.
    private var generalSection: some View {
        Section("Allgemein") {
            Toggle("Nächste Folge automatisch abspielen", isOn: $isAutoplayEnabled)
                .accessibilityHint(Text("Startet nach dem Ende einer Serienfolge die nächste — mit Countdown zum Abbrechen."))
            skipOfferToggle
            skipOfferHint
            preferredAudioLanguagePicker
            preferredAudioLanguageHint
            Toggle("Live-Sender per Wisch wechseln", isOn: $allowsLiveZap)
                .accessibilityHint(Text(
                    "Wechselt in der Gruppe per Wisch zum Nachbarsender. Aus bleibt nur dieser Sender. Die Senderliste bleibt."
                ))
            #if os(iOS)
            autoRotateToggle
            #endif
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }

    /// B-907 PR 5b: Der Schalter nennt die Folge für das Gerät, nicht die Technik; der Fußtext sagt offen, was an
    /// IntroDB geht (IMDb-Nummer der Serie, Staffel, Folge) und dass Aus keinen Kontakt bedeutet.
    private var skipOfferToggle: some View {
        Toggle("Überspringen-Knopf anzeigen", isOn: Binding(
            get: { showsSkipOffer },
            set: {
                SkipOfferSetting.set(
                    $0, clearance: episodeSegmentClearance, prefetch: downloadController.segmentPrefetch
                )
            }
        ))
            .accessibilityHint(Text("Aus bedeutet: kein Kontakt zu IntroDB."))
    }

    private var skipOfferHint: some View {
        Text(SkipOfferSettingText.footnote)
            .font(.footnote)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .accessibilityElement(children: .combine)
    }

    /// B-837: „Player" — die Wahl des Abspielwegs samt allem, was daran hängt (Puffer, Hinweise).
    private var playerSection: some View {
        Section("Player") {
            // B-672: Der Hilfetext nennt bewusst die FOLGE und keine Engine-Namen — „AVKit" und
            // „VLC" sagen niemandem etwas, „Bild-im-Bild und AirPlay" schon. Ab Werk aus.
            Toggle("Nativen Player nutzen wenn möglich", isOn: $prefersNativePlayer)
                .accessibilityHint(Text("Nutzt den Systemplayer, wo das Format es erlaubt — mit Bild-im-Bild und AirPlay. Aus spielt alles über VLC."))
            if prefersNativePlayer {
                relayHint
            }
            bufferPicker
            bufferHint
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }

    /// **Eigener Abschnitt, bewusst nicht zwischen den Alltagseinstellungen** (B-785): Was hier
    /// steht, sind Werkzeuge für Sender, die nicht sauber laufen — keine Verbesserungen. Wer sie
    /// zwischen „Autoplay" und „Zappen" stellte, lüde zum Ausprobieren ein, und beide Regler
    /// machen die Wiedergabe im Normalfall schlechter, nicht besser.
    ///
    /// **Die Beschriftungen nennen das Symptom, nicht die Technik.** „Klötzchen, grünes Flackern"
    /// findet jemand wieder, der es gerade sieht; „avcodec-hw" niemand.
    private var advancedSection: some View {
        Section {
            hardwareDecodingPicker
            hardwareDecodingHint
            deinterlacePicker
            deinterlaceHint
        } header: {
            Text("Erweitert")
        } footer: {
            Text("Werkzeuge für Sender, die nicht sauber laufen. Im Normalfall bleibt alles auf der Vorgabe.")
                .font(.footnote)
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }

    /// Standard-Stil statt segmentiert, aus demselben Grund wie beim Puffer darüber: „Aus
    /// (Software)" passt in kein Drittel einer iPhone-Zeile.
    private var hardwareDecodingPicker: some View {
        Picker("Hardware-Dekodierung", selection: $hardwareDecodingRaw) {
            ForEach(HardwareDecodingSetting.allCases) { setting in
                Text(Self.label(for: setting)).tag(setting.rawValue)
            }
        }
        .accessibilityLabel(Text("Hardware-Dekodierung auswählen"))
    }

    /// **Nennt den Preis, nicht nur den Nutzen** (B-785): Ausschalten kostet Rechenzeit und Akku.
    /// Und dieselbe Grenze wie beim Puffer — der Wert wird nur vom VLC-Weg gelesen.
    private var hardwareDecodingHint: some View {
        Text(
            "Aus hilft bei Klötzchen, grünem Flackern oder Standbild bei Ton. Kostet Rechenzeit und Akku. Gilt ab dem nächsten Titel, nur wo VLC spielt."
        )
            .font(.footnote)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .accessibilityElement(children: .combine)
    }

    private var deinterlacePicker: some View {
        Picker("Halbbild-Glättung", selection: $deinterlaceRaw) {
            ForEach(DeinterlaceSetting.allCases) { setting in
                Text(Self.label(for: setting)).tag(setting.rawValue)
            }
        }
        .accessibilityLabel(Text("Halbbild-Glättung auswählen"))
    }

    private var deinterlaceHint: some View {
        Text(
            "Automatisch glättet nur gekennzeichnetes Halbbild-Material. Immer aus bei unnötig weichem Bild, immer an bei Kämmen an Bewegungskanten."
        )
            .font(.footnote)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .accessibilityElement(children: .combine)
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

    #if os(iOS)
    /// B-779 / B-815: Der Schalter ist auf iPhone und Duo sichtbar, auch bei geöffnetem
    /// Innen-Display. Auf dem iPad entfällt er (B-802). Die Drehung selbst bleibt bei der
    /// Falte aus.
    ///
    /// **Der Hilfetext nennt die Ausrichtungssperre ausdrücklich**, und das ist der ganze Grund
    /// für den Schalter: Die Drehung setzt sich über sie hinweg. Wer sie eingeschaltet hat, hat
    /// sich gegen Drehen entschieden — dass eine App das übergeht, muss man vorher lesen können,
    /// nicht im Player erleben. Ab Werk aus.
    @ViewBuilder
    private var autoRotateToggle: some View {
        if AppOrientationLock.shouldShowAutoRotateSetting(idiom: UIDevice.current.userInterfaceIdiom) {
            Toggle("Player im Querformat öffnen", isOn: $autoRotatesToLandscape)
                .accessibilityHint(Text(autoRotateHint))
        }
    }

    private var autoRotateHint: LocalizedStringKey {
        "Dreht beim Start ins Querformat, auch gegen die Ausrichtungssperre. Bei teilweise gefaltetem Gerät bleibt die Drehung aus."
    }
    #endif

    /// B-671: Drei Stufen in Alltagssprache — „Puffer" und Millisekunden sagen niemandem etwas,
    /// „Schneller Start" gegen „Stabil bei schwachem Netz" beschreibt die Wahl, die man trifft.
    ///
    /// **Bewusst NICHT segmentiert**: Der Erscheinungsbild-Picker daneben ist
    /// segmentiert, aber dort stehen „System / Hell / Dunkel" — drei kurze Wörter. „Stabil bei
    /// schwachem Netz" passt in kein Drittel einer iPhone-Zeile; es würde schon bei normaler
    /// Schriftgröße abgeschnitten und mit großer Dynamic Type unlesbar. Der Standard-Stil zeigt die
    /// Auswahl auf einer eigenen Seite und damit jede Beschriftung vollständig — ein Muster ohne
    /// Breitenannahme.
    private var bufferPicker: some View {
        Picker("Startverhalten", selection: $bufferLevelRaw) {
            ForEach(PlaybackBufferLevel.allCases) { level in
                Text(Self.label(for: level)).tag(level.rawValue)
            }
        }
        .accessibilityLabel(Text("Startverhalten auswählen"))
    }

    /// B-810: globale Tonspur-Vorgabe für Filme und Serien. Fehlt die Sprache im Stream, bleibt
    /// die Player-Wahl — deshalb „bevorzugt", nicht „erzwungen".
    private var preferredAudioLanguagePicker: some View {
        Picker("Bevorzugte Sprache", selection: $preferredAudioLanguageRaw) {
            ForEach(PreferredAudioLanguage.allCases) { language in
                Text(Self.label(for: language)).tag(language.rawValue)
            }
        }
        .accessibilityLabel(Text("Bevorzugte Tonspur-Sprache auswählen"))
    }

    private var preferredAudioLanguageHint: some View {
        Text(
            "Wählt bei Film und Serie die passende Tonspur, wenn der Stream sie anbietet. Fehlt sie, ändert sich nichts. Gilt ab dem nächsten Titel und nur dort, wo VLC abspielt."
        )
            .font(.footnote)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .accessibilityElement(children: .combine)
    }

    /// **Der Hilfetext nennt beide Grenzen, nicht die Technik** (B-671): Die Größe geht in den
    /// Aufbau des Players und ist damit nur beim Start wählbar — ohne diesen Satz wirkt die
    /// Einstellung kaputt, man stellt um und im laufenden Film ändert sich nichts.
    ///
    /// **Und sie gilt nicht überall**: Der Wert wird ausschließlich vom VLC-Weg
    /// gelesen. Steht der Schalter darüber auf „nativen Player nutzen", laufen die dafür geeigneten
    /// Titel am Wert vorbei — wer dort „stabil" wählt und denselben Titel erneut startet, sähe
    /// keinerlei Wirkung und hielte die Einstellung für kaputt. Der zweite Satz nennt diese Grenze
    /// in der Sprache des Schalters darüber, nicht in Engine-Namen.
    private var bufferHint: some View {
        Text("Mehr Vorlauf überbrückt Aussetzer bei schwachem Netz, startet dafür später. Gilt ab dem nächsten Titel und nur dort, wo VLC abspielt.")
            .font(.footnote)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .accessibilityElement(children: .combine)
    }

    /// Liegt hier und nicht am Modell: `IPTVModels` ist bewusst SwiftUI-frei, und die
    /// Bedienoberflächen tragen ihre Texte in diesem Projekt ohnehin selbst (wie die Schalter oben).
    static func label(for level: PlaybackBufferLevel) -> LocalizedStringKey {
        switch level {
        case .fastStart: "Schneller Start"
        case .standard: "Standard"
        case .stable: "Stabil bei schwachem Netz"
        }
    }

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

    /// B-675: Erscheint nur, solange der Schalter an ist — dann ist der Hinweis nützlich, sonst
    /// wäre er Rauschen über einem Fall, den es gar nicht gibt.
    ///
    /// **Warum als Vermutung formuliert:** Ob iCloud Privat-Relay aktiv ist, lässt sich von einer
    /// App nicht zuverlässig feststellen. Belegt ist nur der Zusammenhang (B-661): Bei aktivem
    /// Relay laufen Stream-Adressen über Apples Server, und Anbieter, die Konten an die IP binden,
    /// weisen die Wiedergabe ab. Das Symptom steht deshalb VOR der möglichen Ursache — so liest es
    /// genau, wer es gerade erlebt, und niemand sonst hält es für eine Fehlermeldung.
    private var relayHint: some View {
        Label {
            Text("Startet danach kein Film mehr, kann iCloud Privat-Relay der Grund sein — es leitet die Verbindung um, und manche Anbieter sperren das.")
                .font(.footnote)
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        } icon: {
            Image(systemName: "info.circle")
                .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        }
        // Ein Hinweis, kein Bedienelement: VoiceOver liest ihn als Teil der Sektion vor, statt ihn
        // als eigenes Ziel anzubieten.
        .accessibilityElement(children: .combine)
    }
}
