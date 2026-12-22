import CoreGraphics

/// Maße der Senderzeile (B-898 R8a-2, Plan 6.2) als reine Rechnung. Die Klasse kommt aus derselben Quelle wie das
/// Logofeld (`LogoFieldClass`, nach der gemessenen Fensterbreite), nie aus der Size Class.
///
/// **Feste Höhe je Liste (N7):** Der Textblock reserviert seine volle Höhe, unabhängig davon, ob Jetzt/Gleich schon da
/// ist. Eine Zeile wächst deshalb nicht, wenn das Programm eintrifft. Die Zeilenhöhen unten sind **Nennwerte** bei
/// Standardschrift (Vielfache von 4); die Ansicht skaliert sie mit Dynamic Type (`@ScaledMetric`, Muster
/// `PosterCardText`) und summiert sie über `programmeBlockHeight` bzw. `compactBlockHeight`.
public struct ChannelRowMetrics: Equatable, Sendable {
    public let fieldClass: LogoFieldClass

    public init(fieldClass: LogoFieldClass) {
        self.fieldClass = fieldClass
    }

    private var isTV: Bool { fieldClass == .tv }

    /// Logofeld zu Text: 16 (Apple TV 32). Dieselbe Zahl trägt die Trennlinie.
    public var logoToText: CGFloat { isTV ? Spacing.s32 : Spacing.s16 }

    /// Innenabstand oben und unten: 12 (Apple TV 16).
    public var verticalPadding: CGFloat { isTV ? Spacing.s16 : Spacing.s12 }

    /// Innenabstand links und rechts: auf iPhone und iPad 0 (die Liste trägt den Rand selbst), auf dem Apple TV 24.
    /// Dort liegt der Fokusring um die ganze Zeile; der Abstand ist der Spalt zwischen Ring und Inhalt (Muster der
    /// Folgenzeile, R6b). Eine Quelle für `TVLiveChannelRow` und die gemeinsame `ChannelRow` auf dem Apple TV.
    public var horizontalPadding: CGFloat { isTV ? Spacing.s24 : 0 }

    /// Mindesthöhe der Zeile: 72 (S), 88 (M), 128 (Apple TV).
    public var minimumHeight: CGFloat {
        switch fieldClass {
        case .small: 72
        case .regular: 88
        case .tv: 128
        }
    }

    /// Sendername zu Hauptzeile: 4 (Apple TV 8).
    public var nameToMain: CGFloat { isTV ? Spacing.s8 : Spacing.s4 }
    /// Hauptzeile zu Balken: 8.
    public var mainToBar: CGFloat { Spacing.s8 }
    /// Balken zu „Danach“: 8.
    public var barToNext: CGFloat { Spacing.s8 }

    /// Balkenhöhe: 4 (Apple TV 8).
    public var barHeight: CGFloat { isTV ? Spacing.progressBarTV : Spacing.progressBar }

    /// Durchmesser des roten Punkts (N2): 8 (Apple TV 12).
    public var liveDotSize: CGFloat { isTV ? Spacing.s12 : Spacing.s8 }
    /// Abstand des Punkts zum Sendernamen: 8.
    public var liveDotToName: CGFloat { Spacing.s8 }

    // MARK: - Nennhöhen der Textzeilen (Standardschrift)

    /// Sendername (Rolle Meta: 13 pt, Apple TV 25 pt).
    public var nameLineHeight: CGFloat { isTV ? 32 : 16 }
    /// Hauptzeile (Rolle Zeilentitel: 17 pt, Apple TV 29 pt).
    public var mainLineHeight: CGFloat { isTV ? 36 : 24 }
    /// „Danach“ (Rolle Klein: 12 pt, Apple TV 25 pt).
    public var nextLineHeight: CGFloat { isTV ? 32 : 16 }

    /// Zeilen der Hauptzeile: einzeilig, ab Bedienungshilfe-Größen zweizeilig (Plan 6.2).
    public static func mainLineCount(isAccessibilitySize: Bool) -> Int {
        isAccessibilitySize ? 2 : 1
    }

    /// Volle Höhe des Programmblocks: Name, Hauptzeile (n Zeilen), Balken, „Danach“ — mit den vier Abständen.
    /// Die Zeilenhöhen kommen skaliert vom Aufrufer; ohne Skalierung sind es die Nennwerte.
    public func programmeBlockHeight(
        nameLine: CGFloat, mainLine: CGFloat, mainLines: Int, nextLine: CGFloat
    ) -> CGFloat {
        nameLine + nameToMain + mainLine * CGFloat(mainLines) + mainToBar + barHeight + barToNext + nextLine
    }

    /// Höhe des kompakten Blocks („Programm aus“, Quelle ohne Programmdaten): nur die Hauptzeile.
    public func compactBlockHeight(mainLine: CGFloat, mainLines: Int) -> CGFloat {
        mainLine * CGFloat(mainLines)
    }

    /// Nennhöhe des Programmblocks bei Standardschrift (einzeilig).
    public var nominalProgrammeBlockHeight: CGFloat {
        programmeBlockHeight(nameLine: nameLineHeight, mainLine: mainLineHeight, mainLines: 1, nextLine: nextLineHeight)
    }

    /// Nennhöhe der ganzen Zeile mit Programmblock: Block plus Innenabstand, mindestens die Mindesthöhe.
    public var nominalProgrammeRowHeight: CGFloat {
        max(minimumHeight, nominalProgrammeBlockHeight + 2 * verticalPadding)
    }

    /// Trennlinie ab der Textspalte: Logofeld plus Abstand.
    public func separatorLeadingInset(logoWidth: CGFloat) -> CGFloat {
        logoWidth + logoToText
    }
}
