import Foundation

/// **Der aufgelöste Zustand einer Live-Kategorie: Liste, Raster oder Liste ohne Programm** (B-878, B-898 R8b-2).
///
/// Das sind die **drei Zweige** der Kategorie mit eigener View-Identität — nicht mehr die Wahl des Nutzers. Gewählt
/// werden seit R8b-2 zwei unabhängige Werte (`LiveCategoryChoice`: Ansicht und „Programm anzeigen“); dieser Typ ist ihre
/// Abbildung (`LiveCategoryChoice.layout(signal:)`). Der Rohwert `plain` bleibt als **Altwert** lesbar: Ältere Fassungen
/// haben „EPG aus“ unter `storageKey` als `plain` gespeichert.
///
/// - `list`: die Senderliste mit Jetzt/Gleich und Fortschrittsbalken.
/// - `grid`: das EPG-Raster — nur bei Quellen mit Programmdaten (Nutzerentscheid 2026-11-14).
/// - `plain`: die Senderliste ohne Programmdaten („Programm anzeigen“ aus).
///
/// **Schlüsselname:** `SourceScopedDefaultsReset.preservedKeys` (`IPTVSync`) trägt dieselbe Zeichenkette;
/// `LiveCategoryLayoutTests` nagelt den Wert fest. Das Modul kann `IPTVSync` nicht importieren.
public enum LiveCategoryLayout: String, CaseIterable, Sendable {
    case list
    case grid
    case plain

    /// Der Schlüssel der gerätelokalen **Ansicht** (alle Live-Kategorien teilen ihn). Trägt `list` oder `grid`; ein
    /// gespeichertes `plain` ist der Altwert „EPG aus“.
    public static let storageKey = "liveCategoryLayout"

    /// Ob das Raster auf dieser Plattform angeboten wird: seit B-878 Schritt D überall (iPhone und iPad seit Schritt C).
    /// Bleibt als Schalter, falls eine Plattform es wieder verbergen muss — dann wirkt eine gewählte Rasteransicht als Liste.
    public static let isGridOffered = true
}

/// **Die Ansicht, die der Umschalter „Liste · Raster“ wählt** (B-898 R8b-2, N4 = b).
public enum LiveCategoryView: String, CaseIterable, Sendable {
    case list
    case grid
}

/// **Was sich die App je Gerät merkt: zwei unabhängige Werte** (B-898 R8b-2, Nutzerentscheide N4 = b, N5 = a).
///
/// - **Ansicht** (`LiveCategoryLayout.storageKey`): Liste oder Raster.
/// - **Programm anzeigen** (`programmeStorageKey`): ob die Senderzeilen Jetzt/Gleich und Balken zeigen und laden.
///
/// Wer das Programm ausschaltet, ins Raster geht und zurückkommt, findet die Liste weiter ohne Programm.
///
/// **Altwert:** Ein unter dem Ansichtsschlüssel gespeichertes `plain` („EPG aus“ bis R8b-1) heißt **Liste, Programm aus** —
/// solange der zweite Schlüssel fehlt. Sobald der Nutzer eine der beiden Wahlen ändert, schreiben die Setter **beide**
/// Rohwerte (`storedView`, `storedProgramme`); damit ist der Altwert abgelöst und geht in keinem Schritt verloren. Der
/// zweite Schlüssel ist dreiwertig (`on`, `off`, fehlend), weil „fehlend“ den Altwert ableiten lässt.
public struct LiveCategoryChoice: Equatable, Sendable {
    /// Der Schlüssel von „Programm anzeigen“ (gerätelokal, alle Live-Kategorien). `SourceScopedDefaultsReset.preservedKeys`
    /// trägt dieselbe Zeichenkette.
    public static let programmeStorageKey = "liveCategoryShowsProgramme"

    public var view: LiveCategoryView
    public var showsProgramme: Bool

    public init(view: LiveCategoryView, showsProgramme: Bool) {
        self.view = view
        self.showsProgramme = showsProgramme
    }

    /// Standard: Liste mit Programm.
    public static let standard = LiveCategoryChoice(view: .list, showsProgramme: true)

    /// Die Wahl aus den beiden gespeicherten Rohwerten. Unbekannte Werte fallen auf den Standard (Liste, Programm an);
    /// ein fehlender oder unbekannter zweiter Wert leitet sich aus dem Altwert `plain` des ersten ab.
    public init(storedView: String?, storedProgramme: String?) {
        let legacyPlain = storedView == LiveCategoryLayout.plain.rawValue
        self.view = storedView.flatMap(LiveCategoryView.init(rawValue:)) ?? .list
        switch storedProgramme {
        case "on": self.showsProgramme = true
        case "off": self.showsProgramme = false
        default: self.showsProgramme = !legacyPlain
        }
    }

    /// Rohwert für `LiveCategoryLayout.storageKey`.
    public var storedView: String { view.rawValue }

    /// Rohwert für `programmeStorageKey`.
    public var storedProgramme: String { showsProgramme ? "on" : "off" }

    /// Die Ansichten, die der Umschalter anbietet — in Anzeigereihenfolge. Ohne nachweislich vorhandene Programmdaten
    /// gibt es keinen Umschalter (leer): Das Signal liegt auf Quellenebene; „im Zweifel kein Raster“,
    /// also auch bei unbekanntem Signal und bei einem Lesefehler.
    public static func offeredViews(signal: SourceProgrammeSignal) -> [LiveCategoryView] {
        isRasterAvailable(signal: signal) ? LiveCategoryView.allCases : []
    }

    /// Ob „Programm anzeigen“ für diese Quelle etwas bewirken kann: nur bei nachweislich fehlendem Programm nicht.
    public static func programmeSwitchApplies(signal: SourceProgrammeSignal) -> Bool {
        signal != .absent
    }

    /// Was der ausgegraute Schalter „Programm anzeigen“ im Menü zeigt (B-982): Das Raster besteht aus Programm, dort steht
    /// er deshalb immer auf „an“. Sonst gilt der gespeicherte Wert. Reine Anzeige; `showsProgramme` bleibt unberührt und
    /// gilt nach der Rückkehr in die Liste wieder.
    public func programmeSwitchShowsOn(signal: SourceProgrammeSignal) -> Bool {
        layout(signal: signal) == .grid || showsProgramme
    }

    private static func isRasterAvailable(signal: SourceProgrammeSignal) -> Bool {
        LiveCategoryLayout.isGridOffered && signal == .available
    }

    /// **Die Abbildung auf die drei Zweige** (reine Funktion):
    /// - Raster gewählt und Programmdaten nachweislich da → `.grid`.
    /// - sonst (Liste gewählt oder Raster nicht angeboten) → `.list` mit Programm oder `.plain` ohne.
    ///
    /// Eine nicht angebotene Rasterwahl bleibt gespeichert und wirkt dort als Liste; bei einer Quelle mit Programm ist
    /// das Raster sofort wieder da. „Programm anzeigen“ gilt unabhängig vom Signal (Quelle ohne Programm: Liste mit
    /// Speicher, die Zeilenhöhe regelt `ChannelRowLayoutMode`).
    public func layout(signal: SourceProgrammeSignal) -> LiveCategoryLayout {
        if view == .grid, Self.isRasterAvailable(signal: signal) { return .grid }
        return showsProgramme ? .list : .plain
    }
}
