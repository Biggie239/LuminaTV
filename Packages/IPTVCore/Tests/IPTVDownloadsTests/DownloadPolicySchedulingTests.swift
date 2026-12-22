import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

/// Reine Entscheidungsregeln der Warteschlange (B-624 PR 2): `DownloadPolicy.isRunnable` und die
/// NEUE Signatur von `shouldPreempt`, die auf der tatsächlichen Sitzung prüft — nicht auf dem
/// Zeilen-Flag, das eine nachträgliche Mobilfunk-Freigabe hebt, ohne den laufenden Systemauftrag
/// zu bewegen.
@Suite struct DownloadPolicySchedulingTests {

    // MARK: - isRunnable

    @Test func isRunnableAllowsUnrestrictedRegardlessOfCellularConsent() {
        #expect(DownloadPolicy.isRunnable(allowsCellular: false, cellularStalled: false, on: .unrestricted))
        #expect(DownloadPolicy.isRunnable(allowsCellular: true, cellularStalled: false, on: .unrestricted))
    }

    @Test func isRunnableForbidsOfflineRegardlessOfCellularConsent() {
        #expect(DownloadPolicy.isRunnable(allowsCellular: false, cellularStalled: false, on: .offline) == false)
        #expect(DownloadPolicy.isRunnable(allowsCellular: true, cellularStalled: false, on: .offline) == false)
    }

    @Test func isRunnableOnTheExpensivePathFollowsCellularConsent() {
        #expect(DownloadPolicy.isRunnable(allowsCellular: true, cellularStalled: false, on: .expensive))
        #expect(DownloadPolicy.isRunnable(allowsCellular: false, cellularStalled: false, on: .expensive) == false)
    }

    // MARK: - isRunnable: die zurückgestellte Zeile (B-676)

    @Test func aStalledRowStaysOffTheExpensivePath() {
        // Der sichtbare Rückfall wäre ohne diese Regel keiner: Die Zeile ginge zurück in die
        // Warteschlange, wäre dort sofort wieder startbar und liefe in den nächsten Versuch, der
        // aus demselben Grund wieder eine Minute lang nichts überträgt.
        #expect(DownloadPolicy.isRunnable(allowsCellular: true, cellularStalled: true, on: .expensive) == false)
    }

    @Test func aStalledRowRunsAgainOnAnUnrestrictedPath() {
        // Die Marke sagt etwas über den TEUREN Pfad aus, nicht über die Zeile an sich. Im WLAN ist
        // sie gegenstandslos — genau darauf wartet die Nutzerin ja.
        #expect(DownloadPolicy.isRunnable(allowsCellular: true, cellularStalled: true, on: .unrestricted))
        #expect(DownloadPolicy.isRunnable(allowsCellular: false, cellularStalled: true, on: .unrestricted))
    }

    @Test func aStalledRowStaysBlockedOffline() {
        #expect(DownloadPolicy.isRunnable(allowsCellular: true, cellularStalled: true, on: .offline) == false)
    }

    // MARK: - seasonStartDefers: die gemischte Staffel (B-651)

    @Test func theSeasonExemptsARowThatWouldRunOnItsOwnOldCellularConsent() {
        // Der Sammeldialog sagt „später im WLAN" zu. Eine Zeile mit eigener Freigabe liefe auf dem
        // teuren Pfad sofort los — und würde damit genau das Gegenteil der Zusage tun.
        #expect(DownloadPolicy.seasonStartDefers(
            existingAllowsCellular: true, decidedAllowsCellular: false, on: .expensive
        ))
    }

    @Test func theSeasonStartsEveryRowWithoutItsOwnCellularConsent() {
        #expect(DownloadPolicy.seasonStartDefers(
            existingAllowsCellular: false, decidedAllowsCellular: false, on: .expensive
        ) == false)
    }

    @Test func theSeasonExemptsNothingOnceCellularIsGranted() {
        // Beschlossene Freigabe: Alle laufen ohnehin über denselben Pfad, es gibt keinen Widerspruch.
        #expect(DownloadPolicy.seasonStartDefers(
            existingAllowsCellular: true, decidedAllowsCellular: true, on: .expensive
        ) == false)
    }

    @Test func theSeasonExemptsNothingWhereTheNetworkCostsNothing() {
        // Im WLAN laufen beide Varianten, offline keine — auszunehmen gibt es dort nichts.
        #expect(DownloadPolicy.seasonStartDefers(
            existingAllowsCellular: true, decidedAllowsCellular: false, on: .unrestricted
        ) == false)
        #expect(DownloadPolicy.seasonStartDefers(
            existingAllowsCellular: true, decidedAllowsCellular: false, on: .offline
        ) == false)
    }

    @Test func theSeasonExemptsNothingBeforeTheNetworkIsKnown() {
        // Ohne Netzlage verspricht der Dialog kein WLAN, sondern „bei passender Verbindung".
        #expect(DownloadPolicy.seasonStartDefers(
            existingAllowsCellular: true, decidedAllowsCellular: false, on: nil
        ) == false)
    }

    // MARK: - Die Pflicht-Neustart-Regel (B-676, ADR 0004)

    @Test func aSynthesizedAttemptMustRestartRawOnAnUnrestrictedPath() {
        // Die synthetisierte Adresse stammt aus dem NAT64-Präfix des verlassenen Netzes. Im WLAN
        // zeigt sie ins Leere — und zwar stumm, genau wie der Ausgangsbefund von B-676.
        #expect(DownloadPolicy.shouldRestartRaw(
            usesSynthesizedAddress: true, on: .unrestricted
        ))
    }

    @Test func aSynthesizedAttemptKeepsRunningWhileTheClassStaysExpensive() {
        // **Die bewusst gezogene Grenze** (Nutzerentscheid 2026-08-08): Ein anderes Netz derselben
        // Klasse — Hotspot, anderes WLAN, Roaming — wird nicht erkannt. Ein ehrliches Signal dafür
        // gibt es auf iOS nicht; der Fall steht als Grenze in ADR 0004 und endet unter der
        // 24-Stunden-Frist.
        #expect(DownloadPolicy.shouldRestartRaw(
            usesSynthesizedAddress: true, on: .expensive
        ) == false)
    }

    @Test func anOfflinePathDoesNotRestartAnything() {
        // Ohne Netz ist nichts zu retten: Ein Neustart verwürfe den Fortschritt, ohne dass ein
        // Ersatz starten könnte. Der nächste Wechsel entscheidet neu.
        #expect(DownloadPolicy.shouldRestartRaw(
            usesSynthesizedAddress: true, on: .offline
        ) == false)
    }

    @Test func aRawAttemptIsNeverRestartedByThisRule() {
        // Die Regel gilt der Adressform, nicht dem Netzwechsel an sich. Ein roh gestarteter
        // Transfer überlebt jeden Wechsel — sein Ziel ist überall dasselbe.
        for networkClass: DownloadNetworkClass in [.unrestricted, .expensive, .offline] {
            #expect(DownloadPolicy.shouldRestartRaw(
                usesSynthesizedAddress: false, on: networkClass
            ) == false)
        }
    }

    // MARK: - Die Frist selbst

    @Test func theFirstByteWindowIsFarShorterThanTheResourceTimeout() {
        // Die beiden Fristen messen Verschiedenes: die eine den Stillstand am Anfang, die andere
        // die Gesamtdauer. Wären sie vergleichbar groß, schnitte die kürzere einen langsamen, aber
        // gesunden Transfer ab.
        #expect(DownloadPolicy.firstByteTimeout == 60)
        #expect(DownloadPolicy.firstByteTimeout < DownloadPolicy.transferResourceTimeout)
    }

    @Test func theSynthesizedPathWatchMatchesTheFirstByteWindow() {
        // Dieselbe Minute: lang genug, dass ein liefernder Transfer seinen Zuwachs zeigen kann,
        // kurz genug, dass eine tote NAT64-Adresse nicht bis zur 24-Stunden-Frist hängt (B-735).
        #expect(DownloadPolicy.synthesizedPathWatchTimeout == 60)
        #expect(
            DownloadPolicy.synthesizedPathWatchTimeout < DownloadPolicy.transferResourceTimeout
        )
    }

    // MARK: - shouldPreempt: der hängende WLAN-Auftrag auf teurem Pfad

    @Test func aHangingWiFiOnlySessionIsPreemptedWhenARunnableWaiterExists() {
        // Die Sitzung selbst hat noch keine Mobilfunk-Freigabe — sie weicht trotzdem, weil jemand
        // anderes auf dem teuren Pfad tatsächlich starten könnte.
        let preempt = DownloadPolicy.shouldPreempt(
            activePool: .wifiOnly, activeAllowsCellular: false,
            waitingRunnableExists: true, on: .expensive
        )
        #expect(preempt)
    }

    @Test func aHangingWiFiOnlySessionIsPreemptedOnceItsOwnCellularConsentArrives() {
        // Der zweite Oder-Arm: Niemand wartet, aber der Nutzer hat inzwischen Mobilfunk für GENAU
        // diesen Titel bestätigt. Der Systemauftrag liegt weiterhin auf der WLAN-Sitzung und muss
        // neu starten, um auf der richtigen Sitzung zu laufen — sonst zeigte eine Prüfung am
        // Zeilen-Flag fälschlich „läuft doch".
        let preempt = DownloadPolicy.shouldPreempt(
            activePool: .wifiOnly, activeAllowsCellular: true,
            waitingRunnableExists: false, on: .expensive
        )
        #expect(preempt)
    }

    @Test func aHangingWiFiOnlySessionIsNotPreemptedWithoutAWaiterOrFreshConsent() {
        // Lazy: Hilft die Verdrängung niemandem, bleibt der Auftrag liegen und behält seinen
        // Teilfortschritt.
        let preempt = DownloadPolicy.shouldPreempt(
            activePool: .wifiOnly, activeAllowsCellular: false,
            waitingRunnableExists: false, on: .expensive
        )
        #expect(preempt == false)
    }

    // MARK: - shouldPreempt: die Mobilfunk-Sitzung ist auf dem teuren Pfad unantastbar

    @Test func aCellularSessionIsNeverPreemptedOnTheExpensivePath() {
        for waitingRunnableExists in [false, true] {
            for activeAllowsCellular in [false, true] {
                let preempt = DownloadPolicy.shouldPreempt(
                    activePool: .allowsCellular, activeAllowsCellular: activeAllowsCellular,
                    waitingRunnableExists: waitingRunnableExists, on: .expensive
                )
                #expect(preempt == false)
            }
        }
    }

    // MARK: - shouldPreempt: offline kann niemand übertragen

    @Test func offlineNeverPreemptsALazyWaiterlessSession() {
        // Unter `.offline` kann niemand übertragen — ohne einen startbaren Wartenden wäre eine
        // Verdrängung trotzdem sinnlos, denn der Ersatz könnte ebenso wenig starten.
        for activePool: DownloadSessionPool in [.wifiOnly, .allowsCellular] {
            for activeAllowsCellular in [false, true] {
                let preempt = DownloadPolicy.shouldPreempt(
                    activePool: activePool, activeAllowsCellular: activeAllowsCellular,
                    waitingRunnableExists: false, on: .offline
                )
                #expect(preempt == false)
            }
        }
    }
}
