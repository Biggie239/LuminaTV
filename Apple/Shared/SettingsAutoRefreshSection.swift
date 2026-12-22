import SwiftUI
import IPTVDesignSystem
import IPTVModels

/// „Automatische Aktualisierung"-Sektion der iOS-Einstellungen (B-773/B-774) — eigene Section
/// direkt hinter der Quellenverwaltung, weil die Schwelle unmittelbar an die dort verwaltete
/// aktive Quelle gebunden ist (Plan §3.3). Ab Werk **aus** (Entscheidung k): Kein Nutzer bekommt
/// nach dem Update ein Vollbild, das er nicht bestellt hat.
struct SettingsAutoRefreshSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(AutoRefreshSetting.key) private var thresholdRaw = AutoRefreshThreshold.default.rawValue

    var body: some View {
        Section("Automatische Aktualisierung") {
            thresholdPicker
            footnote
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }

    /// **Bewusst NICHT segmentiert** — dieselbe Begründung wie beim Startverhalten
    /// (`SettingsPlaybackSection.bufferPicker`): „24 Stunden" u. Ä. passt in kein Fünftel einer
    /// iPhone-Zeile und würde bei großer Schrift abgeschnitten. Der Standard-Stil zeigt die Wahl
    /// auf einer eigenen Seite und damit jede Beschriftung vollständig.
    private var thresholdPicker: some View {
        Picker("Automatisch aktualisieren nach", selection: $thresholdRaw) {
            ForEach(AutoRefreshThreshold.allCases) { threshold in
                Text(Self.label(for: threshold)).tag(threshold.rawValue)
            }
        }
        .accessibilityLabel(Text("Automatisch aktualisieren nach auswählen"))
    }

    /// Wortlaut ist Teil der Produktentscheidung (Plan §3.3) — identisch auf iOS und tvOS.
    private var footnote: some View {
        Text(
            "Fragt beim Öffnen der App und beim Quellenwechsel, ob die aktive Quelle aktualisiert werden soll, wenn sie älter ist als die gewählte Zeit. Nur im WLAN."
        )
        .font(.footnote)
        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        .accessibilityElement(children: .combine)
    }

    /// Liegt hier und nicht am Modell: `IPTVModels` ist bewusst SwiftUI-frei. Dieselben Texte
    /// verwendet `TVSettingsSourcesPane.label(for:)` — bewusst dupliziert wie bei den anderen
    /// Wahl-Einstellungen dieses Projekts (`PlaybackBufferLevel`-Label auf beiden Plattformen).
    static func label(for threshold: AutoRefreshThreshold) -> LocalizedStringKey {
        switch threshold {
        case .off: "Aus"
        case .hours24: "24 Stunden"
        case .days2: "2 Tage"
        case .days4: "4 Tage"
        case .days7: "7 Tage"
        }
    }
}
