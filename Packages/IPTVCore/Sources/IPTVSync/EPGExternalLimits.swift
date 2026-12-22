import Foundation

/// **Deckel für externe EPG-Quellen** (B-905, Plan §4.6, E4). Anbieter-Feeds kennen diese Grenzen
/// nicht und bleiben unverändert. Injizierbar, damit Tests die Grenzen ohne 300.000 Sendungen
/// oder 128 MiB erreichen.
///
/// **Byte-Deckel gesenkt nach dem Messpaket B-905 PR 5** (Nutzerentscheid 2026-12-06): Bindend ist der
/// Sendungsdeckel. Ein echter Anbieter-Feed (Testanbieter A) hat 90 MB entpackt und 18 MB als gzip bei 274.445
/// Sendungen (rund 330 Byte XML je Sendung); im Store sind es 474 Byte je Sendung. 300.000 Sendungen
/// brauchen damit rund 100 MB entpackt und rund 20 MB Download. 384 MiB entpackt lassen das 3,9-Fache an
/// XML je Sendung zu, 128 MiB Download einen Packfaktor ab 3. Vorher (512 MiB / 1 GiB) lag die
/// Plattenspitze eines Abrufs bei rund 1,9 GB, jetzt bei rund 0,9 GB.
struct EPGExternalLimits: Sendable, Equatable {
    /// Höchstens so viele Bytes im Download (128 MiB).
    var downloadBytes = 128 * 1024 * 1024
    /// Höchstens so viele Bytes entpackt (384 MiB).
    var unpackedBytes = 384 * 1024 * 1024
    /// Höchstens so viele Sendungen. Darüber wird gekürzt (`truncated`), der Abruf gelingt.
    var programmeCount = 300_000
    /// Sendungen, die später als `jetzt + previewSpan` beginnen, entfallen (7 Tage Vorschau).
    var previewSpan: TimeInterval = 7 * 24 * 60 * 60
    /// Höchstlänge des Titels in Zeichen.
    var titleLength = 500
    /// Höchstlänge der Beschreibung in Zeichen.
    var descriptionLength = 8_000
    /// Höchstens so viele Bytes in **einem** CDATA-Abschnitt (1 MiB).
    /// `XMLParser` übergibt einen CDATA-Block als ein einziges `Data` — vor jedem Textdeckel der App.
    /// Eine Vorprüfung der Datei lehnt einen Feed mit einem größeren Abschnitt als `tooLarge` ab, bevor
    /// der Parser läuft. 1 MiB liegt weit über jedem echten Text (Beschreibung: 8.000 Zeichen, höchstens
    /// rund 32 KB) und begrenzt die Spitze je Rückruf.
    var cdataSectionBytes = 1024 * 1024

    static let standard = EPGExternalLimits()
}

/// Die Regeln des Streaming-Imports für eine externe Quelle, **einmal je Lauf** berechnet: die
/// Vorschau-Grenze wandert während eines minutenlangen Imports nicht (gleiche Zusage wie bei
/// `EPGRetention.cutoff`).
struct EPGExternalStreamRules: Sendable {
    let limits: EPGExternalLimits
    let previewUntil: Date

    init(limits: EPGExternalLimits, now: Date) {
        self.limits = limits
        self.previewUntil = now.addingTimeInterval(limits.previewSpan)
    }

    /// `false`: Die Sendung beginnt hinter der Vorschau-Grenze.
    func admits(start: Date) -> Bool { start <= previewUntil }

    func clippedTitle(_ title: String) -> String { String(title.prefix(limits.titleLength)) }

    func clippedDescription(_ text: String?) -> String? {
        text.map { String($0.prefix(limits.descriptionLength)) }
    }
}
