import Testing
import Foundation
@testable import IPTVSync

/// Die gemeinsame Grenze von Ablegen und Zurücksetzen (B-744).
///
/// **Geprüft wird die Verschränkung, nicht nur das Prädikat.** Die reine Epochenregel war schon
/// getestet und trotzdem war der Dienst falsch: Zwischen Prüfung und Ablage lag eine Lücke. Diese
/// Suite fährt deshalb die Reihenfolgen ab, in denen der Schaden entstand.
@Suite("PlaylistStagingCoordinator")
struct PlaylistStagingCoordinatorTests {
    /// Koordinator und Wurzel zusammen — die Wurzel braucht jeder Test, um am echten
    /// Dateisystem nachzusehen, was wirklich liegen geblieben ist.
    private struct Aufbau {
        let koordinator: PlaylistStagingCoordinator
        let root: URL
    }

    private func makeAufbau() throws -> Aufbau {
        let root = URL(filePath: NSTemporaryDirectory())
            .appending(path: "playlist-koord-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return Aufbau(
            koordinator: PlaylistStagingCoordinator(staging: PlaylistStagingStore(root: root)),
            root: root
        )
    }

    private func makeTemporaryFile(_ inhalt: String) throws -> URL {
        let url = URL(filePath: NSTemporaryDirectory()).appending(path: "transfer-\(UUID().uuidString)")
        try Data(inhalt.utf8).write(to: url)
        return url
    }

    private func stagingInhalt(_ root: URL) throws -> [URL] {
        let verzeichnis = root.appending(path: "Staging", directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: verzeichnis.path(percentEncoded: false)) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: verzeichnis, includingPropertiesForKeys: nil)
    }

    @Test("Ein Auftrag der laufenden Epoche wird abgelegt")
    func normalfall() throws {
        let aufbau = try makeAufbau()
        let koordinator = aufbau.koordinator
        let root = aufbau.root
        let quelle = UUID()

        let ergebnis = koordinator.stageIfCurrent(
            from: try makeTemporaryFile("#EXTM3U"), sourceID: quelle,
            playlistDigest: "abc", taskEpoch: koordinator.currentEpoch
        )

        #expect(ergebnis == .staged)
        #expect(try stagingInhalt(root).count == 1)
    }

    /// **Der Ablauf, an dem die vorige Fassung scheiterte.** Der Rückruf hat seine Epoche schon
    /// gelesen, dann läuft das Zurücksetzen vollständig durch, und erst danach kommt er zum
    /// Ablegen. Vorher schrieb er die Playlist zurück; jetzt darf er es nicht mehr.
    @Test("Ein vor dem Zurücksetzen gelesener Auftrag legt danach nichts mehr ab")
    func rennenZwischenPruefungUndAblage() throws {
        let aufbau = try makeAufbau()
        let koordinator = aufbau.koordinator
        let root = aufbau.root
        let quelle = UUID()
        // Der Rückruf hat seine Epoche zu diesem Zeitpunkt in der Hand.
        let epocheDesAuftrags = koordinator.currentEpoch

        // Dazwischen läuft das Zurücksetzen vollständig durch.
        koordinator.beginReset()
        koordinator.finishReset()

        let ergebnis = koordinator.stageIfCurrent(
            from: try makeTemporaryFile("#EXTM3U"), sourceID: quelle,
            playlistDigest: "abc", taskEpoch: epocheDesAuftrags
        )

        #expect(ergebnis == .discarded)
        #expect(try stagingInhalt(root).isEmpty, "Nach dem Zurücksetzen blieb eine Playlist zurück.")
    }

    /// Auch der halbe Ablauf muss halten: Die Epoche ist gesprungen, geräumt wurde noch nicht —
    /// zwischen `beginReset` und `finishReset` werden die Systemaufträge abgebrochen.
    @Test("Schon zwischen Beginn und Abschluss des Zurücksetzens wird nichts mehr abgelegt")
    func zwischenBeginnUndAbschluss() throws {
        let aufbau = try makeAufbau()
        let koordinator = aufbau.koordinator
        let root = aufbau.root
        let epocheDesAuftrags = koordinator.currentEpoch

        koordinator.beginReset()

        let ergebnis = koordinator.stageIfCurrent(
            from: try makeTemporaryFile("x"), sourceID: UUID(),
            playlistDigest: "abc", taskEpoch: epocheDesAuftrags
        )
        koordinator.finishReset()

        #expect(ergebnis == .discarded)
        #expect(try stagingInhalt(root).isEmpty)
    }

    /// Eine bereits abgelegte Datei muss das Zurücksetzen ebenfalls verlieren — sonst wäre die
    /// Reihenfolge „erst ablegen, dann zurücksetzen" das Schlupfloch.
    @Test("Das Zurücksetzen räumt auch eine kurz zuvor abgelegte Datei")
    func abgelegtDannZurueckgesetzt() throws {
        let aufbau = try makeAufbau()
        let koordinator = aufbau.koordinator
        let root = aufbau.root

        #expect(koordinator.stageIfCurrent(
            from: try makeTemporaryFile("#EXTM3U"), sourceID: UUID(),
            playlistDigest: "abc", taskEpoch: koordinator.currentEpoch
        ) == .staged)

        koordinator.beginReset()
        koordinator.finishReset()

        #expect(try stagingInhalt(root).isEmpty)
    }

    /// Der Kaltstart hat keine Epoche. Vor dem ersten Zurücksetzen gehört er zum Bestand.
    @Test("Ein Kaltstart-Auftrag legt ab, solange nichts zurückgesetzt wurde")
    func kaltstartVorZuruecksetzen() throws {
        let aufbau = try makeAufbau()
        let koordinator = aufbau.koordinator
        let root = aufbau.root

        let ergebnis = koordinator.stageIfCurrent(
            from: try makeTemporaryFile("#EXTM3U"), sourceID: UUID(),
            playlistDigest: "abc", taskEpoch: nil
        )

        #expect(ergebnis == .staged)
        #expect(try stagingInhalt(root).count == 1)
    }

    @Test("Nach einem Zurücksetzen legt kein Kaltstart-Auftrag mehr ab")
    func kaltstartNachZuruecksetzen() throws {
        let aufbau = try makeAufbau()
        let koordinator = aufbau.koordinator
        let root = aufbau.root
        koordinator.beginReset()
        koordinator.finishReset()

        let ergebnis = koordinator.stageIfCurrent(
            from: try makeTemporaryFile("#EXTM3U"), sourceID: UUID(),
            playlistDigest: "abc", taskEpoch: nil
        )

        #expect(ergebnis == .discarded)
        #expect(try stagingInhalt(root).isEmpty)
    }

    // MARK: - Der beobachtbare Zustandswechsel

    /// **Ohne dieses Signal bliebe der wahrscheinlichste Fall unbemerkt:** Die Quellen sind nach
    /// einem Prozess-Tod längst geladen, und die Datei kommt erst danach von der Delegate-Reihe.
    /// Die Quellenliste ändert sich dabei nicht — es braucht einen eigenen Wechsel.
    @Test("Ein erfolgreiches Ablegen erhöht die Generation")
    func erfolgErhoehtGeneration() throws {
        let aufbau = try makeAufbau()
        let koordinator = aufbau.koordinator
        let vorher = koordinator.stageGeneration

        #expect(koordinator.stageIfCurrent(
            from: try makeTemporaryFile("#EXTM3U"), sourceID: UUID(),
            playlistDigest: "abc", taskEpoch: koordinator.currentEpoch
        ) == .staged)

        #expect(koordinator.stageGeneration == vorher + 1)
    }

    /// Ein verworfener Versuch hat die Ablage nicht verändert und darf keinen Beobachter wecken —
    /// sonst liefe die Wiederaufnahme nach jedem Zurücksetzen ins Leere.
    @Test("Ein verworfener Versuch erhöht die Generation nicht")
    func verworfenErhoehtNicht() throws {
        let aufbau = try makeAufbau()
        let koordinator = aufbau.koordinator
        let epocheDesAuftrags = koordinator.currentEpoch
        koordinator.beginReset()
        koordinator.finishReset()
        let vorher = koordinator.stageGeneration

        #expect(koordinator.stageIfCurrent(
            from: try makeTemporaryFile("#EXTM3U"), sourceID: UUID(),
            playlistDigest: "abc", taskEpoch: epocheDesAuftrags
        ) == .discarded)

        #expect(koordinator.stageGeneration == vorher)
    }

    /// Nach einem Zurücksetzen muss ein **neu** gestarteter Auftrag wieder ablegen dürfen — sonst
    /// wäre die App nach einmal Zurücksetzen dauerhaft kaputt.
    @Test("Ein nach dem Zurücksetzen gestarteter Auftrag legt wieder ab")
    func neuerAuftragNachZuruecksetzen() throws {
        let aufbau = try makeAufbau()
        let koordinator = aufbau.koordinator
        let root = aufbau.root
        koordinator.beginReset()
        koordinator.finishReset()

        let ergebnis = koordinator.stageIfCurrent(
            from: try makeTemporaryFile("#EXTM3U"), sourceID: UUID(),
            playlistDigest: "abc", taskEpoch: koordinator.currentEpoch
        )

        #expect(ergebnis == .staged)
        #expect(try stagingInhalt(root).count == 1)
    }
}
