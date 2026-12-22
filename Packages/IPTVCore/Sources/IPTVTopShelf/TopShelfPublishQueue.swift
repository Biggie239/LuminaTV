import Foundation

/// Reiht die Bühnen-Läufe hintereinander (B-868).
///
/// **Warum:** Ein Lauf besteht aus Bilder besorgen → Datei schreiben → Verzeichnis
/// zurückschneiden, mit Wartegrenzen dazwischen. Überlappen zwei Läufe, kann der Sweep des
/// älteren die eben besorgten Bilder des neueren löschen — der neuere schreibt danach Verweise
/// auf Dateien, die es nicht mehr gibt. `@MainActor` und die Aktoren der Speicher serialisieren
/// nur die einzelnen Schritte, nicht den Lauf als Ganzes.
///
/// **Garantie:** Ein Lauf beginnt erst, wenn der vorige vollständig zurückgekehrt ist. Damit
/// gehört jeder Sweep zu genau der Datei, die sein Lauf zuletzt geschrieben hat.
///
/// **Abbruch:** Wird der Aufrufer abgebrochen (SwiftUI ersetzt die Aufgabe), wird der Lauf
/// abgebrochen; `Task.isCancelled` im Lauf sieht das. Ein abgebrochener Lauf hält die
/// Schlange nur so lange auf, bis er an seinem nächsten Riegel aussteigt.
@MainActor
public final class TopShelfPublishQueue {
    private var letzterLauf: Task<Void, Never>?

    public init() {}

    /// Führt `arbeit` aus, sobald alle vorher eingereihten Läufe fertig sind, und kehrt erst
    /// nach ihrem Ende zurück.
    public func enqueue(_ arbeit: @escaping @MainActor () async -> Void) async {
        let vorher = letzterLauf
        let lauf = Task { @MainActor in
            await vorher?.value
            await arbeit()
        }
        letzterLauf = lauf
        await withTaskCancellationHandler {
            await lauf.value
        } onCancel: {
            lauf.cancel()
        }
    }
}
