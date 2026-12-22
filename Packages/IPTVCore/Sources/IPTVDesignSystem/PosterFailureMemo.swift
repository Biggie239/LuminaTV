import Foundation

/// Welche Bildadressen gerade als unerreichbar gelten — **gedeckelt und mit Ablauf** (B-753).
///
/// **Warum es diesen Typ gibt.** Die erste Fassung der Ersatzkette merkte sich gescheiterte
/// Adressen in einem nackten `Set`. Das hatte zwei Fehler, die beide erst im Zielszenario
/// wehtun — ein Katalog mit 50.000 Titeln:
///
/// 1. **Jeder Fehlschlag galt fuer immer.** Ein einziger Netzaussetzer waehrend des Scrollens
///    verdraengte ein voellig intaktes Anbieter-Cover bis zum App-Neustart durch ein
///    TMDB-Plakat — das Gegenteil der Entscheidung „Anbieter zuerst".
/// 2. **Die Menge wuchs unbegrenzt**, obwohl genau derselbe Speicher seine Trefferlisten
///    ausdruecklich deckelt.
///
/// Beides loest dieser Typ an einer Stelle, statt die Regel ueber Aufrufer zu verteilen.
///
/// **Die Ablaufregel folgt der Fehlerart** (siehe `PosterFailureKind`):
///
/// - `.definitive` sperrt **dauerhaft**. Die Gegenstelle hat geantwortet, und die Antwort war
///   kein Bild. Ein Ablauf brächte hier nichts ausser einer Kachel, die alle paar Minuten kurz
///   leer wird, bevor sie wieder auf denselben Ersatz zurueckfaellt.
/// - `.transient` sperrt **auf Zeit**. Die Adresse bekommt danach eine zweite Chance.
///
/// **Und wiederholte Aussetzer werden dauerhaft.** Ohne diese Eskalation flackerte eine Adresse,
/// die dauerhaft gar nicht antwortet, bei jedem Ablauf erneut auf: Kachel leer, acht Sekunden
/// Frist, wieder Ersatz. Nach `strikesUntilDefinitive` Aussetzern derselben Adresse gilt sie
/// deshalb als endgueltig. Dasselbe Muster traegt `CardArtworkLoader` schon fuer seinen
/// Netz-Cooldown; zwei verschiedene Antworten auf dieselbe Frage waeren die stille Abweichung,
/// die dieses Projekt schon mehrfach bezahlt hat.
///
/// **Verdraengt wird in Einfuegereihenfolge**, mit demselben Lesezeiger-Trick wie
/// `ArtworkURLCache` — Begruendung dort. Gelesen wird aus dem Aufbau der Ansicht heraus; ein
/// echtes LRU muesste beim Lesen schreiben und triebe `@Observable` in eine Endlosschleife.
public struct PosterFailureMemo: Sendable {
    /// Dieselbe Groessenordnung wie `ArtworkURLCache` — der Deckel ist auch hier ein
    /// Sicherheitsnetz, kein Betriebsmittel. Wer ihn erreicht, hat in einer Sitzung mehr kaputte
    /// Bildadressen gesehen, als eine Sitzung plausibel hergibt.
    public static let defaultCapacity = 10_000
    /// Fuenf Minuten. Lang genug, dass ein Funkloch oder ein kurzer Anbieter-Aussetzer nicht
    /// sofort wiederkehrt, kurz genug, dass eine erholte Adresse noch in derselben Sitzung
    /// zurueckkommt.
    public static let defaultTransientLifetime: Duration = .seconds(300)
    /// Beim zweiten Aussetzer derselben Adresse ist es kein Aussetzer mehr.
    public static let defaultStrikesUntilDefinitive = 2

    private struct Entry {
        /// `nil` heisst dauerhaft.
        var expiresAt: ContinuousClock.Instant?
        var transientStrikes: Int
    }

    private let capacity: Int
    private let transientLifetime: Duration
    private let strikesUntilDefinitive: Int
    private var entries: [String: Entry] = [:]
    private var insertionOrder: [String] = []
    private var head = 0
    /// **Der Ablauf als Ereignis**. `isUnavailable` vergleicht nur eine Uhr —
    /// und vergehende Zeit ist keine Aenderung, die ein Beobachter bemerken koennte. Eine Kachel,
    /// die waehrend der Sperre auf TMDB umgestellt wurde, behielte ihr Ersatzbild deshalb, bis
    /// sie zufaellig aus einem anderen Grund neu gezeichnet wird — die zugesagte Rueckkehr des
    /// Anbieter-Covers waere Glueckssache.
    ///
    /// Wer den Ablauf terminiert, meldet ihn hier. Der Zaehler ist Teil des Wertes, also aendert
    /// sich damit der Speicher selbst — jeder, der ihn ohnehin liest, erfaehrt davon, ohne dass
    /// ein zweiter Beobachtungsweg entstehen muss.
    private var expiryGeneration = 0

    public init(
        capacity: Int = PosterFailureMemo.defaultCapacity,
        transientLifetime: Duration = PosterFailureMemo.defaultTransientLifetime,
        strikesUntilDefinitive: Int = PosterFailureMemo.defaultStrikesUntilDefinitive
    ) {
        self.capacity = max(1, capacity)
        self.transientLifetime = transientLifetime
        // Eine Schwelle unter eins liesse den ersten Aussetzer sofort dauerhaft werden und machte
        // die Unterscheidung sinnlos.
        self.strikesUntilDefinitive = max(1, strikesUntilDefinitive)
    }

    public var count: Int { entries.count }

    /// Vermerkt einen Fehlschlag. Ein leerer Wert ist keine Adresse und wird ignoriert — sonst
    /// verwandelte ein Anbieter mit leerem Bildfeld jeden Titel ohne Bild in einen Eintrag.
    ///
    /// Liefert zurueck, wann dieser Eintrag ablaeuft — `nil` heisst dauerhaft (oder: es wurde
    /// nichts vermerkt). Der Aufrufer braucht das, um den Ablauf zu terminieren, ohne dafuer den
    /// ganzen Speicher durchsuchen zu muessen.
    @discardableResult
    public mutating func record(
        _ urlString: String, kind: PosterFailureKind, now: ContinuousClock.Instant
    ) -> ContinuousClock.Instant? {
        guard !urlString.isEmpty else { return nil }
        var entry = entries[urlString] ?? Entry(expiresAt: now, transientStrikes: 0)
        switch kind {
        case .definitive:
            entry.expiresAt = nil
        case .transient:
            entry.transientStrikes += 1
            entry.expiresAt = entry.transientStrikes >= strikesUntilDefinitive
                ? nil
                : now.advanced(by: transientLifetime)
        }
        // **Ein erneuter Vermerk rueckt den Eintrag nicht nach hinten** (Muster `ArtworkURLCache`):
        // sonst waere die Reihenfolge doch wieder eine Zugriffsreihenfolge, und eine dauerhaft
        // sichtbare kaputte Kachel setzte sich gegen alle anderen fest.
        if entries.updateValue(entry, forKey: urlString) == nil {
            insertionOrder.append(urlString)
        }
        evictIfNeeded()
        return entry.expiresAt
    }

    /// Die frueheste noch ausstehende Frist — `nil`, wenn keine mehr aussteht. Dauerhafte
    /// Eintraege und bereits abgelaufene zaehlen nicht mit.
    ///
    /// Bewusst eine Suche und kein mitgefuehrtes Minimum: Sie laeuft nur, wenn eine Frist
    /// tatsaechlich abgelaufen ist — also hoechstens einmal je Sperrfenster. Im haeufigen Weg
    /// (ein neuer Vermerk) genuegt der Rueckgabewert von `record`, dort wird nichts durchsucht.
    public func nextExpiry(after now: ContinuousClock.Instant) -> ContinuousClock.Instant? {
        var earliest: ContinuousClock.Instant?
        for entry in entries.values {
            guard let expiresAt = entry.expiresAt, expiresAt > now else { continue }
            if earliest.map({ expiresAt < $0 }) ?? true { earliest = expiresAt }
        }
        return earliest
    }

    /// Meldet, dass eine Frist abgelaufen ist — siehe `expiryGeneration`. Aendert keine
    /// Verfuegbarkeit; die ergibt sich weiterhin allein aus der Uhr.
    public mutating func noteExpiryElapsed() {
        expiryGeneration &+= 1
    }

    /// Gilt diese Adresse gerade als unerreichbar? **Reiner Lesezugriff** — abgelaufene Eintraege
    /// werden hier NICHT entfernt, weil diese Frage aus dem Aufbau der Ansicht heraus gestellt
    /// wird. Sie verschwinden ueber die Verdraengung.
    public func isUnavailable(_ urlString: String?, now: ContinuousClock.Instant) -> Bool {
        guard let urlString, !urlString.isEmpty, let entry = entries[urlString] else { return false }
        guard let expiresAt = entry.expiresAt else { return true }
        return now < expiresAt
    }

    private mutating func evictIfNeeded() {
        while entries.count > capacity, head < insertionOrder.count {
            let oldest = insertionOrder[head]
            head += 1
            entries.removeValue(forKey: oldest)
        }
        if head >= capacity {
            insertionOrder.removeFirst(head)
            head = 0
        }
    }
}
