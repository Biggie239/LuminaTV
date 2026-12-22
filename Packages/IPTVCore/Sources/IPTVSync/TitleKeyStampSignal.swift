import Foundation
import IPTVModels

// B-908: Der Abschluss der Titelkennungs-Reparatur ist ein **Signal mit Gültigkeit**, kein bloßes „Quelle X ist fertig“.
// Es trägt die Reset-Epoche (`ActivityQuiesce`) und die Fenster-Epoche der Quelle (`ImportActivityRegistry.windowEpoch`: nur `begin`/`end`, nie die Reservierung der App) von dem Augenblick, in dem es
// entstand. Die App prüft beides **an ihrer eigenen Schreibstelle** (`isCurrent`), nicht nur der Koordinator an seiner: Zwischen den
// beiden liegt ein Sprung auf den Hauptakteur, in dem ein Import oder ein Reset beginnen kann.

/// Der Abschluss einer Titelkennungs-Reparatur (mindestens ein Stempel gespeichert) mit der Gültigkeit seines Entstehungsaugenblicks.
public struct TitleKeyStampSignal: Sendable {
    public let sourceID: UUID
    private let quiesce: ActivityQuiesce
    private let resetEpoch: UInt64
    private let windowEpoch: Int

    /// Das Signal von jetzt: Reset-Epoche und Import-Epoche der Quelle werden hier festgehalten.
    static func now(sourceID: UUID, quiesce: ActivityQuiesce = .current) -> TitleKeyStampSignal {
        TitleKeyStampSignal(
            sourceID: sourceID, quiesce: quiesce, resetEpoch: quiesce.epoch,
            windowEpoch: ImportActivityRegistry.shared.windowEpoch(sourceID: sourceID)
        )
    }

    private init(sourceID: UUID, quiesce: ActivityQuiesce, resetEpoch: UInt64, windowEpoch: Int) {
        self.sourceID = sourceID
        self.quiesce = quiesce
        self.resetEpoch = resetEpoch
        self.windowEpoch = windowEpoch
    }

    /// Wirkt das Signal noch? Nur wenn seit seiner Entstehung weder ein Reset noch ein Importfenster dieser Quelle begann oder endete und
    /// gerade keiner läuft. Ein Signal, das hier scheitert, ändert nichts: Nach einem Import meldet der Koordinator (`endImport`) neu.
    public var isCurrent: Bool {
        quiesce.blockReason == nil && quiesce.epoch == resetEpoch && ImportActivityRegistry.shared.isWindowQuiet(sourceID: sourceID, since: windowEpoch)
    }
}
