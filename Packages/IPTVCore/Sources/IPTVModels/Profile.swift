import Foundation
import SwiftData

/// DEPRECATED (B-440 „Quelle = Space", PR #66): Profile sind durch die aktive Quelle abgelöst.
/// Diese Entität wird NICHT mehr geschrieben oder gelesen (kein `ProfileRepository`, keine Profil-
/// UI mehr). Sie bleibt AUSSCHLIESSLICH in `ModelContainerFactory.syncedTypes`, damit das CloudKit-
/// synchronisierte Schema gegenüber Bestands-Stores (aus der Profil-Ära) UNVERÄNDERT bleibt — ein
/// Entfernen wäre eine nicht-additive Schema-Änderung und könnte den App-Start auf Bestandsgeräten
/// brechen bzw. CloudKit-Records verwaisen (gleiche Begründung wie das
/// beibehaltene `Source.lastRefreshedAt`, Regel 5: CloudKit erlaubt nur additive Änderungen).
@Model
public final class Profile {
    public var id: UUID = UUID()
    public var name: String = ""
    public var isKidsProfile: Bool = false
    public var pinRef: UUID?               // optionaler Keychain-Verweis für PIN

    public init(name: String, isKidsProfile: Bool = false, pinRef: UUID? = nil) {
        self.name = name
        self.isKidsProfile = isKidsProfile
        self.pinRef = pinRef
    }
}
