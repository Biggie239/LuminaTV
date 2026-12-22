import Foundation

/// **Das Tor der Lese- und Darstellungswege der Titel-Gruppierung** (B-908 P4, Plan §22.10 K9, N7). Es hat heute
/// nur den Deck-Leser (`titleVersionDeck`) als Leser; die Darstellungswege folgen mit dem neu geplanten Detailpaket
/// (Plan §24).
///
/// Es ist ein **eigener Wert neben** `TitleGroupingReleaseGate`. Das Build-Gate bleibt der Schalter des
/// Schreibtrichters (`SyncedTitleFields`); ein Debug-Öffner dort öffnete auch das Schreiben von
/// Sync-Feldern (K9). Dieses Tor gilt nur für die Wege, die lesen und anzeigen.
///
/// Rangfolge: `testOverride` ?? `debugOverride` ?? Build-Gate (ohne den Debug-Schreib-Öffner, E2: dessen Schlüssel liest dieses Tor nie). Das Debug-Glied gibt es **nur in
/// Debug-Builds** (`#if DEBUG`); im Release-Build ist es nicht einmal übersetzt, das Tor folgt dort
/// allein dem Build-Gate.
public enum TitleGroupingReadGate {
    /// Testnaht wie `TitleGroupingReleaseGate.testOverride`: nur Tests binden sie.
    @TaskLocal public static var testOverride: Bool?

    #if DEBUG
    /// Der Schlüssel des Debug-Öffners in den `UserDefaults`. Ein Schlüssel statt einer Variable, damit
    /// er auch Prozesse erreicht, die wir nicht aus dem Test heraus bedienen: die gehostete Ansicht
    /// (ihr `.task` erbt keinen `@TaskLocal`) und den UI-Test-Prozess (Startargument
    /// `-debugTitleGroupingReadGate YES`).
    public static let debugKey = "debugTitleGroupingReadGate"

    /// `nil` = nicht gesetzt (dann entscheidet das Build-Gate).
    ///
    /// Gelesen über `bool(forKey:)`, nicht über `as? Bool`: Ein Startargument (`-debugTitleGroupingReadGate YES`)
    /// landet in der Argument-Domäne als **Text** „YES“, und `as? Bool` hielt das Tor dann still geschlossen.
    public static var debugOverride: Bool? {
        guard UserDefaults.standard.object(forKey: debugKey) != nil else { return nil }
        return UserDefaults.standard.bool(forKey: debugKey)
    }
    #endif

    /// **Torzustand und Generation aus einem Snapshot** (B-908 P4a-2): `generation` ist ein nur
    /// steigender Zähler des Debug-Öffners. Er geht in den Stempel eines Deck-Laufs ein und entwertet jeden Rücklauf
    /// und Menütipp aus der Zeit vor einem Umschalten — auch bei zu→auf, ohne dass dazwischen jemand liest.
    /// Im Release-Build konstant 0.
    public struct Snapshot: Sendable, Equatable {
        public let isOpen: Bool
        public let generation: Int

        public init(isOpen: Bool, generation: Int) {
            self.isOpen = isOpen
            self.generation = generation
        }
    }

    public static var snapshot: Snapshot {
        #if DEBUG
        let state = debugTracker.read()
        return Snapshot(isOpen: isOpen(debug: state.value), generation: state.generation)
        #else
        Snapshot(isOpen: isOpen, generation: 0)
        #endif
    }

    public static var generation: Int { snapshot.generation }

    #if DEBUG
    /// **Der eine Schreibweg des Debug-Öffners** (`nil` = nicht gesetzt): schreibt Wert und Generation gemeinsam.
    /// Äußere Änderungen (Startargument, `defaults write`) zählt die Beobachtung der Defaults zusätzlich hoch;
    /// der Startwert wird beim ersten Zugriff festgehalten.
    public static func setDebugOverride(_ value: Bool?) {
        if let value { UserDefaults.standard.set(value, forKey: debugKey) } else {
            UserDefaults.standard.removeObject(forKey: debugKey)
        }
        debugTracker.noteWritten(value)
    }

    private static let debugTracker = DebugGenerationTracker()

    private final class DebugGenerationTracker: @unchecked Sendable {
        private let lock = NSLock()
        private var seen: Bool? = TitleGroupingReadGate.debugOverride
        private var count = 0
        private var observer: NSObjectProtocol?

        init() {
            observer = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification, object: nil, queue: nil
            ) { [weak self] _ in _ = self?.read() }
        }

        /// Wert und Generation zusammen; ein Wert, der ohne unseren Schreibweg wechselte, zählt hier hoch.
        func read() -> (value: Bool?, generation: Int) {
            lock.withLock {
                let value = TitleGroupingReadGate.debugOverride
                if value != seen { count += 1; seen = value }
                return (value, count)
            }
        }

        func noteWritten(_ value: Bool?) {
            lock.withLock { count += 1; seen = value }
        }
    }

    private static func isOpen(debug: Bool?) -> Bool {
        if let testOverride { return testOverride }
        if let debug { return debug }
        return TitleGroupingReleaseGate.isOpenWithoutDebug
    }
    #endif

    public static var isOpen: Bool {
        if let testOverride { return testOverride }
        #if DEBUG
        if let debugOverride { return debugOverride }
        #endif
        return TitleGroupingReleaseGate.isOpenWithoutDebug
    }
}
