import CoreGraphics
import Foundation
import IPTVModels

/// Ladeweg für Senderlogos (B-900) — eigener, schlanker Weg neben dem Plakatweg.
///
/// **Warum nicht einfach `PosterImagePreheater.shared`.** Rund 8 % der Sender von Testanbieter A zeigen auf
/// Logo-Server, die nie antworten (Messung 2026-11-18). Jeder solche Abruf belegt seinen Torplatz
/// bis zur Frist von 8 s. Auf dem geteilten Sechser-Tor würden tote Logos damit Plätze der
/// Startseiten-Plakate blockieren. Dieser Weg hat deshalb eine **eigene** Instanz mit eigenem
/// Vierer-Tor und eigenem Fehlermerker; Bildspeicher (`PosterImageCache.shared`) und Platte
/// (`PosterDiskStore.shared`) bleiben gemeinsam, damit dieselbe Adresse nie doppelt geladen wird.
///
/// **Fehlschläge gelten 5 Minuten je Adresse**, gleich welcher Art. Eine bekannt tote Adresse
/// zeigt in dieser Zeit sofort die Initialen, ohne Netz. Danach versucht die nächste sichtbare
/// Zeile es genau einmal neu. Eine Sperre je Server gibt es bewusst nicht (Plan-Nachtrag,
/// Abschnitt 14): Sie hätte eigene Zähl- und Rückfallregeln gebraucht, und laut Messung liegen
/// die toten Adressen ohnehin gebündelt in eigenen Kategorien.
///
/// **Helligkeitsklasse:** einmal je Adresse, direkt nach dem Laden auf einem 24 × 24-Abbild,
/// abseits des Hauptaktors. Gemerkt in einer gedeckelten Tabelle. Die Senderzeile liest sie
/// synchron und rechnet nie selbst.
@MainActor
public final class ChannelLogoStore {
    public static let shared = ChannelLogoStore()

    /// Ein ladefertiges Logo samt Kachelton.
    public struct Logo {
        public let image: CGImage
        public let tone: ChannelLogoTone
    }

    public enum LoadResult {
        case loaded(Logo)
        /// Die Adresse lieferte kein Bild (tot, Fehlerseite, Frist). Gemerkt für 5 Minuten.
        case unavailable
        /// Die Zeile ist weggescrollt — kein Urteil über die Adresse.
        case cancelled
    }

    static let failureLifetime: Duration = .seconds(300)
    static let byteLoadLimit = 4
    /// Eigenes, kleineres Tor der EPG-Icons (B-904 PR 2): Tote Icon-Server blockieren so nie
    /// Anbieterlogos, und zusammen bleiben es höchstens sechs Logo-Abrufe gleichzeitig.
    static let iconByteLoadLimit = 2
    /// Deckel der Helligkeitstabelle; ist er voll, wird sie geleert (Muster `knownSourceSizes`).
    static let toneCapacity = 20_000

    let preheater: PosterImagePreheater
    private var tones: [URL: ChannelLogoTone] = [:]

    // MARK: EPG-Icons (B-904, Zustand; Logik in `ChannelLogoStore+Icon.swift`)

    /// Eigener Bildweg der EPG-Icons: gehärteter Byte-Lader (`EPGIconByteLoader`), eigenes Tor mit
    /// `iconByteLoadLimit` Plätzen und eigener Fehlermerker; Bildspeicher und Platte gemeinsam mit
    /// den Anbieterlogos. `nil` = kein Icon-Weg (Vorgabe der bestehenden Tests).
    let iconPreheater: PosterImagePreheater?
    /// Die Platte der Icons (dieselbe wie für Anbieterlogos und Plakate). Gelesen nur über
    /// `iconFromDisk`: einmal lesen, prüfen, genau diese Bytes dekodieren.
    let iconDiskStore: PosterDiskStore?
    var iconReader: IconReader?
    /// Wird bei jedem `invalidate` und Leserwechsel erhöht (der lokale Anteil der Epoche).
    var iconLocalEpoch: UInt64 = 0
    /// **Die Veröffentlichungsepoche** (B-905 PR 5d, Plan §23.11): Zähler der Ereignisse „Programmführer
    /// geändert“, den die App von außen liefert (`setPublicationEpoch`). Anders als `iconLocalEpoch` steigt
    /// er schon beim Senden des Ereignisses, nicht erst bei dessen Zustellung an diesen Speicher — nur so
    /// verwirft eine Schreibstelle auch die Antwort, die zwischen beiden eintrifft. Geschlossen immer 0.
    var publicationEpoch: @MainActor @Sendable () -> UInt64 = { 0 }
    /// Offen (B-905 PR 5d): `admits` prüft auch die lokale Epoche. Geschlossen immer `false`.
    var publicationIsEnforced = false
    /// Nur für Tests: läuft in `runDisplay` unmittelbar vor jeder Annahme; in der App `nil`.
    var beforeDisplayCommitForTesting: (@MainActor () -> Void)?
    /// Adress-Merker je Schlüssel (auch „kein Icon“), mit Fassung für die Gültigkeit der Wahl.
    var iconEntries: [EPGIconKey: IconEntry] = [:]
    /// Je Quelle die zuletzt gemerkte Lesung (Nummer und Generation).
    var iconSourceReads: [UUID: IconSourceRead] = [:]
    /// Die getroffene Wahl je Anbieteradresse, Schlüssel und Feld.
    var iconChoices: [IconChoiceKey: IconChoice] = [:]
    /// Fortlaufende Fassung der Adress-Merker; nie zurückgesetzt, damit eine alte Wahl nie zu
    /// einer neuen Zeile passt.
    var nextIconEntryVersion: UInt64 = 1
    /// Fortlaufende Schreibfassung der Wahl-Merker (W2/W3).
    var nextIconChoiceSerial: UInt64 = 1

    init(
        preheater: PosterImagePreheater, iconPreheater: PosterImagePreheater? = nil,
        iconDiskStore: PosterDiskStore? = nil
    ) {
        self.preheater = preheater
        self.iconPreheater = iconPreheater
        self.iconDiskStore = iconDiskStore
    }

    convenience init() {
        self.init(preheater: PosterImagePreheater(
            failureLifetime: Self.failureLifetime,
            byteLoadTimeout: PosterImagePreheater.defaultByteLoadTimeout,
            byteLoadLimit: Self.byteLoadLimit,
            byteLoader: Self.loadBytes,
            diskStore: PosterDiskStore.shared
        ), iconPreheater: PosterImagePreheater(
            failureLifetime: Self.failureLifetime,
            byteLoadTimeout: PosterImagePreheater.defaultByteLoadTimeout,
            byteLoadLimit: Self.iconByteLoadLimit,
            // Ohne Plattenspeicher: Die Platte liest der Icon-Weg selbst (`iconFromDisk`), damit
            // genau die geprüften Bytes dekodiert werden; geschrieben wird im Lader nach der Prüfung.
            byteLoader: EPGIconByteLoader(diskStore: PosterDiskStore.shared).load,
            diskStore: nil
        ), iconDiskStore: PosterDiskStore.shared)
    }

    /// Synchroner Treffer für den ersten Aufbau einer Zeile: nur wenn Bild UND Kachelton schon
    /// bekannt sind. Fehlt der Ton (das Bild kam etwa über den Plakatweg in den Speicher),
    /// ergänzt ihn `load` — sonst wechselte die Kachel nach dem ersten Bild sichtbar die Farbe.
    public func cachedLogo(for url: URL, requiredPixelSize: Int) -> Logo? {
        guard let tone = tones[url],
              let image = PosterImageCache.shared.image(for: url, minimumPixelSize: requiredPixelSize)
        else { return nil }
        return Logo(image: image, tone: tone)
    }

    /// Gilt die Adresse gerade als tot? Synchron, ohne Netz.
    public func isKnownUnavailable(_ url: URL) -> Bool {
        guard let remembered = preheater.failedUntil[url] else { return false }
        return preheater.clock.now < remembered.expiry
    }

    public func load(url: URL, requiredPixelSize: Int) async -> LoadResult {
        if let cached = cachedLogo(for: url, requiredPixelSize: requiredPixelSize) {
            return .loaded(cached)
        }
        switch await preheater.prefetch(url: url, requiredPixelSize: requiredPixelSize) {
        case .loaded:
            // Fällt die passende Fassung zwischen Laden und Lesen aus dem Speicher (Verdrängung),
            // reicht auch eine kleinere — für ein Logo besser als die Initialen. Ist gar nichts
            // mehr da, zeigt die Zeile die Initialen; gemerkt wird das nicht, die nächste
            // Anzeige lädt erneut.
            guard let image = PosterImageCache.shared.image(
                for: url, minimumPixelSize: requiredPixelSize
            ) ?? PosterImageCache.shared.image(for: url) else {
                return .unavailable
            }
            let tone = await tone(for: url, image: image)
            if Task.isCancelled { return .cancelled }
            return .loaded(Logo(image: image, tone: tone))
        case .terminalFailure:
            return .unavailable
        case .cancelled:
            return .cancelled
        }
    }

    /// Beim Quellenwechsel (Muster `PosterImagePreheater.clearRememberedFailures`).
    public func clearRememberedFailures() {
        preheater.clearRememberedFailures()
        iconPreheater?.clearRememberedFailures()
    }

    /// Klassifiziert einmal je Adresse. Zwei Zeilen mit derselben Adresse können gleichzeitig
    /// rechnen; das ist bewusst hingenommen — das Ergebnis ist gleich und die Messung kostet
    /// nur ein 24 × 24-Abbild.
    func tone(for url: URL, image: CGImage) async -> ChannelLogoTone {
        if let known = tones[url] { return known }
        let sample = ToneSample(image: image)
        let tone = await Task.detached(priority: .utility) {
            ChannelLogoTone.classify(sample.image)
        }.value
        if tones.count >= Self.toneCapacity { tones.removeAll() }
        tones[url] = tone
        return tone
    }

    nonisolated private static func loadBytes(for url: URL) async throws -> Data {
        guard url.isFileURL else {
            return try await URLSession.shared.data(from: url).0
        }
        return try await Task.detached(priority: .utility) {
            try Data(contentsOf: url)
        }.value
    }
}

/// `CGImage` ist unveränderlich und threadsicher, bringt aber keine `Sendable`-Konformität mit —
/// dieselbe enge Begründung wie bei `DecodedPosterImage`.
private struct ToneSample: @unchecked Sendable {
    let image: CGImage
}
