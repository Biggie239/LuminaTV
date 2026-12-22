import SwiftUI
import IPTVDesignSystem
import IPTVSync

/// iCloud-Bereich der Einstellungen (B-729): Schalter, Kontostatus und — nur wenn wirklich
/// beobachtet — der letzte erfolgreiche Abgleich. Keine erfundene Uhrzeit.
///
/// **Hier steht bewusst kein „Jetzt syncen" (B-755, Nutzerentscheid 2026-09-01).** Von B-748 bis
/// zum 1. September 2026 gab es an dieser Stelle einen Knopf. Er schrieb einen **wertgleichen**
/// Text zurück, damit der Store eine Änderung verzeichnet — der Spiegel vergleicht aber die
/// Feldwerte, fand sie zeichengleich und hatte nichts hochzuladen. Am Apple TV belegt: zwei
/// Drücke erzeugten in der CloudKit-Konsole keinen einzigen Eintrag, während eine echte Änderung
/// im selben Zeitraum binnen einer Minute als `RecordSave` durchging. Erzwingen lässt sich ein
/// Abgleich ohnehin nicht — `NSPersistentCloudKitContainer` kennt kein `sync()`, `refresh()`
/// oder `export()`. Die ehrliche Auskunft ist deshalb die Zeile „Letzter Abgleich" unten: Sie
/// stammt aus den Ereignissen, die der Spiegel wirklich meldet.
///
/// Der Kontostatus wird eine Ebene höher in `SettingsICloudAndDataPage` aufgefrischt — nicht, weil ein
/// `.task` an einer `Section` nachweislich falsch liefe (der Nachbar
/// `SettingsAppearanceSection` macht genau das), sondern weil derselbe Wert auf der Apple TV
/// auch neben JEDEM anderen Bereich steht. Der Besitzer der Frage ist der Bildschirm, nicht
/// einer seiner Abschnitte.
///
/// **Zwei Werte, die auseinanderlaufen dürfen:** Der Schalter zeigt den *gewünschten* Zustand,
/// alles darunter beschreibt den *wirksamen* — den, mit dem dieser Prozess läuft. Solange sich
/// beide unterscheiden, steht der Neustart-Hinweis darunter. Ohne diese Trennung behauptete die
/// Fußzeile einen Zustand, den die App erst nach einem Neustart hat.
struct SettingsiCloudSection: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(CloudKitSyncStatusStore.self) private var syncStatus
    /// Nur zum Lesen und Beobachten: Geschrieben wird über `CloudKitSyncPreference`, weil der
    /// Schlüssel in der Domain liegt, die ein laufender Reset räumt (`ResetGate`).
    @AppStorage(CloudKitSyncPreference.syncDisabledKey) private var syncDisabled = false

    /// Der wirksame Modus. Steht für die Dauer des Prozesses fest.
    private var activeSyncEnabled: Bool { CloudKitSyncPreference.shared.activeSyncEnabled() }

    private var syncEnabled: Binding<Bool> {
        Binding(
            get: { !syncDisabled },
            set: { CloudKitSyncPreference.shared.setSyncEnabled($0) }
        )
    }

    var body: some View {
        // `syncDisabled` wird hier gelesen, damit SwiftUI die Abhängigkeit registriert und der
        // Abschnitt beim Umlegen wirklich neu zeichnet — in der Binding-Closure allein geschähe
        // das erst beim nächsten Anlass.
        //
        // Der gewünschte Wert kommt aus `@AppStorage`, der wirksame aus dem eingefrorenen Modus.
        // Schaltet der Nutzer zurück, verschwindet der Hinweis von selbst — es steht dann keine
        // Umstellung mehr aus.
        let gewuenscht = !syncDisabled
        let umstellungSteht = gewuenscht != activeSyncEnabled

        Section {
            Toggle("iCloud-Abgleich", isOn: syncEnabled)
                .accessibilityHint(Text("Gilt nur für dieses Gerät und wirkt beim nächsten Start."))

            LabeledContent("Konto") {
                Text(accountLabel)
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint(Text("Status des iCloud-Kontos auf diesem Gerät."))

            // Eine stehengebliebene Uhrzeit neben einem ausgeschalteten Abgleich läse sich als
            // laufender Abgleich. Der abgelegte Wert bleibt unangetastet und erscheint wieder,
            // sobald der Abgleich läuft.
            if activeSyncEnabled, let date = syncStatus.visibleLastSuccessfulSyncAt {
                LabeledContent("Letzter Abgleich") {
                    Text(date, format: Self.lastSyncFormat)
                }
                .accessibilityElement(children: .combine)
                .accessibilityHint(Text("Zeitpunkt des letzten erfolgreichen Abgleichs auf diesem Gerät."))
            }
        } header: {
            Text("iCloud")
        } footer: {
            VStack(alignment: .leading, spacing: Spacing.s8) {
                Text(CloudKitAccountStatusText.footer(for: syncStatus.accountStatus, syncEnabled: activeSyncEnabled))
                // Der Zugangs-Satz gilt nur dort, wo der Schlüsselbund überhaupt synchronisiert;
                // auf der Apple TV bleiben Zugänge gerätelokal (B-517). Diese Datei liegt in
                // `Shared` und wird auch für tvOS übersetzt, obwohl dort `TVSettingsSplitView`
                // der sichtbare Weg ist.
                #if os(iOS)
                Text("Dieser Schalter gilt nur für dieses Gerät. Gespeicherte Zugänge synchronisieren über den iCloud-Schlüsselbund unabhängig davon.")
                #else
                Text("Dieser Schalter gilt nur für dieses Gerät.")
                #endif
                if umstellungSteht {
                    Text("Die Änderung wird beim nächsten Start von LuminaTV übernommen.")
                }
            }
        }
        .listRowBackground(DesignTokens.elevatedBackground(for: colorScheme))
    }

    private var accountLabel: LocalizedStringKey {
        CloudKitAccountStatusText.label(for: syncStatus.accountStatus)
    }

    private static let lastSyncFormat = Date.FormatStyle(date: .abbreviated, time: .shortened)
}
