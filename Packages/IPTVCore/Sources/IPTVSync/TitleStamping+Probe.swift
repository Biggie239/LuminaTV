import Foundation
import SwiftData
import IPTVModels

// MARK: - Prüfnähte

extension TitleStamping {
    /// Stellen, an denen ein Test mitlesen oder eingreifen kann (nur Debug; im Release-Build tun sie nichts).
    enum Seam: Sendable, Equatable {
        case source, plan, rows, loaded(Int), directoryRead(Int), index, list, prepared, afterPlan, afterIndex, batchStarted
        case beforeSave, afterSave(Int)
    }

    /// `UserDefaults` ist nicht `Sendable`; im Produktionslauf ist es `standard`, in Tests ein privater Satz.
    struct UncheckedDefaults: @unchecked Sendable {
        let value: UserDefaults
    }

    #if DEBUG
    /// Prüfnähte (nur Tests, nur Debug; Produktionscode bindet sie nie): Haken zwischen den Schritten, Zählnaht der Lesungen
    /// und kleinere Deckel.
    struct Probe: Sendable {
        var limits: Limits?
        /// Ein privater Satz Defaults statt `UserDefaults.standard` (der Nutzerschalter).
        var defaults: UncheckedDefaults?
        /// Ersetzt die Lesung des Generationsmarkers in der Klammer des Belegs.
        var generationReader: ChannelFetch.GenerationReader?
        /// Haken nach der Ankerlesung, vor der zweiten Stempel-Lesung.
        var afterAnchor: (@Sendable () -> Void)?
        /// Haken unmittelbar nach der Lesung der Folgenliste (hier ändert ein Test die Liste „nach der Listenlesung“).
        var prepared: (@Sendable () -> Void)?
        var afterDirectoryRead: (@Sendable () -> Void)?
        var afterList: (@Sendable () -> Void)?
        /// Haken nach der Planphase, vor dem ersten Stapel.
        var afterPlan: (@Sendable () -> Void)?
        /// Haken nach jedem Bau des Index der Folgenlisten (außerhalb des Tors), vor dem nächsten Stapel.
        var afterIndex: (@Sendable () -> Void)?
        /// Wie lange der Stapel das Nutzerdatentor hielt (Messung, Plan 31.7).
        var gateHeld: (@Sendable (Duration) -> Void)?
        /// Haken bei jedem Beginn eines Stapels im Tor.
        var batchStarted: (@Sendable () -> Void)?
        /// Haken nach dem Zuweisen, unmittelbar vor dem Speichern (in der Katalog-Schreibklammer).
        var beforeSave: (@Sendable () -> Void)?
        /// Haken nach dem Speichern (Zahl der gestempelten Zeilen des Stapels).
        var afterSave: (@Sendable (Int) -> Void)?
        /// Zählnaht: jede Lesung von Quelle, Planseite, Zeilen, Folgenliste und jeder Bau des Index.
        var fetched: (@Sendable (Seam) -> Void)?

        @TaskLocal static var current: Probe?
    }

    static func seam(_ seam: Seam) {
        guard let probe = Probe.current else { return }
        switch seam {
        case .source, .plan, .rows, .loaded, .directoryRead, .index, .list: probe.fetched?(seam)
        case .prepared: probe.prepared?()
        case .afterPlan: probe.afterPlan?()
        case .afterIndex: probe.afterIndex?()
        case .batchStarted: probe.batchStarted?()
        case .beforeSave: probe.beforeSave?()
        case .afterSave(let stamped): probe.afterSave?(stamped)
        }
    }

    static var proofHooks: TitleProof.Hooks? {
        Probe.current.map {
            TitleProof.Hooks(generationReader: $0.generationReader, afterAnchor: $0.afterAnchor, afterList: $0.afterList,
                             afterDirectoryRead: $0.afterDirectoryRead)
        }
    }

    /// Beginn und Ende der Haltezeit des Nutzerdatentors (nur mit gesetztem Haken wird die Uhr gelesen).
    static func gateEntered() -> ContinuousClock.Instant? { Probe.current?.gateHeld == nil ? nil : .now }
    static func gateLeft(since start: ContinuousClock.Instant?) {
        if let start { Probe.current?.gateHeld?(start.duration(to: .now)) }
    }

    static var limits: Limits { Probe.current?.limits ?? Limits() }
    static var defaults: UncheckedDefaults { Probe.current?.defaults ?? UncheckedDefaults(value: .standard) }
    #else
    static func seam(_ seam: Seam) {}
    static var proofHooks: TitleProof.Hooks? { nil }
    static func gateEntered() -> ContinuousClock.Instant? { nil }
    static func gateLeft(since start: ContinuousClock.Instant?) {}
    static var limits: Limits { Limits() }
    static var defaults: UncheckedDefaults { UncheckedDefaults(value: .standard) }
    #endif
}
