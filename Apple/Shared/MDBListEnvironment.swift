import SwiftUI
import IPTVMetadata

extension EnvironmentValues {
    /// **Die eine MDBList-Anbindung der App** (B-909, Plan 4): Der Bootstrap erzeugt sie genau einmal über dem
    /// lokalen Container (`AppBootstrapView.install`) und reicht sie hierüber an Einstellungen (PR 2) und
    /// Detailseiten (PR 3) weiter. Zwei Instanzen hätten zwei Kontexte, zwei Platzzähler und zwei Epochen.
    /// `nil`, solange der Container nicht geladen ist.
    @Entry var mdblistService: MDBListService?
}
