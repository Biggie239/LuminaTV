import Foundation
import SwiftData
import IPTVModels

/// **Der Anker einer synchronisierten Zeile** (B-908 P3, §19 K1/K5): die Fassung, in der ein
/// Fortschritt oder Favorit entstand. Filme und Xtream-Serien tragen eine Stream-Kennung; eine
/// M3U-Serie hat keine, ihr Anker ist (Gruppe, Serienschlüssel) wie bei `FavoriteChannel`.
struct TitleAnchor: Hashable, Sendable {
    enum Shape: Hashable, Sendable {
        case stream(String)
        /// Gruppentitel bereits gefaltet (leer wie `nil`).
        case directory(seriesKey: String, groupTitle: String?)
    }

    let kind: ChannelKind
    let shape: Shape

    static func stream(_ streamID: String, kind: ChannelKind) -> TitleAnchor {
        TitleAnchor(kind: kind, shape: .stream(streamID))
    }

    static func directory(seriesKey: String, groupTitle: String?) -> TitleAnchor {
        TitleAnchor(
            kind: .series,
            shape: .directory(seriesKey: seriesKey, groupTitle: groupTitle.flatMap { $0.isEmpty ? nil : $0 })
        )
    }
}

/// Was der aktuelle Katalog über einen Anker sagt.
enum AnchorState: Equatable, Sendable {
    /// Keine Katalogzeile mehr (Fassung entfernt) oder nie eine (Xtream-Folge).
    case gone
    /// Der Anker steht im Katalog. `key` ist seine **aktuelle** Kennung, nur wenn alle Zeilen des
    /// Ankers dieselbe nicht leere Kennung tragen **und** der Stempel der Art aktuell ist, sonst
    /// `nil` („nicht bestätigt"). `free` ist das **strenge Eintrags-Urteil**: Der Anker ist nur frei,
    /// wenn **alle** seine Zeilen (bei M3U-Dubletten auch die in anderen Kategorien) vom Filter der
    /// Klammer erlaubt sind (`ContentLockResolver.decideEntry`: „gesperrt, sobald eine Zeile
    /// gesperrt ist"). Es ist **nicht** das Zeilen-Urteil der Fassungsliste (`TitleVersionLookup`).
    case present(key: String?, free: Bool)
}

/// Zustand und, für M3U-Folgen, Staffel und Nummer der Katalogzeile (nur wo alle Zeilen des Ankers
/// übereinstimmen) — das Nachstempeln füllt damit leere Nummern.
struct AnchorResolution: Equatable, Sendable {
    let state: AnchorState
    let seasonNumber: Int?
    let episodeNumber: Int?
}

/// Die **Zurechnungsregel** (§19 K1/K3/K4) als reine Funktion — ein Ort für Lesen, Schreiben und
/// Favoritenliste.
enum TitleMembership {
    /// Zu welchem Titel die Zeile gehört, oder `nil` (offen statt falsch).
    ///
    /// - Eine **gesetzte** Kennung wird nie überschrieben (K1). Sie zählt nur, wenn der Anker nicht
    ///   mehr im Katalog steht **oder** dieselbe aktuelle Kennung trägt. Ein Anker mit anderer
    ///   Kennung (Stream-Kennung wiederverwendet, Ankerjahr gekippt) entzieht die Zeile dem Titel.
    /// - Eine **leere** Kennung gehört über einen bestätigten Anker zu dessen aktueller Kennung
    ///   (virtuelle Zuordnung: die Zeile ist vor dem Stempeln schon ein Kandidat der Fassung).
    /// - **Unter greifender Sperre** zählt eine Zeile nur über einen **freien Anker mit gleicher
    ///   Kennung**; „Anker nicht mehr im Katalog" gilt dort als nicht frei (fail-closed).
    static func titleKey(rowKey: String?, anchor: AnchorState, enforcing: Bool) -> String? {
        let stored = rowKey.flatMap { $0.isEmpty ? nil : $0 }
        switch anchor {
        case .gone:
            return enforcing ? nil : stored
        case .present(let key, let free):
            if enforcing && !free { return nil }
            guard let key else { return nil }
            if let stored { return stored == key ? key : nil }
            return key
        }
    }

    /// Ob die Zeile **sichtbar** ist: ohne greifende Sperre immer, sonst nur mit freiem Anker.
    static func isVisible(anchor: AnchorState, enforcing: Bool) -> Bool {
        guard enforcing else { return true }
        if case .present(_, true) = anchor { return true }
        return false
    }
}
