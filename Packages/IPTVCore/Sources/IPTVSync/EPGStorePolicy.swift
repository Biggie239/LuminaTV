import Foundation

/// **Bestandsschutz des eigenen EPG-Bestands einer Playlist P** (B-905, Plan §4.4, Fehlerklasse C).
///
/// Rein und wiederholbar: Die Funktion sieht nur Werttypen und kennt weder Speicher noch Uhr. Sie
/// beantwortet für P drei Fragen — wird der Bestand gelesen, was darf ein Import schreiben, und darf
/// er geräumt werden (R1, R2). Die Auftragsprüfung (`EPGOrder.isStillValid`) nutzt die Spalte
/// „Import schreibt" für Aufträge mit dem Zweck `import` und die Räumregeln für `clear`.
///
/// E ist die übernommene Quelle zu P. „Ersatz sichtbar" heißt: E ist eingeschaltet, wirksam und hat
/// einen eigenen Marker (lokal, je Gerät).
///
/// | Anbieter-Schalter | Zustand von E | lesen | Import schreibt | räumen |
/// |---|---|---|---|---|
/// | Vorgabe | nicht übernommen | ja | Altweg wie heute | nein |
/// | Vorgabe | E gelöscht | ja | Anbieter-Feeds | nur R1 |
/// | Vorgabe | E aus | nein | nichts | nein |
/// | Vorgabe | E an, Ersatz nicht sichtbar | ja (Bestandsschutz) | nichts | nein |
/// | Vorgabe | E an, Ersatz sichtbar | nein | nichts | R2 |
/// | ausdrücklich an | beliebig | ja | Anbieter-Feeds (nicht übernommen: Altweg) | nur R1 |
/// | ausdrücklich aus | beliebig | nein | nichts | R2 |
///
/// **Ausnahme „Erst Quelle laden"** (Nutzerentscheid B-905 PR 4): Bei „ausdrücklich an" schreibt der
/// Import **nichts**, solange P Stellvertreter von E ist (`servesAsProxy`) und die geltende Adresse von E
/// auf diesem Gerät liegt — sonst überschriebe er die `custom`-Daten, die andere Playlists als E lesen.
/// Sobald E einen eigenen Marker hat, endet die Ausnahme von selbst. Fehlt die Adresse lokal, gilt die
/// Zeile wie oben.
enum EPGStorePolicy {
    /// Der Anbieter-Schalter von P, wie er laut `EPGSettings.fold` gilt.
    enum ProviderSwitch: Sendable, Equatable, CaseIterable {
        /// Keine `providerEnabled`-Zeile: Es gilt die Vorgabe (Plan §3.2).
        case unset
        case explicitOn
        case explicitOff
    }

    /// Der Zustand der übernommenen Quelle E zu P.
    enum Adoption: Sendable, Equatable {
        case notAdopted
        case deleted
        /// E ist ausgeschaltet.
        case disabled
        /// E ist eingeschaltet. `effective`: unter den ersten fünf; `hasOwnMarker`: E hat auf
        /// diesem Gerät einen eigenen Bestand mit Marker.
        case enabled(effective: Bool, hasOwnMarker: Bool)

        /// Ersatz sichtbar: eingeschaltet, wirksam und mit eigenem Marker.
        var replacementVisible: Bool {
            if case .enabled(effective: true, hasOwnMarker: true) = self { return true }
            return false
        }
    }

    /// Alles, was die Tabelle über P wissen muss — nur Werte.
    struct Facts: Sendable, Equatable {
        var provider: ProviderSwitch
        var adoption: Adoption
        /// P hat auf diesem Gerät einen Marker.
        var ownStoreHasMarker: Bool
        /// Die sichtbaren Daten von P haben die Herkunft `custom` (`epgOriginRaw`).
        var ownDataIsCustom: Bool
        /// Die geltende Adresse von E liegt **auf diesem Gerät** lokal vor (B-905 PR 4, Nutzerentscheid
        /// „Erst Quelle laden"). Nur der Import fragt das, und nur, solange P Stellvertreter ist; der
        /// Leseweg und die Räumregeln lesen es nie. Vorgabe `false`: unbekannt heißt „wie bisher".
        var replacementAddressIsLocal = false

        /// Heutiger Zustand jedes Nutzers: keine Änderungszeilen, nichts übernommen.
        static let untouched = Facts(
            provider: .unset, adoption: .notAdopted, ownStoreHasMarker: false, ownDataIsCustom: false
        )
    }

    /// Was ein Import in den eigenen Bestand schreiben darf.
    enum ImportWrite: Sendable, Equatable {
        /// Der heutige Weg, unverändert (Altfeld, Kopf, Ableitung).
        case legacyPath
        /// Nur die Anbieter-Feeds.
        case providerFeeds
        /// Nichts.
        case nothing
    }

    /// Welche Räumregel gilt.
    enum ClearRule: Sendable, Equatable, Hashable {
        case r1
        case r2
    }

    struct Decision: Sendable, Equatable {
        let read: Bool
        let importWrite: ImportWrite
        /// Die Spalte „räumen": R2 vor R1, sonst `nil`.
        let clear: ClearRule?
    }

    // MARK: - Die Tabelle

    /// Der Anbieter ist **wirksam** an: ausdrücklich gesetzt, sonst die Vorgabe — aus, solange eine
    /// nicht gelöschte übernommene Quelle existiert (`EPGSettings.providerIsEnabled`).
    static func providerIsEffectivelyOn(_ facts: Facts) -> Bool {
        switch facts.provider {
        case .explicitOn: return true
        case .explicitOff: return false
        case .unset:
            switch facts.adoption {
            case .notAdopted, .deleted: return true
            case .disabled, .enabled: return false
            }
        }
    }

    static func decide(_ facts: Facts) -> Decision {
        Decision(read: reads(facts), importWrite: importWrite(facts), clear: clearRule(facts))
    }

    static func reads(_ facts: Facts) -> Bool {
        switch facts.provider {
        case .explicitOn: return true
        case .explicitOff: return false
        case .unset:
            switch facts.adoption {
            case .notAdopted, .deleted: return true
            case .disabled: return false
            case .enabled: return !facts.adoption.replacementVisible
            }
        }
    }

    static func importWrite(_ facts: Facts) -> ImportWrite {
        switch facts.provider {
        case .explicitOff: return .nothing
        case .explicitOn:
            if facts.adoption == .notAdopted { return .legacyPath }
            return holdsForReplacement(facts) ? .nothing : .providerFeeds
        case .unset:
            switch facts.adoption {
            case .notAdopted: return .legacyPath
            case .deleted: return .providerFeeds
            case .disabled, .enabled: return .nothing
            }
        }
    }

    /// Die Spalte „räumen". Gelten beide Regeln (ausdrücklich aus und E gelöscht mit `custom`),
    /// steht R2 — die Wirkung ist dieselbe: Das Programm von P wird über den Leerpfad geräumt.
    static func clearRule(_ facts: Facts) -> ClearRule? {
        if r2Applies(facts) { return .r2 }
        if r1Applies(facts) { return .r1 }
        return nil
    }

    // MARK: - Räumregeln

    /// **R1:** P ist übernommen, E ist gelöscht, die sichtbaren Daten haben die Herkunft `custom`.
    /// Der Nutzer hat die Quelle gelöscht, ihre Daten gehen mit.
    static func r1Applies(_ facts: Facts) -> Bool {
        facts.adoption == .deleted && facts.ownDataIsCustom
    }

    /// **R2:** Der Anbieter ist wirksam aus, P dient keiner anderen Playlist als Stellvertreter,
    /// **und** (der Schalter steht ausdrücklich auf aus **oder** der Ersatz ist sichtbar).
    static func r2Applies(_ facts: Facts) -> Bool {
        guard !providerIsEffectivelyOn(facts), !servesAsProxy(facts) else { return false }
        return facts.provider == .explicitOff || facts.adoption.replacementVisible
    }

    /// **„Erst Quelle laden"** (Nutzerentscheid B-905 PR 4): P ist Stellvertreter, und E könnte auf
    /// diesem Gerät selbst laden. Dann wartet der Anbieter-Import, bis E einen eigenen Marker hat.
    static func holdsForReplacement(_ facts: Facts) -> Bool {
        servesAsProxy(facts) && facts.replacementAddressIsLocal
    }

    /// **Stellvertreter** (Plan §4.2 Regel 2): E ist wirksam, hat keinen eigenen Marker, und der
    /// eigene Bestand von P hat einen Marker mit der Herkunft `custom`. Dann lesen die anderen
    /// Playlists für E den Bestand von P — er darf nicht geräumt werden.
    static func servesAsProxy(_ facts: Facts) -> Bool {
        guard case .enabled(effective: true, hasOwnMarker: false) = facts.adoption else { return false }
        return facts.ownStoreHasMarker && facts.ownDataIsCustom
    }
}
