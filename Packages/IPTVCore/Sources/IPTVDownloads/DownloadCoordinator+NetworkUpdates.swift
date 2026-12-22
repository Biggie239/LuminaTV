import Foundation
import IPTVModels
import Synchronization

/// **Die Netzlage samt der Nummer, unter der sie entstanden ist** (B-719).
///
/// Die Nummer beantwortet genau eine Frage: Ist diese Aussage die jüngste, die der Pfadmonitor
/// erzeugt hat? Sie wird beim Erzeugen vergeben — im Monitor-Rückruf, der auf einer seriellen
/// Reihe läuft — und ist damit die einzige Stelle, an der die Reihenfolge überhaupt feststeht.
///
/// **Die drei Felder gehören zusammen und werden zusammen gelesen.** Einzelabfragen könnten ein
/// Tripel aus verschiedenen Beobachtungen ergeben; die Aussage wäre dann von keiner davon.
public struct DownloadNetworkObservation: Sendable, Equatable {
    public let networkClass: DownloadNetworkClass
    public let revision: UInt64
    /// **Wie oft die Klasse insgesamt gewechselt hat**.
    ///
    /// Sie beantwortet die Frage, die der Endwert allein nicht beantworten kann: Ist seit der
    /// letzten Lesung eine Klassengrenze überschritten worden? Wechselt das Netz schnell hin und
    /// zurück, liest der Koordinator nur den Endwert — und der ist derselbe wie zuvor. Ohne diese
    /// Zahl sähe er keinen Wechsel, obwohl zwei stattgefunden haben und der laufende Transfer
    /// genau daran gestorben sein kann.
    public let classBoundaries: UInt64

    public init(networkClass: DownloadNetworkClass, revision: UInt64, classBoundaries: UInt64) {
        self.networkClass = networkClass
        self.revision = revision
        self.classBoundaries = classBoundaries
    }
}

/// Die Netzlage **an der Quelle**, bewusst synchron.
///
/// Ein `async` Ablesen hätte den Zweck verfehlt: Zwischen Ablesen und Entscheiden läge ein
/// Wartepunkt, und genau dort entsteht die Veraltung, gegen die dieser Weg gebaut ist. Die Naht
/// liest deshalb eine sperrgeschützte Box ohne Aktorwechsel; sie trifft keine Entscheidung.
public typealias DownloadNetworkClassQuery = @Sendable () -> DownloadNetworkObservation?

/// **Die Box, in die der Pfadmonitor schreibt und aus der der Koordinator liest.**
///
/// Sie steht hier und nicht im App-Target, obwohl nur die App sie füllt: Sie ist die andere Hälfte
/// der Naht darüber, und zwei getrennte Fassungen — eine produktive und eine für Tests — wären
/// zwei Beschreibungen derselben Sache. Die Nummernvergabe ist der ganze Inhalt und gehört an die
/// Stelle, an der sie geprüft werden kann.
///
/// **Sie entscheidet nichts.** Auch eine unveränderte Klasse ist eine neue Beobachtung; ob daraus
/// ein Wechsel folgt, beurteilt allein der Koordinator.
public final class DownloadNetworkObservationBox: Sendable {
    private let state = Mutex<DownloadNetworkObservation?>(nil)

    public init() {}

    /// Schreibt eine Beobachtung nieder und vergibt ihre Nummer — aufzurufen dort, wo die
    /// Reihenfolge feststeht, also im seriellen Rückruf des Monitors.
    ///
    /// **Die Grenzzahl steigt nur bei einem echten Klassenwechsel**; die allererste Aufzeichnung
    /// zählt mit, weil sie von „unbekannt" kommt. Damit überlebt ein schneller Wechsel hin und
    /// zurück das Zusammenfallen zweier Aufzeichnungen: Der Endwert verschweigt ihn, die Zahl nicht.
    public func record(_ networkClass: DownloadNetworkClass) {
        state.withLock { observation in
            let grenzen = (observation?.classBoundaries ?? 0)
                &+ (observation?.networkClass == networkClass ? 0 : 1)
            observation = DownloadNetworkObservation(
                networkClass: networkClass,
                revision: (observation?.revision ?? 0) &+ 1,
                classBoundaries: grenzen
            )
        }
    }

    /// Klasse, Nummer und Grenzzahl als **ein** Zugriff: Einzelablesungen ergäben ein Tripel, das
    /// zu keiner der Beobachtungen gehört.
    public var current: DownloadNetworkObservation? { state.withLock { $0 } }

    /// Die Naht, wie der Koordinator sie bekommt. Sie hält die Box am Leben; die Box hält
    /// niemanden, ein Kreis kann also nicht entstehen.
    public var query: DownloadNetworkClassQuery { { [self] in current } }
}

extension DownloadCoordinator {
    /// Fortlaufende Netzlage für sichtbare Oberflächen.
    ///
    /// Der aktuelle Wert wird beim Abonnieren sofort geliefert, falls der Pfadmonitor schon eine
    /// Aussage gemacht hat. Danach bleibt der Strom offen. `bufferingNewest(1)` verhindert, dass
    /// schnelle Pfadwechsel eine unbeschränkte UI-Warteschlange aufbauen.
    public func networkClassUpdates() -> AsyncStream<DownloadNetworkClass> {
        let observerID = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: DownloadNetworkClass.self,
            bufferingPolicy: .bufferingNewest(1)
        )
        continuation.onTermination = { [weak self] _ in
            // Die View-`.task` beendet ihre Iteration bei Cancellation. Der kurze Actor-Hop
            // entfernt dann genau ihr Abonnement; ein verschwundener Screen hält nichts offen.
            Task { await self?.removeNetworkClassObserver(observerID) }
        }
        networkClassObservers[observerID] = continuation
        if let networkClass { continuation.yield(networkClass) }
        return stream
    }

    /// **Die Netzlage wird gelesen, nicht zugestellt** (B-684-Muster).
    ///
    /// Die App meldet nur noch, **dass** sich etwas geändert hat; **was** gilt, liest diese Stelle
    /// selbst — und zwar im selben ununterbrochenen Abschnitt, in dem sie darüber entscheidet.
    ///
    /// **Warum das nötig ist:** Der Pfadmonitor erzeugt seine Meldungen seriell, aber jede fährt
    /// in einem eigenen unstrukturierten Task zum Aktor; ihre Ankunft ist damit ungeordnet, und
    /// der Aktor ist ausgerechnet dann besetzt, wenn es darauf ankommt — er steckt im
    /// Registry-Schreiben des Transportfehlers. Eine Meldung „immer noch WLAN", die VOR dem
    /// Wechsel erzeugt wurde und NACH dem Fehler ankommt, widerlegte so den Nachzügler-Merker,
    /// obwohl der Wechsel längst erzeugt war: Die Zeile blieb dauerhaft „Fehlgeschlagen".
    ///
    /// Ein zugestellter Wert samt Nummer allein hätte das nicht geschlossen. Er schützt gegen
    /// *überholte* Zustellung, aber nicht gegen eine *geordnete, beim Entscheiden veraltete* — und
    /// genau die ist der häufigere Fall, weil Pfadmeldungen an Übergängen gebündelt kommen.
    /// **Der Grenzstand, den die Quelle JETZT trägt** — verarbeitet oder nicht.
    ///
    /// Er ist der eine Bezugspunkt für die Frage „hat sich unter diesem Versuch das Netz
    /// geändert": beim Start abgelesen, beim Scheitern verglichen. Ohne Quelle — nur im Paket-Test
    /// — gilt der eigene verarbeitete Stand; dort meldet der Aufrufer direkt, es kann also nichts
    /// unverarbeitet in einer Box liegen.
    func sourceBoundaries() -> UInt64 {
        max(networkClassQuery?()?.classBoundaries ?? 0, networkClassBoundaries)
    }

    public func refreshNetworkClass() async {
        guard let observation = networkClassQuery?() else { return }
        await applyNetworkClass(
            observation.networkClass,
            revision: observation.revision,
            boundaries: observation.classBoundaries
        )
    }

    /// Direkter Einstieg **innerhalb des Pakets**; produktiv liest die App-Grenze ihre Quelle über
    /// `refreshNetworkClass`. Die Grenzzahl wird hier aus dem Vergleich mit dem eigenen Stand
    /// geprägt. Das genügt auf diesem Weg: Wer direkt meldet, wird sofort verarbeitet — es fällt
    /// nichts zusammen.
    ///
    /// **Bewusst nicht öffentlich** (B-719): Er prägt Ordnungsnummer und Grenzzahl nach einer
    /// anderen Regel als die Box, die der Pfadmonitor beschreibt. Beide Wege auf demselben
    /// Koordinator zu benutzen ließe die Nummern kollidieren, und der Reihenfolge-Schutz im
    /// Entscheidungskern verwürfe dann stillschweigend echte Beobachtungen. Außerhalb des Pakets
    /// gibt es deshalb nur den einen Weg.
    func networkClassChanged(_ networkClass: DownloadNetworkClass) async {
        await applyNetworkClass(
            networkClass,
            revision: networkClassRevision &+ 1,
            boundaries: networkClassBoundaries &+ (self.networkClass == networkClass ? 0 : 1)
        )
    }

    /// Der Entscheidungskern. **Prüfung und Übernahme beider Zähler liegen vor jedem Wartepunkt**,
    /// also atomar: Zwei Meldungen können den Pegel nicht durch vertauschte Ankunft zurückdrehen,
    /// und eine Aufzeichnung, die während der Entscheidung entsteht, bildet ihr eigenes Delta für
    /// die nächste Lesung.
    private func applyNetworkClass(
        _ networkClass: DownloadNetworkClass, revision: UInt64, boundaries: UInt64
    ) async {
        guard revision > networkClassRevision else { return }
        let grenzenSeither = boundaries &- networkClassBoundaries
        networkClassRevision = revision
        networkClassBoundaries = boundaries
        // **Die allererste Meldung ist eine Basislinie, kein Wechsel**. Bis
        // hierher weiß der Koordinator nichts über das Netz; „von nichts auf WLAN" ist keine
        // Aussage darüber, dass sich für einen laufenden Auftrag etwas geändert hätte.
        let wasUnknown = self.networkClass == nil
        // **Gefragt ist nicht „ein anderer Wert", sondern „eine überschrittene Grenze"**.
        // Ein Wechsel hin und zurück endet beim alten Wert; der Vergleich
        // zweier Momentaufnahmen sähe ihn nicht, obwohl das Netz zweimal gewechselt hat und der
        // laufende Transfer genau daran gestorben sein kann.
        let didChange = grenzenSeither > 0
        let wertGeaendert = self.networkClass != networkClass
        self.networkClass = networkClass
        if didChange {
            // **Die Netz-Epoche endet mit der Netzklasse** (B-676 PR B, ADR 0004). Alles, was über
            // Synthese in diesem Netz bekannt war, gilt im nächsten nicht mehr — eine
            // synthetisierte Adresse ist nur dort routbar, wo sie entstanden ist.
            //
            // **Ein anderes Netz DERSELBEN Klasse erkennt sie bewusst nicht** (Nutzerentscheid
            // 2026-08-08): Dafür gäbe es auf iOS kein ehrliches Signal — die WLAN-Kennung braucht
            // eine Standortberechtigung, und eine Pfad-Gleichheit schlüge bei jedem
            // Funkzellen-Rauschen an und tötete gesunde Transfers. Der verbleibende Fall steht als
            // Grenze in ADR 0004 und endet unter der 24-Stunden-Frist.
            // Die endende Epoche wird gemerkt, bevor sie ersetzt wird: Ein Scheitern, das ihr
            // zugeordnet ist, war in Wahrheit dieser Wechsel (B-719, Signalordnung).
            //
            // **Anlegen und Säen sind ein Schritt** (B-719): Die persistierten Merker gelten
            // netzunabhängig weiter — sie behaupten nichts über das aktuelle Netz —, und die neue
            // Epoche muss sie deshalb wieder mitbekommen. Das steckt in `rotateHealingEpoch()`,
            // damit eine künftige zweite Rotationsstelle das Säen nicht vergessen kann.
            rotateHealingEpoch()
            // **Gestempelt wird nur die alleinstehende Basislinie**.
            // Zeichnet der Monitor zwischen Adoption und erster Lesung sowohl die Anfangsklasse als
            // auch einen echten Wechsel auf, fallen beide zu einer Lesung zusammen — dann ist der
            // übernommene Auftrag nachweislich unter einem echten Wechsel gelaufen, und es ist
            // überhaupt nichts nachzustempeln. Er behält seinen niedrigeren Geburtsstand und wird
            // beim nächsten Transportfehler zu Recht wiedereingereiht. Dasselbe gilt für
            // `startupBoundaries`: Bleibt es in diesem Fall stehen, gilt für jede spätere Adoption
            // dieselbe richtige Antwort, denn ein adoptierter Auftrag ist älter als jede Grenze,
            // die dieser Lauf gesehen hat.
            if wasUnknown, grenzenSeither == 1 {
                // **Basislinie statt Wechsel**: Die Epoche rotiert weiterhin —
                // daran hängt B-676, und eine synthetisierte Adresse aus einer unbekannten Netzlage
                // gäbe es ohnehin nicht. Aber der Startabgleich hat einen laufenden Auftrag
                // womöglich schon adoptiert und ihm die Epoche VOR dieser Meldung mitgegeben. Ohne
                // das Nachstempeln sähe sein erster gewöhnlicher Transportfehler wie ein
                // Netzwechsel aus, und ein Transfer mit Fortschritt finge grundlos bei null an.
                //
                // Nachgestempelt wird am laufenden Versuch, nicht am Adoptionsweg: Das trifft auch
                // die Bekräftigungspfade, die dessen Geburts-Epoche weitertragen. Ein späterer
                // ECHTER Wechsel rotiert danach normal weiter — der legitime Fall bleibt erhalten.
                //
                // **Derselbe Wert wird zum Anfangsstand des Laufs**. Der
                // Startabgleich suspendiert mehrfach, und der Pfadmonitor läuft schon — diese
                // Verarbeitung kann also VOR der Adoption stattfinden, und dann liefe das
                // Nachstempeln hier ins Leere. Die Adoption liest deshalb nicht den dann aktuellen
                // Stand, sondern diesen: Er gilt unabhängig davon, wann sie läuft.
                activeAttempt?.bornAtBoundaries = boundaries
                startupBoundaries = boundaries
                // Offene Merker sind hier nichts zu räumen: Ein Fehler vor der ersten Netzlage
                // legt gar keinen mehr an — die Bedingung sitzt an der
                // Entstehung statt am Verfall. Ein Verfallszweig hier wäre toter Code.
            } else {
                // **Der Beleg gehört vor den ersten Wartepunkt**: Ab hier kann
                // keine spätere Pfadmeldung die Korrektur mehr wegräumen.
                claimFailureRequeues(boundaries: boundaries)
            }
            logDownloadNetworkClass(networkClass, boundaries: grenzenSeither)
            // Nur bei tatsächlich anderem Wert: Ein koaleszierter Wechsel hin und zurück rotiert
            // die Epoche zu Recht, hat den Oberflächen aber nichts Neues zu sagen.
            if wertGeaendert {
                for observer in networkClassObservers.values {
                    observer.yield(networkClass)
                }
            }
            // **Der Wechsel in eine teure Netzlage ist der zweite Anlass für die Erste-Byte-Frist**
            // (B-676). Ein Transfer, der im WLAN auf der Mobilfunk-Sitzung beginnt und
            // vor seinem ersten Byte auf Mobilfunk wechselt, darf weiterlaufen — die Sitzung deckt
            // beide Pfade — und liefe ohne diese Zeile in genau den stummen Hänger, für den es die
            // Frist gibt: Bis zur 24-Stunden-Grenze bliebe die Zeile auf „Wird geladen".
            //
            // Ob er inzwischen doch Bytes bekommen hat, wird hier NICHT beurteilt: Diese Frage
            // beantwortet der Fristablauf, und zwar beim System. Zwei Stellen mit derselben
            // Beurteilung liefen früher oder später auseinander.
            if let active = activeAttempt {
                armFirstByteDeadline(
                    attemptID: active.id, pool: active.pool, networkClass: networkClass
                )
                // **An jeder überschrittenen Grenze**, nicht am Endwert. Ein zusammengefallener
                // Rundlauf (WLAN → Mobilfunk → WLAN) ändert den Pegel nicht, beendet aber die
                // Epoche. Ohne Entschärfen bliebe eine in-flight Erlaubnis gültig und der
                // bedingte Abbruch tötete den Transfer. Der Durchlauf darunter schärft neu,
                // sobald der Endwert wieder unbeschränkt ist.
                disarmSynthesizedPathWatch(attemptID: active.id)
                // **Dieselbe Räum-Pflicht für die Fortschritts-Frist des teuren Pfads**
                // (B-735 PR 2, an jeder überschrittenen Grenze statt am Endwert, aus demselben
                // Grund wie oben): Ein zusammengefallener Rundlauf beendet auch ihre Epoche, und
                // eine in-flight Erlaubnis dürfte sonst noch abbrechen, während niemand mehr
                // zusieht.
                disarmProgressStallWatch(attemptID: active.id)
                // Nach einer Klassengrenze ist Stillstand kein Beleg mehr für einen fremd belegten
                // Zugang (B-859): Der Pfad hat gewechselt, und das ist die nächstliegende Ursache.
                // Die Wache wird nicht neu geschärft — ihr Schärf-Anlass verlangt, dass seit dem
                // Beginn des Versuchs keine Grenze lag.
                disarmContentionWatch(attemptID: active.id)
                // **Schärf-Anlass S2 der Fortschritts-Frist** (B-735 PR 2): Landet der Endwert auf
                // `expensive` und liegt der aktive Versuch auf der mobilfunkfähigen Sitzung, prüft
                // dieser Zweig den Bestand beim Transport. `> 0` schärft die Fortschritts-Frist;
                // `== 0` schärft bewusst NICHT — dafür ist die Erste-Byte-Frist zuständig, die
                // oben unbedingt geschärft wurde. Zwei Fristen auf denselben Null-Byte-Fall wären
                // eine zweite Beurteilung derselben Frage.
                if networkClass == .expensive, active.pool == .allowsCellular,
                   let baseline = await transport.receivedByteCount(attemptID: active.id),
                   baseline > 0 {
                    await armProgressStallWatch(
                        attemptID: active.id, pool: active.pool, baseline: baseline
                    )
                }
            }
            // **Der Durchlauf hängt an einer echten Änderung** (B-681). Er stand bis 2026-08-10
            // außerhalb dieser Klammer und lief damit bei JEDER Pfadmeldung — im Leerlauf gemessen
            // alle 13–27 Sekunden, rund 50 in einer Sitzung. Jeder Durchlauf liest den gesamten
            // Download-Bestand ohne Prädikat; bei drei Zeilen folgenlos, bei einer vollen
            // Bibliothek nicht.
            //
            // Die Absicht stand schon im App-Target: „Die Unterdrückung unveränderter Meldungen
            // sitzt im Paket, nicht hier" (`DownloadService`, B-683). Sie war nur nie auf den
            // Durchlauf angewendet — Epoche, Protokoll und Oberflächen hingen längst an
            // `didChange`.
            //
            // **Warum dadurch kein Anstoß verlorengeht**, gegen die Aufrufer geprüft statt
            // angenommen: Jeder andere Anlass ruft `schedulePass()` selbst — die Intents (Start,
            // Wiederholung, Abbruch, Entfernen, Mobilfunk-Freigabe), die Endereignisse und der
            // Startabgleich. Insbesondere setzt `run()` `schedulerIsReady` und ruft unmittelbar
            // danach selbst einen Durchlauf; die frühere Fassung verließ sich dafür nicht auf die
            // Pfadmeldung. Und die erste Meldung überhaupt ist immer eine Änderung, weil
            // `networkClass` bis dahin `nil` ist.
            await schedulePass()
            // Zuletzt, damit ein regulär gestarteter Durchlauf Vorrang hat: Die Korrektur ist der
            // Nachzügler-Fall, nicht der Normalweg. Dass sie hinter einem Wartepunkt steht, ist
            // jetzt folgenlos — der Beleg ist oben schon entnommen.
            await redeemClaimedFailureRequeues()
        } else {
            // **Eine Pfadmeldung OHNE Wechsel widerlegt den Merker**: Er behauptet
            // „zu diesem Fehler ist eine Wechselmeldung unterwegs". Meldet der Monitor stattdessen
            // dieselbe Klasse, gab es keinen Partner — der Fehler war ein gewöhnlicher.
            //
            // Ohne diesen Verfall überlebte er bis zum **nächsten** Wechsel, und der fände Stunden
            // später dieselbe Epoche vor: Eine längst gescheiterte Zeile liefe unvermittelt wieder
            // an, im Zweifel über Mobilfunk. Kein geratenes Zeitfenster nötig — der Monitor meldet
            // im Leerlauf alle 13–27 s (B-681), die Lebensdauer ist damit von selbst kurz.
            //
            // **Bewusst nur die noch unbelegten**: Ein belegter Merker hat
            // seinen Wechsel bereits vorgefunden; ihn hier zu räumen hieße, den Beleg von einer
            // Meldung widerrufen zu lassen, die gar nichts über ihn aussagt. Genau daran fiel die
            // Korrektur bisher aus.
            pendingFailureRequeues.removeAll()
        }
    }

    private func removeNetworkClassObserver(_ id: UUID) {
        networkClassObservers.removeValue(forKey: id)
    }
}
