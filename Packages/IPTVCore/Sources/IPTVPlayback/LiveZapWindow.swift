import Foundation

/// Reines, gedeckeltes Fenster von Kanal-Kennungen für das LiveTV-Zappen (B-533 ④, Task 1) —
/// Nachbar-Übergänge, Position „n von N", Nachladeschwelle und Seiten-Merge, ohne Bezug zu
/// Repository/Engine (`PlayerZapController`, App-Schicht, konsumiert das erst ab Task 5).
///
/// Der Kern kennt nur eine schlanke Kennung pro Kanal (`Element`, z. B. `streamID`); die
/// App-Schicht hält die zugehörigen Snapshots (Logo, Name, EPG) separat und mappt darüber.
/// Muster: `PlaybackTime`/`EngineRouter` (reine Werte-Logik) und `ImportQueueTransition.position`
/// (1-basierte Positions-Tupel statt fertigem Text — Lokalisierung bleibt Sache der App-Schicht).
public struct LiveZapWindow<Element: Sendable & Equatable>: Sendable, Equatable {
    /// Zapp-Richtung — neutral benannt nach Listenreihenfolge, nicht nach Fernbedienungstaste.
    public enum Direction: Sendable, Equatable {
        case previous
        case next
    }

    /// Anzahl Elemente vom Fensterrand, ab der nachgeladen werden sollte, bevor das Zappen den
    /// geladenen Rand erreicht (`needsPrefetch`). Kleiner, fester Wert — das Fenster selbst
    /// bleibt laut Spec klein (nie die ganze Gruppe). Reines Implementierungsdetail, nur intern
    /// in `needsPrefetch` gebraucht — kein Teil der öffentlichen Brief-Signaturen.
    private static var prefetchThreshold: Int { 2 }

    /// Geordnete Kennungen im aktuell geladenen Fenster (aufsteigend nach globalem Index).
    public let elements: [Element]
    /// Globaler Index (0-basiert) des ersten Fenster-Elements innerhalb der Gesamtliste.
    public let offset: Int
    /// Gesamtzahl der Elemente in der zugrunde liegenden, gedeckelten Quelle (Gruppen-Gesamtzahl).
    public let totalCount: Int
    /// Globaler Index des aktuell aktiven Elements (muss innerhalb des Fensters liegen).
    public let currentIndex: Int
    /// Deckel: maximale Elementzahl, die dieses Fenster gleichzeitig hält.
    public let cap: Int

    public init(elements: [Element], offset: Int, totalCount: Int, currentIndex: Int, cap: Int) {
        self.elements = elements
        self.offset = offset
        self.totalCount = totalCount
        self.currentIndex = currentIndex
        self.cap = cap
    }

    /// Nachbar in Listenreihenfolge. Kein Wrap: an den Rändern der Gruppe `nil`. Liegt der
    /// Nachbar innerhalb der Gruppe, aber noch außerhalb des geladenen Fensters, ebenfalls
    /// `nil` — das Zappen endet dann am geladenen Rand (siehe `PlayerZapController`, Task 5).
    public func neighbor(direction: Direction) -> Element? {
        let targetIndex: Int
        switch direction {
        case .previous: targetIndex = currentIndex - 1
        case .next: targetIndex = currentIndex + 1
        }
        guard targetIndex >= 0, targetIndex < totalCount else { return nil }
        let localIndex = targetIndex - offset
        guard elements.indices.contains(localIndex) else { return nil }
        return elements[localIndex]
    }

    /// 1-basierte Position „n von N" als reines Werte-Tupel — die App-Schicht formatiert daraus
    /// den lokalisierten Text (Muster: `ImportQueueTransition.position`).
    public var position: (index: Int, total: Int) {
        (currentIndex + 1, totalCount)
    }

    /// Ob `absoluteIndex` innerhalb des aktuell geladenen Fensters liegt (`offset..<offset+
    /// elements.count`) — reine Grenzprüfung, unabhängig von `currentIndex`. Genutzt von
    /// `PlayerZapController.revertToPlaying()` (B-533⑤): entscheidet dort, ob
    /// ein Rollback-Ziel noch im geladenen Fenster liegt (reines `currentIndex`-Reset genügt) oder
    /// außerhalb (nach einem `recenterWindow`-Weit-Sprung, dann muss das Fenster frisch um
    /// `absoluteIndex` neu geladen werden — sonst liefert `neighbor(direction:)` dauerhaft `nil`).
    public func contains(absoluteIndex: Int) -> Bool {
        absoluteIndex >= offset && absoluteIndex < offset + elements.count
    }

    /// Ob in `direction` nachgeladen werden sollte: der aktuelle Index liegt nahe am geladenen
    /// Fensterrand (Schwelle `prefetchThreshold`) UND die Gruppe hat in dieser Richtung noch
    /// ungeladene Elemente. Am absoluten Gruppenrand ist nichts mehr zu holen — dort immer `false`.
    public func needsPrefetch(direction: Direction) -> Bool {
        let localCurrent = currentIndex - offset
        switch direction {
        case .previous:
            guard offset > 0 else { return false }
            return localCurrent <= Self.prefetchThreshold
        case .next:
            guard offset + elements.count < totalCount else { return false }
            let distanceToEnd = (elements.count - 1) - localCurrent
            return distanceToEnd <= Self.prefetchThreshold
        }
    }

    /// Hängt eine nachgeladene Seite an das Fenster an (direkt VOR oder NACH dem bestehenden
    /// Fenster, oder als Ersatz eines leeren Fensters) und hält dabei den Deckel `cap` ein —
    /// überschüssige Elemente werden auf der von `currentIndex` weiter entfernten Seite zuerst
    /// abgeschnitten, sodass das aktive Element nie aus dem Fenster fällt. Eine Seite, die weder
    /// angrenzt noch überlappt, würde eine Lücke aufreißen und wird konservativ ignoriert.
    public func merging(page: [Element], at pageOffset: Int) -> LiveZapWindow<Element> {
        guard !page.isEmpty else { return self }

        let combined: [Element]
        let newOffset: Int
        if elements.isEmpty {
            combined = page
            newOffset = pageOffset
        } else if pageOffset + page.count == offset {
            combined = page + elements
            newOffset = pageOffset
        } else if pageOffset == offset + elements.count {
            combined = elements + page
            newOffset = offset
        } else if pageOffset <= offset, pageOffset + page.count >= offset + elements.count {
            combined = page
            newOffset = pageOffset
        } else {
            return self
        }

        return LiveZapWindow(
            elements: combined,
            offset: newOffset,
            totalCount: totalCount,
            currentIndex: currentIndex,
            cap: cap
        ).trimmedToCap()
    }

    /// Schneidet das Fenster auf `cap` zurück, indem wiederholt vom weiter von `currentIndex`
    /// entfernten Ende entfernt wird — das aktive Element bleibt dadurch immer im Fenster. Bei
    /// exaktem Distanz-Gleichstand (`distanceFromFront == distanceFromBack`, z. B. bei ungerader
    /// Fenstergröße mit `currentIndex` exakt in der Mitte) ist die Distanz zum näheren Rand NICHT
    /// strikt kleiner — die Implementierung entscheidet den Gleichstand bewusst zugunsten des
    /// hinteren Endes und entfernt vorne (`removeFirst`). `cap <= 0` wird über `effectiveCap`
    /// defensiv auf mindestens 1 geklemmt, sodass das aktive Element immer erhalten bleibt.
    private func trimmedToCap() -> LiveZapWindow<Element> {
        let effectiveCap = max(cap, 1)
        guard elements.count > effectiveCap else { return self }

        var trimmedElements = elements
        var trimmedOffset = offset
        while trimmedElements.count > effectiveCap {
            let localCurrent = currentIndex - trimmedOffset
            let distanceFromFront = localCurrent
            let distanceFromBack = (trimmedElements.count - 1) - localCurrent
            if distanceFromBack > distanceFromFront {
                trimmedElements.removeLast()
            } else {
                trimmedElements.removeFirst()
                trimmedOffset += 1
            }
        }
        return LiveZapWindow(
            elements: trimmedElements,
            offset: trimmedOffset,
            totalCount: totalCount,
            currentIndex: currentIndex,
            cap: cap
        )
    }
}
