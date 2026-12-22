import AVFoundation
import IPTVModels
import Testing
@testable import IPTVPlayback

/// Der Player selbst ist im Simulator nicht sinnvoll testbar (kein echtes Playback) — dieser
/// Test deckt bewusst nur die reine Zustands-Abbildung ab (`AVKitPlaybackEngine.mapState`).
@Suite struct AVKitPlaybackEngineTests {
    // MARK: - Der sichtbare Grund (B-661)

    /// **Die Eigenschaft, an der die Ursachensuche hing:** Bereich und Zahlencode müssen
    /// durchkommen. Ohne sie sah jeder Fehlschlag gleich aus.
    @Test func theFailureDetailCarriesDomainAndCode() {
        let error = NSError(domain: "AVFoundationErrorDomain", code: -11828)
        let detail = AVKitPlaybackEngine.failureDetail(for: error)
        #expect(detail.contains("AVFoundationErrorDomain -11828"))
        #expect(detail.contains(AVKitPlaybackEngine.knownReason(domain: "AVFoundationErrorDomain", code: -11828)!))
    }

    /// Bekannte Kennungen bekommen einen eigenen Satz — der Fall aus B-661 vorneweg.
    @Test func aKnownFailureIsExplainedInOurOwnWords() {
        let detail = AVKitPlaybackEngine.failureDetail(
            for: NSError(domain: NSURLErrorDomain, code: NSURLErrorUserAuthenticationRequired)
        )
        #expect(detail.contains("verweigert"))
        #expect(detail.contains("NSURLErrorDomain -1013"))
    }

    /// Unbekanntes bleibt neutral — erkannt wird es dann allein über den Code darunter.
    ///
    /// **Seit B-667 auch der Bereichsname:** Er ist ein beliebiger String und wird nur gezeigt,
    /// wenn er zu Apples eigenen Kennungen gehört. „Fremd" gehört nicht dazu, der Code bleibt.
    @Test func anUnknownFailureFallsBackToTheNeutralSentence() {
        let detail = AVKitPlaybackEngine.failureDetail(for: NSError(domain: "Fremd", code: 4_711))
        #expect(AVKitPlaybackEngine.knownReason(domain: "Fremd", code: 4_711) == nil)
        #expect(detail.contains("\(UserFacingErrorText.foreignDomainToken) 4711"))
        #expect(!detail.contains("Fremd 4711"))
    }

    /// Der verschachtelte Fehler trägt meist die eigentliche Auskunft — er darf nicht verlorengehen.
    @Test func theFailureDetailCarriesTheUnderlyingCodeToo() {
        let underlying = NSError(domain: "NSOSStatusErrorDomain", code: -12847)
        let error = NSError(
            domain: "AVFoundationErrorDomain", code: -11800,
            userInfo: [NSUnderlyingErrorKey: underlying]
        )
        let detail = AVKitPlaybackEngine.failureDetail(for: error)
        #expect(detail.contains("AVFoundationErrorDomain -11800"))
        #expect(detail.contains("NSOSStatusErrorDomain -12847"))
    }

    /// **ADR 0002:** Aus dem Fehler darf nichts durchsickern, was eine Adresse enthalten kann.
    @Test func theFailureDetailNeverLeaksTheAddress() {
        let error = NSError(
            domain: "NSURLErrorDomain", code: -1013,
            userInfo: [
                NSURLErrorFailingURLErrorKey:
                    URL(string: "http://host.invalid/movie/demo_user/geheim/42.mp4")!,
                "NSErrorFailingURLStringKey": "http://host.invalid/movie/demo_user/geheim/42.mp4",
            ]
        )
        let detail = AVKitPlaybackEngine.failureDetail(for: error)
        #expect(!detail.contains("geheim"))
        #expect(!detail.contains("demo_user"))
        #expect(!detail.contains("host.invalid"))
    }

    /// Eine frühere Lücke: Auch der **Beschreibungstext** ist Fremdtext. Setzt das
    /// System die scheiternde Adresse hinein, darf sie trotzdem nicht auf dem Bildschirm landen.
    @Test func theFailureDetailNeverForwardsAForeignDescription() {
        let error = NSError(
            domain: NSURLErrorDomain, code: NSURLErrorUserAuthenticationRequired,
            userInfo: [
                NSLocalizedDescriptionKey:
                    "Zugriff auf http://host.invalid/movie/demo_user/geheim/42.mp4 verweigert",
            ]
        )
        let detail = AVKitPlaybackEngine.failureDetail(for: error)
        #expect(!detail.contains("geheim"))
        #expect(!detail.contains("demo_user"))
        #expect(!detail.contains("host.invalid"))
    }

    @Test func anAbsentErrorStillYieldsAReadableDetail() {
        #expect(!AVKitPlaybackEngine.failureDetail(for: nil).isEmpty)
    }

    @Test func mapsPlayingTimeControlStatusToPlaying() {
        #expect(AVKitPlaybackEngine.mapState(timeControlStatus: .playing) == .playing)
    }

    @Test func mapsPausedTimeControlStatusToPaused() {
        #expect(AVKitPlaybackEngine.mapState(timeControlStatus: .paused) == .paused)
    }

    @Test func mapsWaitingTimeControlStatusToBuffering() {
        #expect(AVKitPlaybackEngine.mapState(timeControlStatus: .waitingToPlayAtSpecifiedRate) == .buffering)
    }

    /// **Die Eigenschaft, die den Fehler unmöglich macht:** Diese Abbildung darf gar
    /// keinen Fehlschlag mehr erzeugen. Sie kennt den Grund nicht, und ihre frühere Ersatzmeldung
    /// hat je nach Reihenfolge der Rückrufe die echte überholt — danach nahm die Ansicht nichts
    /// mehr entgegen. Es gibt jetzt genau einen Weg zu `.failed`, und der trägt den Grund.
    @Test func theStateMappingCanNeverProduceAFailure() {
        let statuses: [AVPlayer.TimeControlStatus] = [.paused, .playing, .waitingToPlayAtSpecifiedRate]
        for status in statuses {
            if case .failed = AVKitPlaybackEngine.mapState(timeControlStatus: status) {
                Issue.record("Die Zustands-Abbildung darf keinen Fehlschlag liefern (\(status.rawValue))")
            }
        }
    }

    @Test @MainActor func engineStartsIdleAndAllowsPiP() {
        let engine = AVKitPlaybackEngine()
        #expect(engine.state == .idle)
        #expect(engine.allowsPiP)
    }

    // B-461: AVKit hatte vorher gar keinen Bildformat-Zustand — reine Zustands-Ablage, ohne
    // laufenden Player testbar (die tatsächliche `AVLayerVideoGravity`-Anwendung sitzt am
    // `AVPlayerViewController` in der App-Schicht, siehe `AVPlayerViewControllerRepresentable`).
    @Test @MainActor func engineStartsWithFitGravityAndTracksModes() {
        let engine = AVKitPlaybackEngine()
        #expect(engine.videoGravity == .fit)
        engine.setVideoGravity(.fill)
        #expect(engine.videoGravity == .fill)
        engine.setVideoGravity(.stretch)
        #expect(engine.videoGravity == .stretch)
    }
}
