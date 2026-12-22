import Testing
@testable import IPTVPlayback

/// B-580: Die Protokollzeile ist das Auswertungsformat des Audits — sie muss stabil und frei von
/// Adressen, Titeln und Zugangsdaten bleiben (ADR 0002).
@Suite struct PlaybackStartupReportTests {
    private func report(
        resolve: Int? = 120,
        firstPlay: Int? = 1_800,
        outcome: PlaybackStartupReport.Outcome = .playing
    ) -> PlaybackStartupReport {
        PlaybackStartupReport(
            engineKind: "vlc",
            mediaKind: "live",
            streamType: "transportStream",
            sourceKind: "m3u",
            resolveMilliseconds: resolve,
            firstPlayMilliseconds: firstPlay,
            outcome: outcome
        )
    }

    @Test func zeileEnthaeltAlleFelder() {
        let message = report().logMessage
        #expect(message.hasPrefix("playback-start "))
        #expect(message.contains("engine=vlc"))
        #expect(message.contains("kind=live"))
        #expect(message.contains("stream=transportStream"))
        #expect(message.contains("source=m3u"))
        #expect(message.contains("resolveMs=120"))
        #expect(message.contains("firstPlayMs=1800"))
        #expect(message.contains("outcome=playing"))
    }

    @Test func nichtGemesseneSpanneIstKeineNull() {
        // Ein fehlender Wert muss als solcher erkennbar bleiben — „0 ms" wäre eine Falschaussage.
        let message = report(resolve: nil, firstPlay: nil).logMessage
        #expect(message.contains("resolveMs=-"))
        #expect(message.contains("firstPlayMs=-"))
        #expect(!message.contains("resolveMs=0"))
    }

    @Test func abbruchDurchWaechterZaehltGetrennt() {
        // B-555 bricht nach 15 s ab; als `playing` gezählt würde das die Startzeit-Statistik
        // verfälschen.
        #expect(report(outcome: .timeout).logMessage.contains("outcome=timeout"))
        #expect(report(outcome: .failed).logMessage.contains("outcome=failed"))
        #expect(report(outcome: .cancelled).logMessage.contains("outcome=cancelled"))
    }

    @Test func zeileTraegtKeineFreitexte() {
        // Regressionsschutz gegen ADR 0002: Der Typ hat bewusst kein Feld für URL oder Titel.
        // Bricht dieser Test, wurde eines hinzugefügt — dann gehört es wieder heraus.
        let message = report().logMessage
        #expect(!message.contains("http"))
        #expect(!message.lowercased().contains("title"))
        #expect(!message.lowercased().contains("url"))
    }
}
