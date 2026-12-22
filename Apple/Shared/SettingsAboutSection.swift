import SwiftUI
import IPTVDesignSystem
import IPTVMetadata

/// App-Store-relevante Links und Versionsanzeige (B-514). Die Zeilen öffnen die URL im Browser.
///
/// **Nur iOS/iPadOS zeigt diese Section überhaupt** (`SettingsView` samt Unterseiten liegt nur im iOS-Zweig von
/// `AppRootView+Stacks.swift`; tvOS nutzt `TVSettingsSplitView` → `TVSettingsAboutPane` mit eigenen
/// QR-Karten). Der frühere tvOS-Zweig mit QR-Blatt ist entfernt (B-898 R10b-5b, Nutzerentscheid E2).
struct SettingsAboutSection: View {
    /// B-789: Einstieg in die rechtlichen Hinweise. Das Ziel hängt am `Form` von `SettingsAboutPage`
    /// und NICHT hier — ein `.navigationDestination` innerhalb einer lazy Section wird von
    /// SwiftUI zuverlässig ignoriert (B-412).
    @Binding var isShowingLegalNotices: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section {
            linkRow(
                title: "Datenschutz",
                urlString: LuminaTVWebLinks.privacy
            )
            linkRow(
                title: "Support",
                urlString: LuminaTVWebLinks.support
            )
            linkRow(
                title: "LuminaTV bewerten",
                urlString: LuminaTVWebLinks.appStoreReview,
                iOSHint: "Öffnet die Bewertung im App Store."
            )
            legalNoticesRow
            #if os(iOS)
            // B-769: nur hier — tvOS bekommt keinen Teilen-Dialog (kein Share-Sheet-System),
            // dort zeigt `TVSettingsAboutPane` stattdessen nur Anzahl/Datum (Nutzerentscheid
            // 2026-09-02).
            diagnosticsRow
            #endif
            LabeledContent("Version", value: appVersionLabel)
                .accessibilityElement(children: .combine)
        }
        // Keine Abschnittsüberschrift: Die Seite trägt „Über LuminaTV“ bereits als Titel im Inhalt (R7d); die
        // gleichlautende Überschrift darunter war doppelt (Nutzerentscheid 2026-12-05, R10a-2).
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }

    /// B-789: Führt auf die Seite „Rechtliches" IN der App (Danksagungen/Lizenzen,
    /// TMDB-Hinweis, Nutzungsbedingungen, Datenschutz, Impressum) — anders als die beiden
    /// Zeilen darüber kein Weblink.
    private var legalNoticesRow: some View {
        Button {
            isShowingLegalNotices = true
        } label: {
            SettingsActionRowLabel(title: LegalNoticesText.entryRowTitle, trailingSymbol: "chevron.right")
        }
        .leinwandFocusableButtonStyle()
        .settingsActionRowInsets()
        .accessibilityHint(Text(LegalNoticesText.entryRowHint))
    }

    /// `iOSHint` ersetzt den Browser-Hinweis, wenn das Ziel keine Webseite ist (App Store).
    private func linkRow(
        title: LocalizedStringKey, urlString: String, iOSHint: LocalizedStringKey? = nil
    ) -> some View {
        Button {
            openLegalLink(urlString: urlString)
        } label: {
            SettingsActionRowLabel(title: title, trailingSymbol: trailingGlyph)
        }
        .leinwandFocusableButtonStyle()
        .settingsActionRowInsets()
        .accessibilityHint(Text(hint(iOSOverride: iOSHint)))
    }

    private func hint(iOSOverride: LocalizedStringKey?) -> LocalizedStringKey {
        iOSOverride ?? accessibilityHint
    }

    private func openLegalLink(urlString: String) {
        guard let url = URL(string: urlString) else { return }
        openURL(url)
    }

    private var trailingGlyph: String {
        "arrow.up.right"
    }

    private var accessibilityHint: LocalizedStringKey {
        "Öffnet die Seite im Browser."
    }

    /// B-525 Task 4: Herleitung nach `Apple/Shared/AppVersionLabel.swift` ausgelagert (geteilt mit
    /// `TVSettingsAboutPane` auf tvOS) — Verhalten unverändert, nur die Implementierung sitzt jetzt
    /// an einer Stelle.
    private var appVersionLabel: String {
        AppVersionLabel.current()
    }

    #if os(iOS)
    /// B-769: „Diagnoseberichte teilen" — `ShareLink` auf ein frisch gebautes Zip. Deaktiviert bei
    /// 0 Berichten; der Untertitel trägt denselben Zustand als Text, nicht nur über die Dimmung
    /// des deaktivierten Knopfs (Zustände nie ausschließlich über Farbe/Opazität).
    private var diagnosticsRow: some View {
        let summary = DiagnosticReportsSummary.current()
        return ShareLink(
            item: DiagnosticReportsArchive(),
            preview: SharePreview(diagnosticsExportFileName)
        ) {
            SettingsActionRowLabel(
                title: "Diagnoseberichte teilen",
                subtitle: diagnosticsSubtitle(summary),
                trailingSymbol: "square.and.arrow.up"
            )
        }
        .disabled(summary.count == 0)
        .leinwandFocusableButtonStyle()
        .settingsActionRowInsets()
        .accessibilityHint(Text("Öffnet den Teilen-Dialog mit den gesammelten Diagnoseberichten als Zip-Datei."))
    }

    /// Reiner Dateiname, bewusst NICHT lokalisiert — dieselbe Zeichenkette wie
    /// `DiagnosticReportStore.exportZipURL` sie tatsächlich schreibt (Konsistenz zwischen
    /// Vorschau-Titel und realer Datei ist hier wichtiger als eine Übersetzung).
    private var diagnosticsExportFileName: String {
        "LuminaTV-Diagnose.zip"
    }

    private func diagnosticsSubtitle(_ summary: DiagnosticReportsSummary) -> String {
        guard summary.count > 0, let latest = summary.latestDate else {
            return String(localized: "Keine Berichte vorhanden")
        }
        return String(
            localized: "\(String(CountedText.reports(summary.count))), zuletzt \(latest.formatted(date: .abbreviated, time: .shortened))"
        )
    }
    #endif
}

enum LuminaTVWebLinks {
    static let privacy = "https://www.buildingvibes.de/de/projects/luminatv/privacy"
    static let support = "https://www.buildingvibes.de/de/projects/luminatv/support"
    /// Vollständige Anbieterkennzeichnung (§ 5 DDG) — die App selbst nennt keine Anschrift mehr.
    static let imprint = "https://www.buildingvibes.de/de/impressum"
    /// Bewertungsseite im App Store (App-ID 6791659238, Universal-Kauf). `action=write-review`
    /// öffnet auf iPhone/iPad direkt das Bewertungsfenster; auf der Apple TV führt der QR-Code
    /// dorthin (kein System-Browser, keine offizielle Schnittstelle zum App Store).
    static let appStoreReview = "https://apps.apple.com/app/id6791659238?action=write-review"
    /// B-789 / B-930 D2-5: Die LGPL verlangt neben dem Lizenztext auch den Weg zum Quellcode
    /// der exakt eingebundenen Distribution (VLCKit 4.0.0-a26 per SwiftPM in `project.yml`).
    static let vlcKitSource = "https://github.com/videolan/vlckit/tree/4.0.0-a26"
    /// B-911: das öffentliche Repo mit dem Quellcode jeder Version. Die GPL verlangt den Weg zum Quellcode;
    /// auf der Seite steht deshalb auch die Adresse selbst (`sourceCodeDisplay`), nicht nur ein Knopf.
    static let sourceCode = "https://github.com/Biggie239/LuminaTV"
    static let sourceCodeDisplay = "github.com/Biggie239/LuminaTV"
    /// B-902 PR 7: Ziel der TMDB-Quellenangabe — dieselbe feste Adresse wie Adresszeile und QR-Code der Apple TV
    /// (`TMDBAttribution`), damit es keine zweite Schreibweise gibt.
    static let tmdb = TMDBAttribution.urlString
}
