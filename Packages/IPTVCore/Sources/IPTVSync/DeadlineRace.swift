/// Startet Arbeit, auf die höchstens eine Frist lang gewartet wird (B-710).
///
/// Gebaut für die Bildstufe des Quellenwechsels: Sie ist die einzige Wartestelle, die an einer
/// fremden Gegenstelle hängt, und das Vollbild darüber hat bewusst keine Abbruch-Aktion. Ohne
/// Frist wäre ein nicht antwortender Bildserver eine Sackgasse.
///
/// Bewusst ohne Bezug zum Bildweg — nur so ist die Zeit- und Eigentumsregel ohne Netz,
/// Bildspeicher und Oberfläche prüfbar.
public enum DeadlineRace {
    /// Startet `work` als eigenständige Aufgabe und wartet höchstens `deadline` auf ihr Ende.
    ///
    /// **Nachbedingung, hart:** Die Rückkehr erfolgt spätestens nach `deadline` — unabhängig
    /// davon, was `work` tut. Das ist der Unterschied zu einem Rennen innerhalb einer
    /// Aufgabengruppe: Deren Bereich wartet auf alle Kinder, und Abbruch ist in Swift kooperativ,
    /// also hielte ein Abschnitt ohne Abbruchpunkt die Rückkehr beliebig lange auf.
    ///
    /// **Eigentum:** Die zurückgegebene Aufgabe gehört dem Aufrufer. Sie wird hier **nicht**
    /// abgebrochen — läuft `work` bei Fristablauf noch, läuft sie weiter. Der Aufrufer muss sie
    /// halten und beim nächsten Vorgang abbrechen, sonst entsteht genau der herrenlose Nachlauf,
    /// den diese Bauform vermeiden soll. Er muss außerdem sicherstellen, dass späte Ergebnisse
    /// von `work` keinen sichtbaren Zustand mehr verändern dürfen.
    public static func start(
        _ work: @escaping @Sendable () async -> Void,
        waitingAtMost deadline: Duration
    ) async -> Task<Void, Never> {
        // Das Ende wird über einen Strom gemeldet statt über `Task.value`: Auf eine fremde
        // Aufgabe zu warten lässt sich nicht abbrechen, das Lesen eines Stroms schon. Genau
        // daran hängt die harte Zusage oben.
        let (completion, signal) = AsyncStream<Void>.makeStream()
        let task = Task {
            await work()
            signal.finish()
        }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { for await _ in completion {} }
            group.addTask { try? await Task.sleep(for: deadline) }
            await group.next()
            group.cancelAll()
        }
        return task
    }
}
