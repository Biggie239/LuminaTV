import SwiftUI
import SwiftData
import IPTVModels
import IPTVDesignSystem
import IPTVSync

/// B-892: Texte zur Abo-Laufzeit laut Anbieter. Nur hier formuliert, damit Einstellungen und
/// Quellen-Details dieselben Sätze tragen. Auf der Startseite steht dazu nichts (Nutzerentscheid 2026-12-21).
enum SubscriptionExpiryText {
    /// Einstellungszeile: „Laut Anbieter gültig bis …" bzw. nach dem Ablauf „… abgelaufen am …".
    /// Das Datum ist der letzte gültige Tag (`SubscriptionStatus.lastValidMoment`).
    static func settingsLine(_ status: SubscriptionStatus, now: Date) -> String {
        if status.expiresAt <= now {
            let date = status.expiresAt.formatted(date: .long, time: .omitted)
            return String(localized: "Laut Anbieter abgelaufen am \(String(date))")
        }
        let date = status.lastValidMoment.formatted(date: .long, time: .omitted)
        return String(localized: "Laut Anbieter gültig bis \(String(date))")
    }

    static var trialLabel: String { String(localized: "Testzugang") }
}

/// Zeile „Laut Anbieter gültig bis …" (Einstellungen, Quellen-Details). Symbol plus Text, damit
/// der Ablauf nicht nur über Farbe erkennbar ist.
struct SubscriptionExpiryLine: View {
    let status: SubscriptionStatus
    var font: Font = .caption2

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        // Zeitabhängig: einmal pro Minute neu, damit der Wechsel auf „abgelaufen" ohne Neustart
        // erscheint. Kein Sekundentakt — die Zeile zeigt nur ein Datum.
        TimelineView(.everyMinute) { context in
            let expired = status.isExpired(at: context.date)
            // Kein `Label`: Im `Form` rückt die Zeile sonst in die breite Symbolspalte ein.
            HStack(alignment: .firstTextBaseline, spacing: Spacing.s4) {
                Image(systemName: expired ? "exclamationmark.triangle" : "calendar")
                    .foregroundStyle(expired ? DesignTokens.statusRed(for: colorScheme) : DesignTokens.secondaryText(for: colorScheme))
                    .accessibilityHidden(true)
                Text(SubscriptionExpiryText.settingsLine(status, now: context.date))
            }
            .font(font)
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
        }
    }
}

/// Etikett „Testzugang" (Quellen-Details).
struct SubscriptionTrialBadge: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(SubscriptionExpiryText.trialLabel)
            .font(TextRole.mini.font.weight(.semibold))
            .foregroundStyle(DesignTokens.secondaryText(for: colorScheme))
            .padding(.horizontal, Spacing.s8)
            .padding(.vertical, Spacing.s4)
            .background(Capsule().fill(DesignTokens.chipFill(for: colorScheme)))
    }
}

/// Leitet die Laufzeit aus den schon beobachteten `CachedSourceMeta`-Zeilen einer Quelle ab
/// (B-892). Erwartet die Zeilen absteigend nach `lastRefreshedAt` — der neueste Datensatz gewinnt
/// auch bei historischen Duplikaten, Muster `SourceRow`.
enum SubscriptionMetaLookup {
    static func status(kind: SourceKind, metas: [CachedSourceMeta]) -> SubscriptionStatus? {
        guard let meta = metas.first else { return nil }
        return SubscriptionStatus(
            kind: kind, expiresAt: meta.subscriptionExpiresAt, isTrial: meta.subscriptionIsTrial
        )
    }

    static func showsTrial(kind: SourceKind, metas: [CachedSourceMeta]) -> Bool {
        SubscriptionTrialLabel.shows(kind: kind, isTrial: metas.first?.subscriptionIsTrial ?? false)
    }
}
