import Foundation
import IPTVModels

/// Wie das Netz aussieht, über das ein automatischer Start liefe (B-773/B-774, Entscheidung b).
///
/// **Ein eigener, kleiner Typ statt `DownloadNetworkClass`.** B-771 löst das Download-Modul aus dem
/// Kern (Plan B-771 §3) — der Kern darf es danach nicht mehr importieren. Anders als bei Downloads
/// zählt hier zusätzlich der Datensparmodus: Ein automatischer Mehrmegabyte-Abruf ist genau das,
/// was Datensparmodus verhindern soll, während bei Downloads bewusst andersherum entschieden wurde
/// (`DownloadService.swift:355-356`). Die App-Schicht übersetzt den echten `NWPathMonitor`-Pfad
/// hierher; dieser Typ selbst kennt keinen Monitor.
public enum NetworkState: Sendable, Equatable {
    case offline
    case metered
    case constrained
    case unmetered
}

/// Warum kein automatischer Start erfolgt.
public enum AutoRefreshSkipReason: Sendable, Equatable {
    /// Stalker-Quellen haben keinen Import-Pfad (`SourceImporter.runImport` wirft `.invalidURL`);
    /// ein Start erzeugte nur ein Fehler-Vollbild für einen Weg, den es nicht gibt.
    case unsupportedSourceKind
    /// Der Nutzer hat die Funktion nicht eingeschaltet (Werkseinstellung `.off`).
    case thresholdDisabled
    /// Innerhalb der gewählten Schwelle — noch nicht fällig.
    case stillFresh
    /// Das Netz erlaubt gerade keinen automatischen Mehrmegabyte-Abruf.
    case network(NetworkState)
}

/// Warum die Quelle als zu alt gilt und ein automatischer Start ansteht.
public enum AutoRefreshTrigger: Sendable, Equatable {
    /// Kein gültiger Stempel vorhanden — Bestandsgerät oder ein Umschwenk ohne Abschluss
    /// (Entscheidung c). Heilt sich mit dem ersten Erfolg selbst.
    case neverRefreshed
    /// Die gewählte Schwelle ist erreicht oder überschritten.
    case thresholdExceeded
    /// Der Stempel liegt in der Zukunft — die Uhr wurde zurückgestellt. Ein Stempel, den die Uhr
    /// nicht mehr erklären kann, ist kein Beleg für Frische.
    case clockRolledBack
}

/// Ergebnis der Prüfung „ist diese Quelle jetzt zu alt, und darf jetzt ein automatischer Start
/// erfolgen?" (B-773/B-774, Plan §3.2).
public enum AutoRefreshPlan: Sendable, Equatable {
    case none(AutoRefreshSkipReason)
    /// B-720 hat Vorrang: Eine leere Quelle bekommt weiterhin die Rückfrage „Jetzt aktualisieren?",
    /// ohne Wiederbewaffnungsfrist. Auch `.refresh` startet seit 2026-10-13 nicht mehr still,
    /// sondern stellt dieselbe Rückfrage (App-Schicht, `applyAutomaticRefreshEvaluation`).
    case offerEmptyRefresh
    case refresh(AutoRefreshTrigger)
}

/// Ergebnis der netzfreien Vorstufe `planIgnoringNetwork` (B-773/B-774, Regressionsfund an PR #458).
///
/// **Warum es diesen Zwischentyp braucht:** Der B-720-Dialog für eine leere Quelle war schon vor
/// B-773/B-774 unabhängig von Netz und Schwelle — er fragt nur „liegt lokal überhaupt etwas?".
/// Ein Aufrufer, der zuerst die Netzklasse einholt (auf iOS/tvOS ein `NWPathMonitor`, dessen erster
/// Pfadwert asynchron und gedeckelt bis zu zwei Sekunden braucht) und danach erst die Kanalzahl
/// liest, verzögert damit einen Dialog, der die Netzklasse gar nicht braucht — und zwar auch dann,
/// wenn die neue Automatik ausgeschaltet ist. Diese Vorstufe trennt die netzunabhängigen Fälle
/// (Stalker, leer, Schwelle aus, frisch) von dem einzigen Fall, der wirklich auf das Netz wartet
/// (zu alt), damit ein Aufrufer die Netzabfrage genau dann überspringen kann, wenn sie am Ergebnis
/// nichts ändern würde.
public enum AutoRefreshPreliminaryPlan: Sendable, Equatable {
    /// Nichts zu tun — der Grund steht bereits fest, unabhängig vom Netz.
    case none(AutoRefreshSkipReason)
    /// B-720 hat Vorrang: Rückfrage „Jetzt aktualisieren?", ohne dass dafür eine Netzklasse nötig war.
    case offerEmptyRefresh
    /// Die Quelle ist zu alt — offen ist jetzt ausschließlich die Netzklasse.
    case pendingNetwork(AutoRefreshTrigger)
}

/// Die EINE Stelle, die „automatisch aktualisieren, anbieten oder nichts tun" beantwortet
/// (B-773/B-774, Plan §3.2).
///
/// Reine Funktion ohne I/O, kein Aktor: Zeitstempel und Netzlage werden hereingereicht, damit jede
/// Regel im Paket ohne Uhr- oder Netzbeobachtung nachstellbar ist — Muster `DownloadStartPromptPlan`
/// (`DownloadStartPrompt.swift`).
public enum AutoRefreshPolicy {
    /// Die Reihenfolge der Prüfungen ist Teil der Zusage (Plan §3.2) und nicht zufällig gewählt:
    ///
    /// 1. Stalker-Quellen scheiden zuerst aus, unabhängig davon, ob sie „leer" zählen — es gibt für
    ///    sie schlicht keinen Import-Pfad.
    /// 2. Die Leerheitsprüfung hat Vorrang vor Schwelle und Netz (B-720): Sie fragt nicht, ob
    ///    aktualisiert werden SOLL, sondern ob überhaupt schon etwas lokal liegt.
    /// 3. Erst danach folgen Schwelle, Alter und Netz — in dieser Reihenfolge, weil eine
    ///    abgeschaltete Schwelle oder eine frische Quelle das Netz gar nicht erst befragen muss.
    ///
    /// Netzfreie Vorstufe: dieselbe Reihenfolge Stalker → Leerheit → Schwelle → Alter, aber ohne
    /// den Netzparameter — die Regelliste steht nur hier, `plan(...)` wendet lediglich noch das Netz
    /// darauf an (siehe Typ-Doku `AutoRefreshPreliminaryPlan`, Begründung für die Trennung).
    ///
    /// Fünf Parameter statt eines Bündel-Structs, weil die Signatur bis auf `network` wortgleich
    /// Plan §3.2 entspricht — ein Struct wäre nur eine zweite Schreibweise derselben Liste.
    public static func planIgnoringNetwork(
        sourceKind: SourceKind,
        channelCount: Int,
        lastRefreshedAt: Date?,
        threshold: AutoRefreshThreshold,
        now: Date
    ) -> AutoRefreshPreliminaryPlan {
        guard sourceKind != .stalker else { return .none(.unsupportedSourceKind) }
        guard channelCount > 0 else { return .offerEmptyRefresh }
        guard let interval = threshold.interval else { return .none(.thresholdDisabled) }

        let trigger: AutoRefreshTrigger?
        if let lastRefreshedAt {
            if now < lastRefreshedAt {
                trigger = .clockRolledBack
            } else if now.timeIntervalSince(lastRefreshedAt) >= interval {
                // Exakt erreicht zählt bereits als zu alt.
                trigger = .thresholdExceeded
            } else {
                trigger = nil
            }
        } else {
            trigger = .neverRefreshed
        }

        guard let trigger else { return .none(.stillFresh) }
        return .pendingNetwork(trigger)
    }

    /// Sechs Parameter statt eines Bündel-Structs, weil die Signatur Plan §3.2 wortgleich
    /// entspricht — ein Struct wäre nur eine zweite Schreibweise derselben Liste.
    ///
    /// Implementiert auf der netzfreien Vorstufe (erst `planIgnoringNetwork`, dann das Netz
    /// anwenden), damit die Regelliste an genau einer Stelle steht und Aufrufer, denen die
    /// Netzklasse noch fehlt, dieselbe Vorstufe direkt nutzen können, statt auf sie zu warten.
    public static func plan( // swiftlint:disable:this function_parameter_count
        sourceKind: SourceKind,
        channelCount: Int,
        lastRefreshedAt: Date?,
        threshold: AutoRefreshThreshold,
        network: NetworkState,
        now: Date
    ) -> AutoRefreshPlan {
        resolve(
            planIgnoringNetwork(
                sourceKind: sourceKind, channelCount: channelCount, lastRefreshedAt: lastRefreshedAt,
                threshold: threshold, now: now
            ),
            network: network
        )
    }

    /// Wendet die Netzregel auf eine bereits berechnete Vorstufe an.
    ///
    /// **Warum das öffentlich ist:** Ein Aufrufer, der die Netzklasse erst nach der Vorstufe
    /// einholt (weil sie nur im Fall `.pendingNetwork` überhaupt gebraucht wird), müsste die Regel
    /// sonst selbst hinschreiben — und damit stünde „nur im unbemessenen Netz" an zwei Stellen.
    /// Ändert sich die Regel je, etwa um einen Nutzerschalter für Mobilfunk, soll genau eine Zeile
    /// zu ändern sein.
    public static func resolve(
        _ preliminary: AutoRefreshPreliminaryPlan,
        network: NetworkState
    ) -> AutoRefreshPlan {
        switch preliminary {
        case .none(let reason):
            return .none(reason)
        case .offerEmptyRefresh:
            return .offerEmptyRefresh
        case .pendingNetwork(let trigger):
            guard network == .unmetered else { return .none(.network(network)) }
            return .refresh(trigger)
        }
    }

    /// Wie `resolve(_:network:)`, holt die Netzklasse aber **nur dann**, wenn sie am Ergebnis
    /// etwas ändern kann.
    ///
    /// **Warum die Entscheidung hier liegt und nicht beim Aufrufer:** Auf dem Gerät kostet
    /// `provider` beim ersten Aufruf bis zu zwei Sekunden (der erste Pfadwert eines
    /// `NWPathMonitor` kommt asynchron). Ein Aufrufer, der selbst entscheidet, wann er ihn ruft,
    /// muss dafür wissen, welcher Fall netzabhängig ist — also die Regel kennen. Diese Fassung
    /// nimmt ihm das ab: Für Stalker, leere Quellen, abgeschaltete Schwelle und frische Quellen
    /// wird `provider` nachweislich nicht gerufen. Genau das prüft ein Test mit einem Zähler,
    /// ohne dass die App dafür eine Naht braucht.
    public static func resolve(
        _ preliminary: AutoRefreshPreliminaryPlan,
        networkProvider provider: @Sendable () async -> NetworkState
    ) async -> AutoRefreshPlan {
        guard case .pendingNetwork = preliminary else {
            // Netzklasse ist hier bedeutungslos; der Wert wird von `resolve` nicht gelesen.
            return resolve(preliminary, network: .offline)
        }
        return resolve(preliminary, network: await provider())
    }
}
