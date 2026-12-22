import CoreGraphics

/// **Die Auswahlregel Anbieterlogo gegen EPG-Icon** (B-904, Plan §3, Nachträge A4 und B).
///
/// Reine Regel ohne Zustand: Sie bekommt, was über beide Bilder bekannt ist, und sagt, welches
/// gezeigt wird. Gemessen wird der **Hochrechnungsfaktor** eines Bildes in seinem Logofeld — wie
/// viele Gerätepixel auf einen gelieferten Pixel kommen (`ChannelLogoLayout.requiredUpscale`,
/// ungedeckelt).
///
/// - Das Anbieterlogo ist die erste Wahl. Reicht es (Faktor ≤ 1,5, Nutzerentscheid E1), wird das
///   Icon weder gesucht noch geladen (`needsIcon`).
/// - Ist es „deutlich zu klein“, gewinnt das Icon nur, wenn es **deutlich besser** ist: Faktor
///   höchstens ein 1,25-tel des Anbieterfaktors (Mindestgewinn, A4). Sonst bleibt der Anbieter —
///   ein Wechsel ohne sichtbaren Unterschied wäre nur Unruhe.
/// - Fehlt das Anbieterlogo oder ist es tot, springt jedes ladbare Icon ein, auch ein kleines.
/// - Zeigt das Icon auf dieselbe Adresse wie der Anbieter, ist es kein zweites Bild (bei Testanbieter A
///   der Regelfall) und wird nicht geladen.
enum ChannelLogoChoice {
    /// Ab hier ist ein Anbieterlogo „deutlich zu klein“ (Nutzerentscheid E1, ungedeckelt).
    static let tooSmallAbove: CGFloat = 1.5 // raster-ausnahme: Hochrechnungsfaktor (Nutzerentscheid E1), kein Maß
    /// Um diesen Faktor muss das Icon besser sein, damit es den Anbieter ersetzt (A4).
    static let minimumGain: CGFloat = 1.25 // raster-ausnahme: Verhältnis der Faktoren (A4), kein Maß

    enum Provider: Equatable {
        /// Der Sender hat keine Logo-Adresse.
        case missing
        /// Die Adresse lieferte kein Bild (tot, gemerkt).
        case unavailable
        /// Geladen, mit diesem Hochrechnungsfaktor im Feld.
        case loaded(upscale: CGFloat)
    }

    enum Icon: Equatable {
        /// Die Programmdatei nennt für den Sender kein (sauberes) Icon.
        case none
        /// Das Icon hat dieselbe Adresse wie das Anbieterlogo.
        case sameAddress
        /// Das Icon lieferte kein Bild.
        case unavailable
        /// Geladen, mit diesem Hochrechnungsfaktor im Feld.
        case loaded(upscale: CGFloat)
    }

    enum Verdict: Equatable {
        case provider, icon, initials
    }

    /// Lohnt es, nach dem Icon zu fragen? Nur, wenn das Anbieterlogo fehlt, tot oder deutlich zu
    /// klein ist. `false` heißt: Leser und Icon-Lader bleiben unberührt.
    static func needsIcon(_ provider: Provider) -> Bool {
        switch provider {
        case .missing, .unavailable: true
        case let .loaded(upscale): upscale > tooSmallAbove
        }
    }

    static func verdict(provider: Provider, icon: Icon) -> Verdict {
        switch provider {
        case .missing, .unavailable:
            if case .loaded = icon { return .icon }
            return .initials
        case let .loaded(providerUpscale):
            guard providerUpscale > tooSmallAbove, case let .loaded(iconUpscale) = icon else {
                return .provider
            }
            return iconUpscale <= providerUpscale / minimumGain ? .icon : .provider
        }
    }
}
