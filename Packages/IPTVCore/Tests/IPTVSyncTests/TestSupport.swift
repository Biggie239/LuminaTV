import Foundation
import Testing
import SwiftData
import IPTVModels
@testable import IPTVSync

// Gemeinsame Helfer der Kern-Tests. `TestSignal`, `waitUntil`, `seedSource` und
// `makeTemporaryDirectory` existieren als KOPIE auch in `IPTVDownloadsTests/TestSupport.swift`
// (B-771): SPM erlaubt keine Abhängigkeit zwischen Testzielen, und ein Bibliotheksziel mit
// `import Testing` wäre ein eigenes Risiko für rund 100 Zeilen. Wer hier ändert, zieht dort nach.

/// Ein Signal, das ein Test von außen auslöst — ersetzt jedes `sleep` und macht Reihenfolgen
/// beweisbar statt wahrscheinlich (B-600 PR 2).
///
/// Liegt in einer gemeinsamen Datei, weil zwei Suiten es brauchen: die Tor-Tests selbst
/// (`SourceWriteGateTests`) und die Abdeckungs-Tests der getorten Schreibwege
/// (`SourceWriteGateCoverageTests`). Ein zeitbasierter Ersatz war in diesem Projekt schon einmal eine
/// teure Flackerquelle (B-610).
actor TestSignal {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        isOpen = true
        let pending = waiters
        waiters = []
        pending.forEach { $0.resume() }
    }

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
}

/// Wartet, bis `condition` zutrifft — gedeckelt in **Verrichtungen**, nicht in Zeit.
///
/// **Warum der Deckel zwingend ist, und zwar rot-zuerst gelernt:** Ohne ihn ließ eine fehlende Sperre
/// den Test nicht fallen, sondern **hängen** — die Beobachtungsschleife wartete auf einen
/// Warteschlangen-Eintrag, den es nie gab, und der Lauf lief in den 480-Sekunden-Watchdog. Ein
/// Hänger ist als Fehlersignal unbrauchbar: Er sieht aus wie ein kaputter Simulator, nicht wie ein
/// kaputter Code. Mit Deckel fällt derselbe Fall schnell und benennt sich selbst.
///
/// **B-692 — warum reine `Task.yield()`-Runden dafür nicht reichten.** Die frühere Fassung zählte
/// ausschließlich `Task.yield()`-Durchläufe und behauptete in ihrer eigenen Dokumentation, damit
/// die Auslastung des Rechners nicht mitzumessen. Das stimmt nicht: `Task.yield()` reiht die
/// eigene Aufgabe nur wieder in denselben kooperativen Pool ein. Sind dessen Threads von den
/// nebenläufig laufenden Tests desselben Ziels belegt, kehrt jeder Yield sofort zurück, **ohne
/// dass die erwartete Aufgabe je an die Reihe kommt**. Belegt am 2026-08-10: 10 000 Verrichtungen
/// in 0,025 Sekunden aufgebraucht — 2,5 Mikrosekunden pro Runde, in denen nichts anderes lief.
/// Der Test fiel rot, obwohl der Code stimmte.
///
/// **Die Zweiteilung.** Zuerst `yields` Runden `Task.yield()`: der übliche Fall tritt nach einer
/// Handvoll ein und kostet keine Zeit. Danach `polls` Runden mit einer echten, kurzen
/// Unterbrechung — die gibt den Thread nachweislich frei, sodass die erwartete Aufgabe auch unter
/// Vollauslastung rechnen kann. **Der Deckel bleibt eine Zählung, keine Uhr** (die Lehre aus
/// B-610): Nicht die verstrichene Zeit entscheidet über Rot, sondern die Zahl ergebnisloser
/// Runden. Die Unterbrechung ist das Mittel, den Thread abzugeben, nicht das Maß.
///
/// Wird die Aufgabe abgebrochen, endet die Wartezeit sofort — ein Weiterdrehen ohne Unterbrechung
/// wäre genau die Leerlaufschleife, die diese Fassung vermeiden soll.
func waitUntil(
    _ expectation: String,
    yields: Int = 1_000,
    polls: Int = 2_000,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () async -> Bool
) async {
    for _ in 0..<yields {
        if await condition() { return }
        await Task.yield()
    }
    for _ in 0..<polls {
        if await condition() { return }
        do {
            try await Task.sleep(for: .milliseconds(1))
        } catch {
            Issue.record(
                "\(expectation) wurde abgebrochen, bevor die Bedingung eintrat",
                sourceLocation: sourceLocation
            )
            return
        }
    }
    Issue.record(
        "\(expectation) trat innerhalb von \(yields + polls) Verrichtungen nicht ein",
        sourceLocation: sourceLocation
    )
}

/// Legt die Quelle eines `SourceSnapshot` wirklich im Store an (B-616).
///
/// **Warum das nötig wurde.** Seit der Import vor jeder Stufe prüft, ob es die Quelle noch gibt,
/// ist ein Schnappschuss ohne zugehörige Zeile keine gültige Ausgangslage mehr — produktiv stammt
/// jeder Schnappschuss aus einem `@Query`-Treffer, es GIBT die Zeile also immer. Die Fixtures
/// bilden damit die Wirklichkeit ab, statt eine Lücke offenzuhalten, die es nur im Test gab.
func seedSource(_ snapshot: SourceSnapshot, in container: ModelContainer) throws {
    let context = ModelContext(container)
    let source = Source(
        kind: snapshot.kind, displayName: snapshot.displayName, credentialRef: snapshot.credentialRef
    )
    source.id = snapshot.id
    source.epgOverrideSetAt = snapshot.epgOverrideSetAt
    context.insert(source)
    try context.save()
}

/// Kurzform für Tests, die nur eine `sourceID` haben und keinen Schnappschuss (B-616).
///
/// Seit die Cache-Schreibwege die Existenz der Quelle unter dem Tor prüfen, ist ein Bestand ohne
/// zugehörige `Source`-Zeile kein gültiger Ausgangszustand mehr — produktiv kann er nicht
/// entstehen. Tests, die **absichtlich** verwaiste Zeilen prüfen, rufen das hier bewusst nicht auf
/// und sagen im Test, warum.
///
/// **`kind` ist seit B-708 nicht mehr nur Beiwerk:** Der Quellentyp entscheidet, wonach „Neueste
/// zuerst" sortiert — nach dem Einstelldatum (Xtream) oder nach der Playlist-Position (M3U). Ein
/// Test, der datierte Zeilen einfüttert, muss deshalb auch eine Xtream-Quelle setzen; sonst prüft
/// er die Datumssortierung an einer Quelle, die gar keine benutzt.
func seedSource(
    sourceID: UUID, kind: SourceKind = .m3uURL, in container: ModelContainer
) throws {
    let context = ModelContext(container)
    let source = Source(kind: kind, displayName: "Testquelle")
    source.id = sourceID
    context.insert(source)
    try context.save()
}

/// Ein frisches, leeres Verzeichnis für Dateiablage-Tests. Der Aufrufer räumt es selbst weg.
func makeTemporaryDirectory() throws -> URL {
    let url = URL(filePath: NSTemporaryDirectory())
        .appending(path: "b624-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
