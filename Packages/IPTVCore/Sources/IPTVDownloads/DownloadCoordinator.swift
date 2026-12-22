import Foundation
import IPTVModels
import IPTVSync

/// Der Betrieb der Downloads: Er konsumiert den Ereignisstrom des Transports **streng
/// sequenziell**, führt die Warteschlange und bringt beim Start Registry, Platte und
/// Systemaufträge zur Deckung.
///
/// **Die Aufrufrichtungen sind Absicht und einseitig:** Die UI ruft hier hinein; von hier gehen
/// Aufrufe an Registry, Ablage, Transport, Resolver und Quellen. Der Transport meldet
/// ausschließlich über den Ereignisstrom zurück, die Registry ruft niemanden. Damit gibt es
/// keinen Weg, auf dem eine Zustandsänderung an der einen Tür vorbeikäme.
///
/// **Sequenziell heißt: ein Ereignis ist fertig behandelt, bevor das nächste gelesen wird** —
/// inklusive Persistierung, Dateiarbeit und etwaigem Folgestart. Genau daraus folgt die
/// Quittungsordnung weiter unten, ohne dass irgendwo ein Zähler mitgeführt werden müsste.
public actor DownloadCoordinator {
    let registry: DownloadRegistry
    /// Die eine atomare Löschanfrage. Als eigene Befehlsnaht lässt sich im Regressionstest
    /// beweisen, dass ein Terminalereignis NACH Beginn des öffentlichen Löschaufrufs gewinnt.
    let removalRequest: RemovalRequestOperation
    /// Der finale, fehlbare SwiftData-Schritt, und sein Geschwister für die Netzwechsel-Korrektur
    /// — beide als Naht, damit ein Test Wiederholung und Sperrverhalten belegen kann.
    let removalFinalization: RemovalFinalizationOperation
    let failureCorrection: FailureCorrectionOperation
    let activationAttemptLookup: DownloadActivationAttemptLookup
    let activationRestartRequest: DownloadActivationRestartRequest
    let activationWithdrawalRequest: DownloadActivationWithdrawalRequest
    /// Die Lage der App an der Quelle (B-684); fehlt sie — nur im Test —, gilt der Pegel.
    let appPhaseQuery: DownloadAppPhaseQuery?
    let fileStore: any DownloadFileStoring
    let transport: any DownloadTransporting
    let resolver: any DownloadURLResolving
    let sources: any DownloadSourceProviding
    /// Die Verbindungsgrenze je Quelle (B-859); nur `.single` löst Sperre, Wache und Abbruch-
    /// Erkennung aus.
    let connectionLimits: any ConnectionLimitProviding
    let deadlines: any DownloadDeadlineScheduling
    /// Der Wecker der Zugangs-Wache (B-859). Produktiv derselbe wie `deadlines`; `nil` schaltet die
    /// Wache ab. Der interne Aufbau der Tests lässt ihn weg, damit die vielen Fristen-Tests ihre
    /// Zählung behalten — wer die Wache prüft, reicht einen eigenen Wecker herein.
    let contentionDeadlines: (any DownloadDeadlineScheduling)?
    /// Die Nähte des Heilwegs und die Client-Kennung, mit der er fragt (B-676 PR B) —
    /// ausführlich in `DownloadCoordinator+Healing`.
    let redirects: any DownloadRedirectProbing
    let synthesizer: any DownloadAddressSynthesizing
    let clientName: String
    let clientVersion: String
    /// Was über die aktuelle Netz-Epoche bekannt ist; bei jedem Klassenwechsel verworfen.
    /// **Nie direkt zuweisen** — `rotateHealingEpoch()` in `+Healing` legt sie neu an.
    var healingEpoch = DownloadHealingEpoch()

    /// **Was der Koordinator über das Netz weiß** — an der Quelle gelesen, nie geraten (B-719).
    ///
    /// `networkClass` bleibt `nil` bis zur ersten Pfadmeldung; solange tut der Scheduler nichts,
    /// denn eine Behauptung ohne Grundlage wäre schlimmer als eine Sekunde Warten. Die Naht liest
    /// die Quelle beim Entscheiden (`refreshNetworkClass`); `nil` nur im Paket-Test. Die
    /// Ordnungsnummer verwirft überholte Zustellungen wie `appActivityRevision` für die App-Lage.
    /// Der Grenzstand zählt echte Klassenwechsel — sein Zuwachs, nicht der Wertvergleich,
    /// beantwortet, ob seither gewechselt wurde. Die Uhr trägt allein die Haltbarkeit des Merkers.
    var networkClass: DownloadNetworkClass?
    let networkClassQuery: DownloadNetworkClassQuery?
    let now: DownloadMonotonicNow
    var networkClassRevision: UInt64 = 0
    var networkClassBoundaries: UInt64 = 0
    /// **Der Anfangsstand dieses Laufs** und damit der Geburtsstand jedes
    /// **adoptierten** Auftrags — der ist älter als alles, was dieser Koordinator je beobachtet hat.
    /// Damit hängt die Zuweisung an keinem Zeitpunkt mehr: Ob eine Beobachtung vor oder nach der
    /// Adoption verarbeitet wird, ändert nichts. Drei Runden lang wurde genau dieser Stand aus
    /// einem beweglichen Wert zu einem rennabhängigen Zeitpunkt gelesen; jede verengte das Rennen,
    /// keine beseitigte es. **Gesetzt beim Seeding, höchstens einmal nachgezogen** (Basislinie).
    /// Gelesen nur für einen Auftrag, den dieser Koordinator noch nicht selbst gestartet hat.
    var startupBoundaries: UInt64 = 0
    /// Sichtbare Oberflächen bekommen dieselbe Netzlage wie der Scheduler. Der Actor besitzt die
    /// Continuations, damit Registrierung, erste Momentaufnahme und spätere Änderungen nicht
    /// gegeneinander laufen können.
    var networkClassObservers: [UUID: AsyncStream<DownloadNetworkClass>.Continuation] = [:]

    /// Erst nach dem Startabgleich darf der Scheduler einen Versuch beanspruchen: Der Abgleich
    /// arbeitet mit einer Momentaufnahme der Systemaufträge, und ein währenddessen begonnener
    /// Versuch erschiene ihr später fälschlich als verwaist.
    var schedulerIsReady = false
    /// **Der Nachzügler-Merker** (B-719, Signalordnung): gewöhnlich verbuchte Transportfehler samt
    /// dem Grenzstand und dem Zeitpunkt ihrer Entstehung. **Belegt** heißt: Der zugehörige
    /// Netzwechsel ist eingetroffen, die Korrektur steht noch aus. Der vollständige Vertrag steht
    /// als geschlossene Liste bei `claimFailureRequeues` in `DownloadCoordinator+TerminalEvents`.
    var pendingFailureRequeues: [UUID: DownloadFailureRequeueMarker] = [:]
    var claimedFailureRequeues: Set<UUID> = []
    /// Ein terminales Systemereignis darf nicht als verarbeitet gelten, solange sein Übergang
    /// nicht dauerhaft gespeichert ist. In diesem Fall endet der Lauf ohne Hintergrund-Quittung;
    /// der nächste Start gleicht den persistierten Zustand erneut ab.
    var eventPersistenceFailed = false

    /// Der eine laufende Versuch samt der Sitzung, auf der er liegt. Die Sitzung steht hier und
    /// nicht an der Zeile, weil sie eine Eigenschaft des Systemauftrags ist: Sie entsteht bei
    /// `begin` bzw. wird beim Startabgleich aus den vorgefundenen Aufträgen gelesen. Die
    /// Zeilen-Freigabe kann abweichen — genau das ist der Fall, den die Verdrängung erkennen muss.
    var activeAttempt: ActiveAttempt?

    /// Ob die App im Vordergrund ist (B-684) — nur ein Auslöser, nie ein Zeilenzustand; Vorgabe
    /// „nicht aktiv" ist die sichere Richtung. Begründung in `DownloadCoordinator+AppActivation`.
    var isAppActive = false
    /// Die jüngste angenommene Meldung der App-Grenze. Sie verhindert, dass zwei lose Tasks den
    /// Pegel durch vertauschte Ankunft zurückdrehen.
    var appActivityRevision: UInt64 = 0

    /// Der zuletzt **gespeicherte** Fortschritt — hier statt in der Registry, damit die Koaleszenz
    /// ohne Aktor-Wechsel entscheiden kann.
    var lastPersistedProgress: (attemptID: UUID, byteCount: Int64)?
    /// Der zuletzt an die **Anzeige** gemeldete Stand, ihr Empfänger und das letzte Glied der
    /// Zustellkette (B-678; Begründungen bei `publishProgress` und `deliverToSink`).
    var lastPublishedProgress: (attemptID: UUID, byteCount: Int64)?
    let progressSink: DownloadProgressSink?
    /// Best-effort-Spur eines ausdrücklich angetippten Retry. `nil` in Tests und auf tvOS;
    /// ihr Ausfall darf niemals Teil der Downloadentscheidung werden.
    let retryDiagnostics: DownloadRetryDiagnostics?
    var sinkDelivery: Task<Void, Never>?

    /// Die Fortschrittsbilanzen je Versuch (B-679 ④, entscheidet B-678).
    ///
    /// **Je Versuch ein Eintrag, nicht ein einzelner Zähler** — die Lehre aus sechs
    /// Fehlern derselben Klasse. Mit einem einzelnen Zähler war ständig zu entscheiden,
    /// *wem* er gerade gehört; jede Antwort darauf hat den nächsten Nachbarfall freigelegt.
    ///
    /// **Bewusst neben `lastPersistedProgress` statt darin:** Jener Merker wird von
    /// `withdrawPreemption` mitten im weiterlaufenden Transfer genullt; die Zählung dort
    /// anzuhängen hieße, sie mitten in der Messung zurückzusetzen.
    ///
    /// **Wachstum:** Ein Eintrag entsteht nur durch eine Fortschrittsmeldung und verschwindet mit
    /// der terminalen Meldung seines Versuchs; der Deckel darunter ist das Sicherheitsnetz.
    var progressCounters: [UUID: DownloadProgressCounters] = [:]

    /// Wiedergabe-Sperren je Datei. Reiner Prozessspeicher; geschrieben nur in `+PlaybackLease`.
    var playbackLeases: [UUID: Int] = [:]
    var pendingPlaybackLeases: Set<UUID> = []
    /// Wiedergabe-Sperren je Quelle (B-859 PR 2). Reiner Prozessspeicher; geschrieben nur in
    /// `+PlaybackHold`. Ein Eintrag existiert genau, solange mindestens eine Sperre gehalten wird.
    var playbackHolds: [String: Int] = [:]
    /// Welches Konto jede Sperre einer Quelle hält (`nil`: Kein Schutz nötig, Sperre war ein No-op),
    /// damit die Freigabe genau das zurückgibt, was der Erwerb genommen hat — auch wenn sich die
    /// Grenze dazwischen ändert.
    var holdAccountStacks: [UUID: [HoldSlot]] = [:]
    /// Zuletzt gelesene Grenze je Quelle: die synchrone Sicht für Pipeline und Wache.
    var limitBySource: [UUID: ConnectionLimit] = [:]
    /// Versuch → Quelle, solange der Versuch aktiv ist.
    var attemptSources: [UUID: UUID] = [:]
    /// Versuche, die gerade zwischen der letzten Sperrprüfung und dem Eintrag als `activeAttempt`
    /// stehen (Versuchskennung → Quelle). `beginPlaybackHold` wartet auf sie, statt „kein aktiver
    /// Versuch" zu melden, während der Systemauftrag schon entsteht. Siehe `+PlaybackHold`.
    var beginningAttempts: [UUID: UUID] = [:]
    /// Die laufende Pause je Konto. Spätere Erwerber treten ihr nur **vor dem Ablesebeginn** bei; danach
    /// warten sie sie nur ab und starten eine frische (`+PlaybackHold`, B-931 Restgrenze 3).
    var inFlightPauses: [String: InFlightPause] = [:]
    /// **Gebundene Sperren, die noch nicht eingerastet sind** (B-907 PR 3b). Ein Eintrag existiert
    /// nur während des Erwerbs unter einer widerrufbaren Startfreigabe: vom Zählercommit bis zum
    /// Einrasten oder zur Rücknahme. Ungebundene Sperren (`.unconditional`) tragen nie einen Eintrag.
    /// Geschrieben nur in `+PlaybackHold` und `+ConditionalHold`; `playbackHolds` und
    /// `holdAccountStacks` bleiben davon unberührt und zählen jede Sperre wie zuvor.
    var conditionalHolds: [UUID: ConditionalHold] = [:]
    /// **Versuche, deren Park-Übergang nicht gespeichert werden konnte** (B-907 PR 3b). Der Block
    /// liegt im Transport unter der alten Kennung; der Abgleich im nächsten Lauf führt die Zeile mit genau
    /// dieser Kennung nach `suspended`, statt sie nach `queued` mit neuer Kennung zu schicken. Reiner
    /// Prozessspeicher wie der Block selbst. **Lebenszyklus:** Der Merker endet mit dem Block
    /// (`discardResumeBlock`), nach erfolgreichem Abgleich, und im Abgleich, sobald Zeile oder Kennung nicht
    /// mehr passen. Nach einem Kaltstart sind Merker und Block beide weg.
    var unsavedParks: Set<UUID> = []
    /// **Läufe (`ActiveAttempt.runID`), für die ein Abbruch oder eine Zurückstellung am Transport
    /// ausgesprochen wurde** (oder zu denen kein Systemauftrag mehr existiert, B-968). Eine Zeile
    /// in `preempting` gilt im Pause-Durchlauf und in der Start-Auskunft nur mit diesem Vermerk als
    /// „schon angehalten“. Geräumt in `clearActiveAttempt`.
    var spokenCancellations: Set<UUID> = []
    /// **Läufe (`ActiveAttempt.runID`), deren Konto-Pause (`preempting`) ohne ausgesprochenen
    /// Abbruch blieb, weil das Speichern der Rücknahme scheiterte** (B-968). Die Absicht
    /// `.suspensionRequested` steht bereits dauerhaft an der Zeile; ein späterer Pause-Durchlauf
    /// darf den laufenden Transfer direkt anhalten (oder die Rücknahme erneut versuchen). Geräumt
    /// bei ausgesprochenem Abbruch, angenommener/abgewiesener Rücknahme und in `clearActiveAttempt`.
    var unsavedAccountBlockWithdrawals: Set<UUID> = []
    var beginningWaiters: [CheckedContinuation<Void, Never>] = []

    /// **Fremdbelegung durch andere eigene Geräte** (B-860), Konto → Belegungen. Reiner
    /// Prozessspeicher, bei jeder Aufnahme vollständig ersetzt. Geschrieben nur in
    /// `+RemoteOccupancy`; der Verfall wird beim Gebrauch gegen `now()` geprüft, nie zwischengespeichert.
    var remoteOccupancy: [String: [RemoteOccupant]] = [:]
    /// Die jüngste angenommene Aufnahme — verwirft vertauscht zugestellte (wie `appActivityRevision`).
    var remoteOccupancyRevision: UInt64 = 0
    var remoteOwnDeviceID: String?
    /// Höchstens ein Wecker für das früheste Verfallsdatum; er ist nur der Anlass, nie die Wahrheit.
    var remoteExpiryHandle: DownloadDeadlineHandle?
    /// Zählt die gestellten Wecker; nur der Rückruf der aktuellen Generation darf wirken.
    var remoteExpiryGeneration: UInt64 = 0
    /// Der eigene laufende Transfer samt Startzeit, solange sein Konto Grenze 1 hat (`+RemoteOccupancy`).
    var ownTransferClaim: DownloadOwnTransferClaim?
    var ownTransferClaimObservers: [UUID: AsyncStream<DownloadOwnTransferClaim?>.Continuation] = [:]
    /// Quelle → Name des Geräts, das ihr Konto belegt; zuletzt gemeldeter Stand und Beobachter.
    var lastPublishedRemoteBlocks: [UUID: String]?
    var remoteBlockObservers: [UUID: AsyncStream<[UUID: String]>.Continuation] = [:]
    /// Wanduhr für die Startzeit des eigenen Transfers; der Test stellt sie fest.
    let wallClock: @Sendable () -> Date
    /// **Bestätigte Löschabsicht, Vollzug steht aus** — Vorbedingung von `finishPendingRemoval`,
    /// nach einem Kaltstart aus dem persistierten Zustand wieder aufgebaut.
    var pendingRemovals: Set<UUID> = []
    /// **Über eine Löschung wird gerade entschieden.** Keine Verdopplung von `pendingRemovals`;
    /// warum nicht, steht am einzigen Leser in `DownloadCoordinator+PlaybackLease` (B-642).
    var removingIDs: Set<UUID> = []

    /// Die Fristüberwachungen der laufenden Versuche — **je Versuch ein Griff, nicht ein Merker
    /// „läuft gerade eine?"**. Begründung und Lebensdauer in `DownloadCoordinator+FirstByteDeadline`.
    var firstByteDeadlines: [UUID: DownloadDeadlineHandle] = [:]
    /// Fortschritts-Fristen synthetisierter Versuche nach dem Wechsel auf `unrestricted` (B-735).
    var synthesizedPathWatches: [UUID: DownloadProgressWatch] = [:]
    /// Die Erlaubnis des gerade laufenden bedingten Abbruchs, gebunden an den Versuch.
    /// Ungültig nur für genau diese Kennung — eine fremde Terminalmeldung darf sie nicht treffen.
    var synthesizedCancelPermit: (attemptID: UUID, permit: DownloadCancellationPermit)?

    /// Fortschritts-Fristen auf dem **teuren** Pfad, nach dem ersten Byte (B-735 PR 2). Eigene
    /// Map statt geteilter Nutzung mit `synthesizedPathWatches`: Beide Wächter können auf
    /// demselben Versuch gleichzeitig etwas zu tun haben.
    var progressStallWatches: [UUID: DownloadProgressWatch] = [:]
    /// Die Erlaubnis des gerade laufenden bedingten Abbruchs dieses Wächters — **eigener Slot**,
    /// nicht der von `synthesizedCancelPermit`: Nach einem schnellen Klassen-Flip kann ein
    /// in-flight-Abbruch des einen Wächters mit dem Schärfen des anderen überlappen.
    var progressStallCancelPermit: (attemptID: UUID, permit: DownloadCancellationPermit)?
    /// Zeile → Epoche des durch die Fortschritts-Frist ausgezahlten Requeues (B-735 PR 2,
    /// Nutzerentscheid 2026-08-20): höchstens eine Rettung je Zeile und Netz-Epoche, damit ein
    /// zäher, nie ganz stummer Pfad sich nicht endlos requeued statt einmal ehrlich zu scheitern.
    /// Überschrieben, nie angehängt, und **geräumt beim Epochenwechsel** (`rotateHealingEpoch`).
    /// Die erste Fassung dieses PRs behauptete „dieselbe Größenklasse wie `healingEpoch`, kein
    /// Räum-Hook nötig" — falsch: Jene Epoche wird beim Rotieren als ganze Instanz
    /// ersetzt, ihre Mengen sterben mit ihr; diese Tabelle überlebte jede Rotation und sammelte
    /// je jemals budget-verbrauchter Zeile einen Eintrag. Inert ist eben nicht aufgeräumt.
    var progressStallRequeues: [UUID: DownloadHealingGeneration] = [:]

    /// Die Zugangs-Wache je Versuch (B-859): schärft nach dem ersten Byte auf **jeder** Netzklasse
    /// außer offline. Eigene Map neben `progressStallWatches` — beide können auf demselben Versuch
    /// gleichzeitig etwas zu tun haben, und ihre Ausgänge sind verschieden.
    var contentionWatches: [UUID: DownloadProgressWatch] = [:]
    /// Die Erlaubnis des gerade laufenden bedingten Abbruchs dieser Wache; eigener Slot aus
    /// demselben Grund wie bei `progressStallCancelPermit`.
    var contentionCancelPermit: (attemptID: UUID, permit: DownloadCancellationPermit)?

    /// **Der einzige ausstehende Wiederanlauf nach einer vorübergehenden Störung** (B-681).
    ///
    /// Höchstens einer gleichzeitig: Hält die Störung an, ergibt das einen Durchlauf je Frist statt
    /// eines Stapels von Weckern. `nil` heißt, dass gerade keiner aussteht — nicht, dass keiner
    /// nötig wäre.
    var queueRetryHandle: DownloadDeadlineHandle?

    /// **Wie oft ein Wiederanlauf VERLANGT wurde** — die Epoche, an der ein Durchlauf erkennt, ob
    /// der Wecker, den er abbestellen will, noch derselbe Anspruch ist wie zu seinem Beginn
    /// (B-681).
    ///
    /// Verlangt, nicht gestellt: Eine zweite Störung wird auf den schon stehenden Wecker gelegt,
    /// begründet ihn aber neu. Zählte hier nur das Stellen, gälte der Anspruch der zweiten Störung
    /// als derselbe wie der der ersten — und ein Durchlauf, der vor ihr begonnen hat, dürfte ihn
    /// abbestellen.
    ///
    /// Zwei Durchläufe können sich verschränken, weil der Aktor an jedem `await` freigegeben wird.
    /// Ohne die Epoche könnte ein Durchlauf mit überholtem Ergebnis den Wecker abbestellen, den ein
    /// anderer gerade erst für eine echte Störung gestellt hat — und das war der einzige Anlass,
    /// der die wartende Zeile je zurückgeholt hätte.
    var queueRetryEpoch: UInt64 = 0

    /// Wartezeit bis zum Wiederanlauf. **Eine Abwägung, keine Messung:** lang genug, damit eine
    /// Lesestörung abklingen kann, kurz genug, dass eine wartende Zeile nicht spürbar hängt. Der
    /// unfreiwillige Vorgänger — jede unveränderte Pfadmeldung — lag bei 13–27 Sekunden.
    static let queueRetryDelay: TimeInterval = 30

    /// Die Nähte haben Vorgabewerte, weil sie reine Verkabelung sind — mit einer Ausnahme unten.
    /// Alles, was eine ENTSCHEIDUNG trägt, steht in `DownloadPolicy` und wird nie vorbelegt.
    public init(
        registry: DownloadRegistry,
        fileStore: any DownloadFileStoring,
        transport: any DownloadTransporting,
        resolver: any DownloadURLResolving,
        sources: any DownloadSourceProviding,
        // Ohne Vorgabewert: Eine fehlende Grenze hieße, dass der Schutz stillschweigend nie greift.
        connectionLimits: any ConnectionLimitProviding,
        deadlines: any DownloadDeadlineScheduling = DownloadClockDeadlines(),
        // Ohne Vorgabewert: Eine fehlende Naht hieße, dass der Heilweg stillschweigend nie läuft,
        // und ein Feature, das sich selbst abschaltet, fällt niemandem auf.
        redirects: any DownloadRedirectProbing,
        synthesizer: any DownloadAddressSynthesizing = DownloadNAT64Synthesizer(),
        // Ebenfalls ohne Vorgabewert: Ohne diese Naht ordnete der Koordinator jeden neuen Auftrag
        // anhand eines Wertes ein, der ihn überholt haben kann — und ein Download, der deswegen
        // liegen bleibt, fällt erst nach 24 Stunden auf.
        appPhase: @escaping DownloadAppPhaseQuery,
        // Ebenfalls ohne Vorgabewert, aus demselben Grund wie `appPhase`: Ohne diese Naht
        // entschiede der Koordinator auf einem Wert, der beim Entscheiden schon veraltet ist.
        networkClass: @escaping DownloadNetworkClassQuery,
        progressSink: DownloadProgressSink? = nil,
        retryDiagnostics: DownloadRetryDiagnostics? = nil,
        clientName: String = "",
        clientVersion: String = ""
    ) {
        self.init(
            registry: registry,
            fileStore: fileStore,
            transport: transport,
            resolver: resolver,
            sources: sources,
            connectionLimits: connectionLimits,
            deadlines: deadlines,
            redirects: redirects,
            synthesizer: synthesizer,
            appPhase: appPhase,
            networkClass: networkClass,
            contentionDeadlines: deadlines,
            removalRequest: { id in try await registry.requestRemoval(id: id) },
            removalFinalization: { id in
                try await registry.finalizeRemoval(id: id, attemptID: nil)
            },
            progressSink: progressSink,
            retryDiagnostics: retryDiagnostics,
            clientName: clientName,
            clientVersion: clientVersion
        )
    }

    /// Interner Aufbau für deterministische Nebenläufigkeitstests. Produktiv wird immer die
    /// Registry selbst als atomare Befehlsnaht verdrahtet (Initialisierer oben).
    init(
        registry: DownloadRegistry,
        fileStore: any DownloadFileStoring,
        transport: any DownloadTransporting,
        resolver: any DownloadURLResolving,
        sources: any DownloadSourceProviding,
        connectionLimits: any ConnectionLimitProviding = AssumeSingleConnection(),
        deadlines: any DownloadDeadlineScheduling,
        redirects: any DownloadRedirectProbing,
        synthesizer: any DownloadAddressSynthesizing,
        appPhase: DownloadAppPhaseQuery? = nil,
        networkClass: DownloadNetworkClassQuery? = nil,
        contentionDeadlines: (any DownloadDeadlineScheduling)? = nil,
        now: DownloadMonotonicNow? = nil,
        wallClock: (@Sendable () -> Date)? = nil,
        failureCorrection: FailureCorrectionOperation? = nil,
        removalRequest: @escaping RemovalRequestOperation,
        removalFinalization: RemovalFinalizationOperation? = nil,
        activationAttemptLookup: DownloadActivationAttemptLookup? = nil,
        activationRestartRequest: DownloadActivationRestartRequest? = nil,
        activationWithdrawalRequest: DownloadActivationWithdrawalRequest? = nil,
        progressSink: DownloadProgressSink? = nil,
        retryDiagnostics: DownloadRetryDiagnostics? = nil,
        clientName: String = "",
        clientVersion: String = ""
    ) {
        self.progressSink = progressSink
        self.retryDiagnostics = retryDiagnostics
        self.connectionLimits = connectionLimits
        self.registry = registry
        self.removalRequest = removalRequest
        self.removalFinalization = removalFinalization ?? { id in
            try await registry.finalizeRemoval(id: id, attemptID: nil)
        }
        self.failureCorrection = failureCorrection ?? { id in
            try await registry.apply(.failureSupersededByNetworkChange, to: id)
        }
        self.activationAttemptLookup = activationAttemptLookup ?? { attemptID in
            try await registry.attemptMatch(attemptID: attemptID)
        }
        self.activationRestartRequest = activationRestartRequest ?? { attemptID, rowID in
            try await registry.apply(.preemptionRequested(attemptID: attemptID), to: rowID)
        }
        self.activationWithdrawalRequest = activationWithdrawalRequest ?? { attemptID, rowID in
            try await registry.apply(.preemptionWithdrawn(attemptID: attemptID), to: rowID)
        }
        self.appPhaseQuery = appPhase
        self.networkClassQuery = networkClass
        self.now = now ?? { ContinuousClock.now }
        self.wallClock = wallClock ?? { Date() }
        // **Der Startstand kommt aus der Quelle**. Die Box gehört dem Prozess
        // und überlebt einen Pipeline-Neuaufbau; ein frischer Koordinator ohne diesen Griff sähe
        // dagegen die GESAMTE Historie als „seit meinem letzten Blick" und erklärte jeden
        // übernommenen Auftrag zum Opfer längst verarbeiteter Wechsel. Mit ihm heißt „noch keine
        // Klasse bekannt" wieder genau das, was es sagen soll: prozessweit die erste Beobachtung.
        if let beobachtung = networkClass?() {
            self.networkClass = beobachtung.networkClass
            networkClassRevision = beobachtung.revision
            networkClassBoundaries = beobachtung.classBoundaries
            startupBoundaries = beobachtung.classBoundaries
        }
        self.fileStore = fileStore
        self.transport = transport
        self.resolver = resolver
        self.sources = sources
        self.deadlines = deadlines
        self.contentionDeadlines = contentionDeadlines
        self.redirects = redirects
        self.synthesizer = synthesizer
        self.clientName = clientName
        self.clientVersion = clientVersion
    }

    public var currentNetworkClass: DownloadNetworkClass? { networkClass }

    // MARK: - Ereignisse

    func handle(_ event: DownloadTransportEvent) async {
        // **Die Fortschrittsbilanz endet mit der letzten Meldung — und wird VOR ihrer Behandlung
        // geschrieben**.
        //
        // Zuerst hing sie an `clearActiveAttempt` — das rufen Abbruch und Löschen aber schon nach
        // dem blossen **Anfordern** des Abbruchs, und die Bilanz stand vorzeitig als Schlussstand
        // da. Dann stand sie **hinter** `route` und war im Normalfall wirkungslos: Ein terminales
        // Ereignis startet den nächsten Download, dessen Start die Zähler neu setzt.
        //
        // Vor der Behandlung ist beides gelöst: Die Zahlen sind vollständig, weil der
        // Ereignisstrom streng sequenziell ist, und kein Nachfolger kann dazwischenkommen.
        if let attemptID = event.terminalAttemptID {
            flushProgressCounters(attemptID: attemptID)
            // Derselbe Anker wie die Bilanz: die letzte Meldung dieses Versuchs. Was danach kommt,
            // gehört einem anderen Versuch mit eigener Frist.
            disarmFirstByteDeadline(attemptID: attemptID)
            disarmSynthesizedPathWatch(attemptID: attemptID)
            disarmProgressStallWatch(attemptID: attemptID)
            disarmContentionWatch(attemptID: attemptID)
        }
        await route(event)
        // Der Anzeige-Stand wird erst DANACH geräumt, anders als die Bilanz darüber — und nur,
        // wenn der Abschluss auch wirklich gespeichert wurde. Begründung bei
        // `clearPublishedProgress` (B-678).
        if let attemptID = event.terminalAttemptID, !eventPersistenceFailed {
            clearPublishedProgress(attemptID: attemptID)
        }
    }

    private func route(_ event: DownloadTransportEvent) async {
        switch event {
        case let .progressed(attemptID, byteCount, expectedByteCount):
            await handleProgress(
                attemptID: attemptID, byteCount: byteCount, expectedByteCount: expectedByteCount
            )
        case let .fileStaged(attemptID, containerExtension):
            await handleFileStaged(attemptID: attemptID, containerExtension: containerExtension)
        case let .taskCancelled(attemptID):
            await handleTaskCancelled(attemptID: attemptID)
        case let .transferFailed(attemptID, reason):
            await handleTransferFailed(attemptID: attemptID, reason: reason)
        case let .taskSuspended(attemptID, resumable):
            await handleTaskSuspended(attemptID: attemptID, resumable: resumable)
        case let .transferContended(attemptID, resumable, fallbackReason):
            await handleTransferContended(
                attemptID: attemptID, resumable: resumable, fallbackReason: fallbackReason
            )
        case let .resumeRejected(attemptID):
            await handleResumeRejected(attemptID: attemptID)
        case let .backgroundEventsFinished(pool):
            // Alles vor diesem Marker ist verarbeitet, gespeichert und — falls einer anstand —
            // der Folgestart bereits angestoßen. Erst jetzt darf das System hören, dass wir
            // fertig sind. Die Korrektheit hängt nicht daran: Jedes Ereignis ist beim Verarbeiten
            // gespeichert, eine nie zugestellte Quittung kostet Wohlwollen, nie Daten.
            guard !eventPersistenceFailed else { return }
            await transport.acknowledgeBackgroundEvents(pool: pool)
        }
    }

    // MARK: - Die eine Tür und ihre konkreten Folgeaufträge

    @discardableResult
    func applyAndSettle(_ event: DownloadEvent, to id: UUID) async -> DownloadApplyResult? {
        // Still: Terminalereignisse nach der Sperre nicht in schon geräumte Tabellen schreiben.
        guard ActivityQuiesce.current.mayStart() else { return nil }
        invalidateFailureMarkerIfUserIntent(event, on: id)
        guard let result = try? await registry.apply(event, to: id) else { return nil }
        await retryDiagnostics?.recordApplied(event, result: result, rowID: id)
        await settleAndDropStallFromEndedEpoch(result, to: id)
        return result
    }
}

/// Die laufende Pause eines Kontos (B-931, Restgrenze 3).
struct InFlightPause {
    let task: Task<Bool, Never>
    /// Kennung des Tasks: Der Task markiert den Ablesebeginn nur, solange der Platz noch ihn hält.
    let token: UUID
    /// Ab hier liest der Task Zähler, Sperrgrundlage und Registry. Wer danach kommt, kann sich auf sein
    /// Ergebnis nicht mehr verlassen.
    var readingStarted = false
}
