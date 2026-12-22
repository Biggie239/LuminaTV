import Foundation
import SwiftData
import IPTVModels

/// **Lebt die Quelle noch?** — die eine Prüfung, die vor jedem Anlegen einer quellen-gebundenen
/// Zeile steht (B-616 für den Katalog-Cache, B-731 für die synchronisierten Nutzerdaten).
///
/// **Warum sie an der MUTATION sitzt und nicht am Auslöser.** Zwischen „darf ich?" und dem
/// eigentlichen Schreiben liegt beim Import minutenlanges Laden und beim Player der Weg vom
/// Zeitgeber bis zum `save()`. Wird die Quelle in dieser Zeit gelöscht, ist die Antwort von damals
/// wertlos — und es entstünde genau die verwaiste Zeile, die niemand mehr räumt.
///
/// **Warum sie allein nicht genügt.** Sie fragt den Store, und der Store kann sich zwischen Frage
/// und `save()` ändern. Tragfähig wird sie erst INNERHALB eines Tors, das den Schreibweg gegen die
/// Löschsequenz derselben Quelle serialisiert (`SourceWriteGate`) — dann gibt es lokal kein
/// Dazwischen mehr: Der Schreiber läuft entweder ganz vor der Löschung (seine Zeilen nimmt sie
/// mit) oder ganz danach (dann findet er keine Quelle und legt nichts an). Über iCloud bleibt
/// eine spätere Ankunft möglich; die wird bewusst nicht eingesammelt. `markFinished` gehört
/// dazu: Eine kurze Folge kann enden, ohne dass `record` je geschrieben hat.
func requireSourceExists(_ sourceID: UUID, in context: ModelContext) throws {
    let exists = try context.fetchCount(
        FetchDescriptor<Source>(predicate: #Predicate { $0.id == sourceID })
    ) > 0
    // Bewusst `ImportError.sourceRemoved` und kein eigener Fehlertyp je Repository: Die Bedeutung
    // ist an allen Stellen dieselbe, alle leben in diesem Modul, und jeder Zwischentyp müsste an
    // mehreren Stellen wieder übersetzt werden — mit dem Risiko, dass einer davon ihn in einen
    // echten Fehler verpackt und dem Nutzer eine Störung meldet, wo er selbst gelöscht hat.
    guard exists else { throw ImportError.sourceRemoved }
}
