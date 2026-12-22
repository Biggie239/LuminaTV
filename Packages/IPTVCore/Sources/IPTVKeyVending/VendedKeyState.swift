import Foundation

/// Gerätelokaler Merkzettel des Abhol-Wegs: welche Attest-Kennung diese
/// Installation benutzt, wann zuletzt erfolgreich abgeholt wurde und wie lange
/// das gelten sollte.
///
/// Kein Geheimnis — der Schlüssel selbst liegt im Schlüsselbund. Hier steht nur,
/// was für die Frage „muss ich nochmal?" nötig ist.
public struct VendedKeyState: Sendable, Equatable {
    /// Die Attest-Kennung dieser Installation beim Ausliefer-Dienst. **Der Name `tmdbVendAttestKeyID`
    /// bleibt** (B-822 PR 6, B-902 Plan 6.2): Der Wert liegt auf Geräten, die von 1.1 bis 1.4 kommen,
    /// unter genau diesem Schlüssel, und die Sperre des Dienstes hängt an ihm. Ein neuer Name ließe
    /// jedes aktualisierte Gerät sich ohne Not neu bescheinigen.
    public static let attestKeyIDDefaultsKey = "tmdbVendAttestKeyID"

    /// Die Ablageplätze in `UserDefaults`. Jedes Geheimnis hat seinen eigenen „Wann zuletzt geholt,
    /// wie lange frisch". In 2.0 gibt es genau eines, den TMDB-Schlüssel (Invariante I4).
    struct Keys: Sendable, Equatable {
        let attestKeyID: String
        let fetchedAt: String
        let expiresIn: String

        /// TMDB-Schlüssel für 2.0 (B-902). **Neue Namen:** `tmdbVendFetchedAt`/`tmdbVendExpiresIn`
        /// gehören 1.1 und stehen in `LegacyTMDBKeychain.legacyDefaultsKeys` — ein 1.4-Build löschte
        /// sie bei jedem Start. Die Attest-Kennung ist die der Installation (siehe oben).
        static let tmdb = Keys(
            attestKeyID: VendedKeyState.attestKeyIDDefaultsKey,
            fetchedAt: "tmdbKeyVendFetchedAt",
            expiresIn: "tmdbKeyVendExpiresIn"
        )

        /// Alle Namen, die dieser Abholweg in `UserDefaults` beschreibt — Grundlage des Tests, dass
        /// keine Aufräumliste sie trifft.
        static var allTMDBNames: [String] { [tmdb.attestKeyID, tmdb.fetchedAt, tmdb.expiresIn] }
    }

    public var attestKeyID: String?
    public var fetchedAt: Date?
    public var expiresIn: TimeInterval

    public init(attestKeyID: String? = nil, fetchedAt: Date? = nil, expiresIn: TimeInterval = 0) {
        self.attestKeyID = attestKeyID
        self.fetchedAt = fetchedAt
        self.expiresIn = expiresIn
    }

    public static func load(from defaults: UserDefaults) -> VendedKeyState {
        load(from: defaults, keys: .tmdb)
    }

    static func load(from defaults: UserDefaults, keys: Keys) -> VendedKeyState {
        let stamp = defaults.object(forKey: keys.fetchedAt) as? Double
        return VendedKeyState(
            attestKeyID: defaults.string(forKey: keys.attestKeyID),
            fetchedAt: stamp.map { Date(timeIntervalSince1970: $0) },
            expiresIn: defaults.double(forKey: keys.expiresIn)
        )
    }

    public func save(to defaults: UserDefaults) {
        save(to: defaults, keys: .tmdb)
    }

    func save(to defaults: UserDefaults, keys: Keys) {
        defaults.set(attestKeyID, forKey: keys.attestKeyID)
        defaults.set(fetchedAt?.timeIntervalSince1970, forKey: keys.fetchedAt)
        defaults.set(expiresIn, forKey: keys.expiresIn)
    }

    /// Muss neu abgeholt werden?
    ///
    /// Zwei Fälle jenseits des offensichtlichen Ablaufs:
    ///
    /// - **Kein Schlüssel hinterlegt** — dann natürlich ja, unabhängig von allem.
    /// - **Der Zeitstempel liegt in der Zukunft.** Das heißt nicht „noch lange
    ///   gültig", sondern dass die Uhr des Geräts zurückgestellt wurde. Ohne
    ///   diesen Fall bliebe ein Schlüssel unter Umständen für immer „frisch".
    public func needsRefresh(hasKey: Bool, now: Date) -> Bool {
        guard hasKey else { return true }
        guard let fetchedAt else { return true }
        if fetchedAt > now { return true }
        return now.timeIntervalSince(fetchedAt) >= expiresIn
    }
}
