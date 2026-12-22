import Foundation
import Observation
import IPTVDesignSystem

/// Hält die Würfelzahl der Hero-Bühne für eine Sitzung (B-497).
///
/// Der Seed entsteht beim Kaltstart und bleibt liegen, bis die App lange genug im Hintergrund
/// war. Bewusst NICHT pro Bildaufbau neu: Sonst mischte die Bühne bei jeder Datenänderung neu
/// und zöge dem Nutzer den Titel unter dem Finger weg — die Unruhe, die B-481 beseitigt hat.
///
/// Der Seed wird nicht persistiert: Ein Kaltstart SOLL eine neue Bühne zeigen.
@MainActor
@Observable
final class HeroSessionSeedStore {
    private(set) var seed: UInt64
    private var backgroundedAt: Date?

    init(seed: UInt64 = UInt64.random(in: .min ... .max)) {
        self.seed = seed
    }

    /// App geht in den Hintergrund — Zeitpunkt merken.
    func markBackgrounded(now: Date = Date()) {
        backgroundedAt = now
    }

    /// App kommt nach vorn. Würfelt nur neu, wenn die Pause lang genug war.
    func markActive(now: Date = Date()) {
        defer { backgroundedAt = nil }
        guard HeroSessionRefresh.shouldReseed(backgroundedAt: backgroundedAt, now: now) else { return }
        seed = UInt64.random(in: .min ... .max)
    }
}
