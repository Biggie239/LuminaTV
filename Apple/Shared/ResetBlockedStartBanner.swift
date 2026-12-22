import SwiftUI
import IPTVDesignSystem
import IPTVModels

/// B-728, Plan 3.7: `ImportFlowController.lastStartRefusal` und
/// `SourceSwitchCoordinator.lastStartRefusal` sind `@Observable`, wurden bisher aber nirgends
/// angezeigt — ein blockierter Import/Quellenwechsel während eines laufenden oder unvollständigen
/// Resets verweigerte bisher still. Kleinste ehrliche Form: ein Hinweis an den betroffenen
/// Startpunkten, der auf den Reset-Bereich der Einstellungen verweist.
struct ResetBlockedStartBanner: View {
    let reason: ActivityQuiesceReason

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Label {
            Text(ActivityQuiesceReasonText.key(for: reason))
        } icon: {
            Image(systemName: "exclamationmark.triangle")
        }
        .font(.footnote)
        .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        .accessibilityElement(children: .combine)
    }
}

/// Gemeinsamer Satz zu `ActivityQuiesceReason` (B-738) — bisher lebte dieser Text nur hier im
/// Banner. `UserFacingErrorText.message(for:)` kennt `ActivityQuiesced` nicht (ADR 0002: nur
/// `domain`/`code` sind strukturell gefahrlos) und zeigte deshalb „fremder Bereich <Zahl>" an,
/// wenn ein Aufrufer wie `ImportFlowController+Progress.errorMessage(for:)` oder
/// `SourceFormLogic.errorDescription(for:)` einen `ActivityQuiesced`-Fehler ungeprüft durchreichte
/// — technisch korrekt sanitisiert, aber für den Nutzer unverständlich, während der Banner direkt
/// daneben den richtigen Satz kennt.
///
/// Zwei Formen desselben Literals: Der Banner braucht `LocalizedStringKey` (SwiftUI-`Text`), die
/// Fehler-Formatter geben `String` zurück (`UserFacingErrorText.message(for:)`-Aufrufer tun das
/// überall so). Beide Funktionen tragen deshalb wortgleiche Fälle, damit an keiner der beiden
/// Stellen der Satz auseinanderlaufen kann.
/// **Die beiden Sätze stehen bewusst zweimal** (abgewogen und behalten).
/// Eine gemeinsame Konstante wäre kürzer, aber die Lokalisierungsprüfung findet
/// ausschließlich GESCHRIEBENE Literale — ein zur Laufzeit gebauter Schlüssel fiele aus der
/// Prüfung, und dieser blinde Fleck hat im Projekt schon einmal einen falschen Schlüssel
/// durchgelassen. Beide Formen werden gebraucht: das Banner nimmt `LocalizedStringKey`, die
/// Fehler-Formatierer brauchen einen fertigen `String`. Wer hier einen Satz ändert, ändert beide —
/// und die Prüfung schlägt an, wenn eine Fassung in den Tabellen fehlt.
enum ActivityQuiesceReasonText {
    static func key(for reason: ActivityQuiesceReason) -> LocalizedStringKey {
        switch reason {
        case .resetInProgress:
            "Ein Zurücksetzen läuft gerade. Weitere Änderungen sind erst danach wieder möglich."
        case .resetIncomplete:
            "Ein Zurücksetzen ist unvollständig. Setze es unter „Lokal löschen“ in den Einstellungen fort oder gib es dort auf."
        }
    }

    static func string(for reason: ActivityQuiesceReason) -> String {
        switch reason {
        case .resetInProgress:
            String(localized: "Ein Zurücksetzen läuft gerade. Weitere Änderungen sind erst danach wieder möglich.")
        case .resetIncomplete:
            String(localized: "Ein Zurücksetzen ist unvollständig. Setze es unter „Lokal löschen“ in den Einstellungen fort oder gib es dort auf.")
        }
    }
}
