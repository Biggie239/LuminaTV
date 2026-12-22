import CryptoKit
import Foundation
import IPTVModels

/// Wie eine Kategorie-Leseoperation mit dem Sperrstand umgeht (B-876, Schicht B).
///
/// Ein bloßer `ContentLockSnapshot` reicht dafür nicht: In **offener** Sitzung trägt er keine Liste
/// (nichts wird verborgen), die Darstellung soll gesperrte Kategorien aber mit Schloss markieren
/// (Nutzerentscheid 1). Deshalb reist die Liste hier nur als Markierungsliste mit — sie verbirgt
/// nichts.
public struct ContentLockScope: Sendable, Equatable {
    /// Was verborgen wird.
    public let snapshot: ContentLockSnapshot
    /// Nur bei offener Sitzung: die Liste, nach der gesperrte Kategorien **markiert** werden.
    public let marking: ContentLockList?

    public init(snapshot: ContentLockSnapshot, marking: ContentLockList? = nil) {
        self.snapshot = snapshot
        self.marking = marking
    }

    /// Kein Jugendschutz: keine Filterung, keine Markierung, keine zusätzliche Abfrage.
    public static let off = ContentLockScope(snapshot: .off)

    /// Ob die Erwachsenen-Erkennung gebraucht wird (nur dann liest der Lesepfad Gruppenzeilen
    /// nach — und auch die stammen aus denselben Zeilen, die er ohnehin gelesen hat).
    var needsAdultDetection: Bool {
        switch snapshot {
        case .enforced(let list): return list.locksRecognizedAdult
        case .off, .unlocked: return marking?.locksRecognizedAdult ?? false
        case .lockEverything: return false
        }
    }
}

extension ContentLockSnapshot {
    /// Ob **bereits veröffentlichte** Daten, die für `built` gelesen wurden, unter diesem Stand noch
    /// gezeigt werden dürfen (B-876, Schicht B). Daten, die unter einem strengeren oder anderen
    /// Stand entstanden, bleiben unter einem offenen Stand harmlos sichtbar; unter einem greifenden
    /// Stand (`enforced`, `lockEverything`) gelten nur Daten, die genau dafür gelesen wurden. Beim
    /// Wieder-Sperren wird die Ansicht dadurch **synchron** neutral — vor jedem `await` des Neuladens.
    public func permitsData(builtFor built: ContentLockSnapshot?) -> Bool {
        switch self {
        case .off, .unlocked: return true
        case .enforced, .lockEverything: return built == self
        }
    }
}

extension ContentLockSnapshot {
    /// Ob dieser Stand verbirgt (`enforced`, `lockEverything`) — dieselbe Unterscheidung wie
    /// `permitsData(builtFor:)`: offene Stände zeigen alles und halten keine Daten zurück.
    public var isEnforcing: Bool {
        switch self {
        case .off, .unlocked: return false
        case .enforced, .lockEverything: return true
        }
    }

    /// **Der Abdruck des Sperrstands für Dateien auf der Platte** (B-876 PR 7a): `nil`, solange nichts
    /// verborgen wird; sonst SHA-256 über die sortierten Listenteile. Auf die Platte gehört nur
    /// dieser Abdruck — **keine Kategorienamen**, damit die Datei nichts über Gesperrtes verrät. Ein
    /// anderer Abdruck macht eine unter anderem Stand gebaute Datei zur ungültigen.
    public var cacheFingerprint: String? {
        switch self {
        case .off, .unlocked:
            return nil
        case .lockEverything:
            return Self.hash(["lockEverything"])
        case .enforced(let list):
            func keys(_ groups: Set<HiddenGroupKey>) -> [String] {
                groups.map { "\($0.sourceID.uuidString)|\($0.kind.rawValue)|\($0.groupTitle ?? "\u{0}")" }.sorted()
            }
            let channels = list.lockedChannels
                .map { "\($0.sourceID.uuidString)|\($0.kind.rawValue)|\($0.streamID)" }.sorted()
            var parts = ["enforced", "v\(list.version)"]
            parts.append("adult=\(list.locksRecognizedAdult)")
            parts.append("settings=\(list.locksSettings)")
            parts.append("groups")
            parts += keys(list.lockedGroups)
            parts.append("exempt")
            parts += keys(list.exemptGroups)
            parts.append("channels")
            parts += channels
            return Self.hash(parts)
        }
    }

    /// Jedes Teil mit Längenpräfix, damit keine Verkettung zweier Teile einen anderen Satz vortäuscht.
    private static func hash(_ parts: [String]) -> String {
        var hasher = SHA256()
        for part in parts {
            let data = Data(part.utf8)
            hasher.update(data: Data("\(data.count):".utf8))
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// **Die Lese-Epoche veröffentlichter Daten** (B-876 PR 7a, Schicht B): Sperrstand plus Zähler der
/// Katalog-Änderungen (Import, Aktualisierung). Sie ist die Identität jeder Anzeige, die unter einer
/// greifenden Sperre gebaut wurde: Weicht sie ab, zeigt die Ansicht synchron die neutrale Fläche
/// und lädt neu — auch dann, wenn der Sperrstand gleich blieb und nur ein Import dazwischen lag.
///
/// Der Zähler steht nur unter greifender Sperre im Wert (`ParentalControlModel.lockEpoch`); ohne
/// PIN und in offener Sitzung ist er fest 0, die Epoche also konstant und das Verhalten unverändert.
public struct ContentLockEpoch: Sendable, Equatable {
    public let scope: ContentLockScope
    public let catalog: Int

    public init(scope: ContentLockScope, catalog: Int) {
        self.scope = scope
        self.catalog = catalog
    }

    /// Der Stand ohne Jugendschutz: nichts wird verborgen, nichts veraltet.
    public static let off = ContentLockEpoch(scope: .off, catalog: 0)

    /// Der Sperrstand allein (für Aufrufer, die ihn brauchen, nicht die Epoche).
    public var snapshot: ContentLockSnapshot { scope.snapshot }

    /// Ob Daten, die für `built` gelesen wurden, unter dieser Epoche noch gezeigt werden dürfen.
    /// Offen: immer. Greifend: nur bei gleichem Sperrstand **und** gleichem Katalog-Zähler.
    public func permitsData(builtFor built: ContentLockEpoch?) -> Bool {
        guard snapshot.isEnforcing else { return true }
        guard let built else { return false }
        return scope.snapshot == built.scope.snapshot && catalog == built.catalog
    }
}

extension ContentLockScope {
    public func permitsData(builtFor built: ContentLockScope?) -> Bool {
        snapshot.permitsData(builtFor: built?.snapshot)
    }
}

/// Die Kategorieliste einer Art samt der einen Auskunft, die die Oberfläche braucht, ohne Namen
/// oder Zahlen Gesperrter zu verraten (B-876, Nutzerentscheid 1).
public struct ChannelGroupListing: Sendable, Equatable {
    public let summaries: [ChannelGroupSummary]
    /// Wahr, wenn der Sperrstand mindestens eine Kategorie dieser Liste verborgen hat. Treibt allein
    /// die neutrale Zeile „Gesperrte Inhalte anzeigen".
    public let hasLockedContent: Bool

    public init(summaries: [ChannelGroupSummary], hasLockedContent: Bool) {
        self.summaries = summaries
        self.hasLockedContent = hasLockedContent
    }
}

/// Reine Filterung einer Kategorieliste nach dem Sperrstand — ein Ort für Verbergen **und**
/// Markieren, ohne Speicher und ohne Uhr.
enum ChannelGroupLockFilter {
    /// `adultKeys` stammen aus denselben Gruppenzeilen wie `summaries` (dieselbe Generation).
    static func apply(
        to summaries: [ChannelGroupSummary], kind: ChannelKind, adultKeys: Set<HiddenGroupKey>,
        scope: ContentLockScope
    ) -> ChannelGroupListing {
        switch scope.snapshot {
        case .lockEverything:
            return ChannelGroupListing(summaries: [], hasLockedContent: true)
        case .enforced:
            let kept = summaries.filter { allowed($0, kind: kind, adultKeys: adultKeys, snapshot: scope.snapshot) }
            return ChannelGroupListing(summaries: kept, hasLockedContent: kept.count != summaries.count)
        case .off, .unlocked:
            guard let list = scope.marking else {
                return ChannelGroupListing(summaries: summaries, hasLockedContent: false)
            }
            let marking = ContentLockSnapshot.enforced(list)
            let marked = summaries.map { summary in
                allowed(summary, kind: kind, adultKeys: adultKeys, snapshot: marking)
                    ? summary : summary.markedLocked()
            }
            return ChannelGroupListing(summaries: marked, hasLockedContent: false)
        }
    }

    private static func allowed(
        _ summary: ChannelGroupSummary, kind: ChannelKind, adultKeys: Set<HiddenGroupKey>,
        snapshot: ContentLockSnapshot
    ) -> Bool {
        ContentLockRules.allows(
            group: HiddenGroupKey(sourceID: summary.sourceID, kind: kind, groupTitle: summary.groupTitle),
            snapshot: snapshot, adultKeys: adultKeys
        )
    }
}

extension ChannelGroupSummary {
    fileprivate func markedLocked() -> ChannelGroupSummary {
        ChannelGroupSummary(
            sourceID: sourceID, groupTitle: groupTitle, channelCount: channelCount,
            adultChannelCount: adultChannelCount, isFavorite: isFavorite, isLocked: true
        )
    }
}
