import Foundation
import SwiftData
import IPTVModels
import IPTVSync
import IPTVPairing

/// Umfang einer Kopplungs-Empfangssitzung auf dem Apple TV (B-905 PR 8, §6.3/§7.5).
enum PairingReceiveScope: Equatable, Sendable {
    /// Alle fehlenden Playlists sowie (bei offenem Schalter) alle fehlenden eigenen EPG-Quellen.
    case all
    /// Gezielt eine bestimmte eigene EPG-Quelle („Vom iPhone übertragen“ aus dem TV-Programm-Detail).
    case epgSource(UUID)
}

/// Zu Sitzungsbeginn ermittelter Bedarf: angeforderte Draht-Kennungen samt gebundener EPG-Fassung (B12).
///
/// Playlists nutzen ihre `Source.id`; eigene EPG-Quellen nutzen ihre geltende `addressVersionID` als
/// Draht-Kennung in `.need` / `PairingPayload` (v1 unverändert, E7 a). Bei auseinanderlaufenden
/// CloudKit-Ständen stimmt die Kennung nur bei identischer Fassung überein — eine ältere Adresse vom
/// iPhone kann so nie unter einer neueren Fassung auf dem Apple TV landen.
struct PairingReceivePlan: Equatable, Sendable {
    enum EmptyReason: Equatable, Sendable {
        case none
        case allActive
        case epgAlreadyPresent
        case epgGone
        case epgUnreadable
    }

    let neededSourceIDs: [UUID]
    /// Draht-Kennung (`expectedVersion`) → Zielquelle samt erwarteter Fassung.
    let epgTargetsByWireID: [UUID: EPGPairedAddressTarget]
    let emptyReason: EmptyReason

    init(
        neededSourceIDs: [UUID],
        epgTargetsByWireID: [UUID: EPGPairedAddressTarget],
        emptyReason: EmptyReason = .none
    ) {
        self.neededSourceIDs = neededSourceIDs
        self.epgTargetsByWireID = epgTargetsByWireID
        self.emptyReason = emptyReason
    }

    var isEmpty: Bool { neededSourceIDs.isEmpty }
}

/// Ergebnis eines Kopplungs-Empfangs: der Bericht über alle Ziele sowie getrennt die gespeicherten
/// Playlist-Quellen (nur diese starten den Playlist-Importer; EPG-Quellen stoßen ihren eigenen Abruf an).
struct PairingStoreResult: Equatable, Sendable {
    let report: PairingReport
    let storedPlaylistSourceIDs: [UUID]
}

/// Dünnes App-Glue (W4): übersetzt zwischen SwiftData/Keychain (Gerät) und `IPTVPairing` — für
/// Playlists und (bei offenem `EPGSourcesReleaseGate`, B-905 PR 8) für eigene EPG-Quellen.
@MainActor
struct CredentialPairingStore {
    private let container: ModelContainer
    private let keychain: any CredentialStoring
    private let parental: ParentalControlModel
    private let funnel: SourceMutationFunnel
    private let epgSourcesOffered: Bool
    private let injectedEPGActions: EPGSourceActions?

    init(
        container: ModelContainer,
        keychain: any CredentialStoring = SourceCredentialStore.live(),
        parental: ParentalControlModel,
        epgSourcesOffered: Bool = EPGSourcesReleaseGate.isOfferedInThisBuild,
        epgActions: EPGSourceActions? = nil
    ) {
        self.container = container
        self.keychain = keychain
        self.parental = parental
        self.funnel = SourceWriteJobs.funnel(parental: parental, container: container, store: keychain)
        self.epgSourcesOffered = epgSourcesOffered
        self.injectedEPGActions = epgActions
    }

    func neededSourceIDs(descriptors: [PairingSourceDescriptor]) -> [UUID] {
        PairingInventory.neededSourceIDs(descriptors: descriptors) { try? keychain.load(credentialRef: $0) }
    }

    /// Ermittelt den Bedarf zu Sitzungsbeginn (Playlists + bei offenem Schalter eigene EPG-Quellen
    /// gebunden an ihre aktuelle Adressfassung). Geschlossen unverändert.
    func prepareSession(
        descriptors: [PairingSourceDescriptor],
        scope: PairingReceiveScope = .all
    ) async -> PairingReceivePlan {
        switch scope {
        case .all:
            return await prepareAllSession(descriptors: descriptors)
        case .epgSource(let targetID):
            return await prepareTargetedEPGSession(entryID: targetID)
        }
    }

    /// Bestands-Überladung für reine Playlist-Aufrufer und Tests.
    func store(payload: PairingPayload, descriptors: [PairingSourceDescriptor], needed: [UUID]) async -> PairingReport {
        await store(
            payload: payload,
            descriptors: descriptors,
            plan: PairingReceivePlan(neededSourceIDs: needed, epgTargetsByWireID: [:])
        ).report
    }

    /// Speichert empfangene Secrets für Playlists und (bei offenem Schalter) eigene EPG-Quellen.
    func store(
        payload: PairingPayload,
        descriptors: [PairingSourceDescriptor],
        plan: PairingReceivePlan
    ) async -> PairingStoreResult {
        var writeResults: [UUID: Bool] = [:]
        var alreadyPresentIDs = Set<UUID>()

        await storePlaylists(payload: payload, descriptors: descriptors, plan: plan, writeResults: &writeResults)
        await storeEPGSources(
            payload: payload, plan: plan, writeResults: &writeResults, alreadyPresentIDs: &alreadyPresentIDs
        )

        let sentSourceIDs = PairingInventory.sentSourceIDs(payload: payload, needed: plan.neededSourceIDs)
        let report = PairingReportBuilder.build(
            needed: plan.neededSourceIDs,
            sentSourceIDs: sentSourceIDs,
            writeResults: writeResults,
            alreadyPresentIDs: alreadyPresentIDs
        )
        let storedPlaylists = report.storedSourceIDs.filter { plan.epgTargetsByWireID[$0] == nil }
        return PairingStoreResult(report: report, storedPlaylistSourceIDs: storedPlaylists)
    }

    private func prepareAllSession(descriptors: [PairingSourceDescriptor]) async -> PairingReceivePlan {
        let playlistIDs = neededSourceIDs(descriptors: descriptors)
        let epgTargets: [EPGPairedAddressTarget] = epgSourcesOffered
            ? ((try? await resolvedEPGActions().missingLocalAddressTargets()) ?? [])
            : []
        var seen = Set<UUID>()
        var needed: [UUID] = []
        for id in playlistIDs where seen.insert(id).inserted {
            needed.append(id)
        }
        var epgMap: [UUID: EPGPairedAddressTarget] = [:]
        for target in epgTargets where seen.insert(target.expectedVersion).inserted {
            needed.append(target.expectedVersion)
            epgMap[target.expectedVersion] = target
        }
        return PairingReceivePlan(
            neededSourceIDs: needed,
            epgTargetsByWireID: epgMap,
            emptyReason: needed.isEmpty ? .allActive : .none
        )
    }

    private func prepareTargetedEPGSession(entryID: UUID) async -> PairingReceivePlan {
        guard epgSourcesOffered else {
            return PairingReceivePlan(neededSourceIDs: [], epgTargetsByWireID: [:], emptyReason: .epgGone)
        }
        do {
            switch try await resolvedEPGActions().targetedLocalAddressState(entryID: entryID) {
            case .missing(let version):
                let target = EPGPairedAddressTarget(entryID: entryID, expectedVersion: version)
                return PairingReceivePlan(
                    neededSourceIDs: [version], epgTargetsByWireID: [version: target], emptyReason: .none
                )
            case .alreadyPresent:
                return PairingReceivePlan(neededSourceIDs: [], epgTargetsByWireID: [:], emptyReason: .epgAlreadyPresent)
            case .gone:
                return PairingReceivePlan(neededSourceIDs: [], epgTargetsByWireID: [:], emptyReason: .epgGone)
            case .unreadable:
                return PairingReceivePlan(neededSourceIDs: [], epgTargetsByWireID: [:], emptyReason: .epgUnreadable)
            }
        } catch {
            return PairingReceivePlan(neededSourceIDs: [], epgTargetsByWireID: [:], emptyReason: .epgUnreadable)
        }
    }

    private func storePlaylists(
        payload: PairingPayload,
        descriptors: [PairingSourceDescriptor],
        plan: PairingReceivePlan,
        writeResults: inout [UUID: Bool]
    ) async {
        let playlistNeeded = plan.neededSourceIDs.filter { plan.epgTargetsByWireID[$0] == nil }
        for entry in PairingInventory.storableEntries(payload: payload, descriptors: descriptors, needed: playlistNeeded) {
            guard let targetKind = resolvePlaylistTargetKind(entry: entry),
                  PairingSecretValidation.isValidSecret(entry.secret, for: targetKind) else {
                writeResults[entry.sourceID] = false
                continue
            }
            let secretToStore = targetKind == .m3uPlaylist
                ? EPGSourceTVRules.sanitizedM3USecretForTVCreate(entry.secret, epgSourcesOffered: epgSourcesOffered)
                : entry.secret
            let updated = await funnel.update(
                .init(id: entry.sourceID, displayName: nil, secret: secretToStore, expectedCredentialRef: entry.credentialRef)
            )
            if case .updated = updated {
                writeResults[entry.sourceID] = true
            } else {
                writeResults[entry.sourceID] = false
            }
        }
    }

    private func storeEPGSources(
        payload: PairingPayload,
        plan: PairingReceivePlan,
        writeResults: inout [UUID: Bool],
        alreadyPresentIDs: inout Set<UUID>
    ) async {
        guard epgSourcesOffered, !plan.epgTargetsByWireID.isEmpty else { return }
        let actions = resolvedEPGActions()
        for wireID in plan.neededSourceIDs {
            guard let target = plan.epgTargetsByWireID[wireID],
                  let secret = payload.secretsBySourceID[wireID] else { continue }
            guard PairingSecretValidation.isValidSecret(secret, for: .epgSource),
                  let address = String(data: secret, encoding: .utf8) else {
                writeResults[wireID] = false
                continue
            }
            do {
                let outcome = try await actions.savePairedLocalAddress(
                    entryID: target.entryID,
                    expectedVersion: target.expectedVersion,
                    address: address,
                    proceed: parental.sourceWriteProceed
                )
                switch outcome {
                case .stored: writeResults[wireID] = true
                case .alreadyPresent: alreadyPresentIDs.insert(wireID)
                case .undeliverable: break
                }
            } catch {
                writeResults[wireID] = false
            }
        }
    }

    private func resolvedEPGActions() -> EPGSourceActions {
        if let injectedEPGActions { return injectedEPGActions }
        let offered = epgSourcesOffered
        return EPGSourceActions.forApp(container: container, isOffered: { offered })
    }

    /// Bestimmt die Zielart aus der maßgeblichen SwiftData-`Source`. Fehlt die Zeile,
    /// trägt sie eine nicht koppelbare Art oder widerspricht sie dem Deskriptor, wird abgelehnt.
    private func resolvePlaylistTargetKind(entry: PairingStorableEntry) -> PairingTargetKind? {
        if let declared = entry.kind, declared == .epgSource { return nil }
        let context = ModelContext(container)
        let sourceID = entry.sourceID
        let rows = (try? context.fetch(FetchDescriptor<Source>(
            predicate: #Predicate { $0.id == sourceID },
            sortBy: [SortDescriptor(\Source.createdAt)]
        ))) ?? []
        guard let row = rows.first(where: { $0.credentialRef != nil }) ?? rows.first,
              let authoritativeKind = PairingSecretValidation.targetKind(for: row.kind) else {
            return nil
        }
        if let declared = entry.kind, declared != authoritativeKind { return nil }
        return authoritativeKind
    }
}

/// Nutzlastfreier Anzeigeeintrag für den Bestätigungsdialog am iPhone (M7: keine Secrets in `@State`).
struct EPGPairingSenderDisplayEntry: Equatable, Sendable {
    let wireID: UUID
    let displayName: String
}

/// Unveränderlicher Sendestand pro Kopplungsversuch (B-905 PR 8): dieselbe Momentaufnahme liefert
/// sowohl `availableSecrets` (mit EPG-Fassungsbindung über `addressVersionID`) als auch die
/// nutzlastfreien `displayEntries` für den Bestätigungsdialog — kein zweites Falten.
struct EPGPairingSenderSnapshot: Equatable, Sendable {
    let availableSecrets: [UUID: Data]
    let displayEntries: [EPGPairingSenderDisplayEntry]
}

/// **iPhone-/iPad-Senderseite für Playlists und eigene EPG-Quellen** (B-905 PR 8, §7.5):
/// bei geschlossenem Schalter wird `fetchEPGChanges` und `makeEPGAddressStore` gar nicht erst aufgerufen.
@MainActor
enum EPGPairingSenderInventory {
    static func buildSnapshot(
        sources: [Source],
        loadPlaylistSecret: (UUID) -> Data?,
        epgSourcesOffered: Bool,
        fetchEPGChanges: () -> [EPGSourceChange],
        makeEPGAddressStore: () -> any EPGAddressStoring = { EPGAddressStore.live() }
    ) -> EPGPairingSenderSnapshot {
        let descriptors = sources.map { PairingSourceDescriptor(sourceID: $0.id, credentialRef: $0.credentialRef) }
        var secrets = PairingInventory.availableSecrets(descriptors: descriptors, loadSecret: loadPlaylistSecret)
        var seenDisplayIDs = Set<UUID>()
        var displayEntries: [EPGPairingSenderDisplayEntry] = []
        for source in sources where secrets[source.id] != nil && seenDisplayIDs.insert(source.id).inserted {
            displayEntries.append(EPGPairingSenderDisplayEntry(wireID: source.id, displayName: source.displayName))
        }
        guard epgSourcesOffered else {
            return EPGPairingSenderSnapshot(availableSecrets: secrets, displayEntries: displayEntries)
        }
        let epgChanges = fetchEPGChanges()
        let addressStore = makeEPGAddressStore()
        let settings = EPGSettings.fold(epgChanges.map(EPGChangeRow.init), livePlaylistIDs: Set(sources.map(\.id)))
        for (index, entry) in settings.liveEntries.enumerated() {
            guard let currentVersion = entry.addressVersionID, secrets[currentVersion] == nil else { continue }
            guard let localVersions = try? Set(addressStore.versions(entryID: entry.entryID)),
                  let resolvedVersion = entry.resolvableAddressVersion(localVersions: localVersions),
                  let raw = try? addressStore.load(entryID: entry.entryID, version: resolvedVersion),
                  EPGFeedAddress.validated(raw) != nil else { continue }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            secrets[currentVersion] = Data(trimmed.utf8)
            let rawName = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let displayName = rawName.isEmpty
                ? String(localized: "Eigene Quelle \((index + 1).formatted())")
                : rawName
            if seenDisplayIDs.insert(currentVersion).inserted {
                displayEntries.append(EPGPairingSenderDisplayEntry(wireID: currentVersion, displayName: displayName))
            }
        }
        return EPGPairingSenderSnapshot(availableSecrets: secrets, displayEntries: displayEntries)
    }

    static func confirmationNames(
        for wireIDs: [UUID],
        from entries: [EPGPairingSenderDisplayEntry]
    ) -> [String] {
        let wanted = Set(wireIDs)
        var seen = Set<UUID>()
        return entries.compactMap { entry in
            guard wanted.contains(entry.wireID), seen.insert(entry.wireID).inserted else { return nil }
            return entry.displayName
        }
    }
}
