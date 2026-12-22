import SwiftUI
import IPTVPlayback

/// Was die VLC-Bedienung dem Überspringen-Knopf meldet (B-907): wo der untere Bedienblock beginnt und ob gerade
/// eine Fläche (Wiedergabe-Menü, Senderliste, Programm-Info, tvOS-Panel) über dem Video liegt. Beides reist als
/// eine `PreferenceKey`-Meldung nach oben in `PlayerScreenContent`, statt Zustand zu duplizieren.
struct PlayerControlsMetrics: Equatable {
    /// Oberkante des unteren Bedienblocks (Titelzeile, Spulleiste, Zeiten, Chips) in globalen Koordinaten.
    /// Der Knopf setzt sich darüber, statt Abstände zu schätzen: Die Höhe folgt so Dynamic Type, Hoch- und
    /// Querformat, iPad und dem Overlay der Apple TV.
    var clusterTop: CGFloat?
    /// Eine Player-Fläche liegt über dem Video; der Knopf ist dann ausgeblendet und seine Zählung pausiert.
    var coversVideo = false

    /// Mehrere Melder: die höchste Oberkante (kleinster Wert), und „Fläche offen“, sobald einer es meldet.
    func merged(with other: PlayerControlsMetrics) -> PlayerControlsMetrics {
        let top: CGFloat?
        switch (clusterTop, other.clusterTop) {
        case let (a?, b?): top = min(a, b)
        case let (a?, nil): top = a
        case let (nil, b): top = b
        }
        return PlayerControlsMetrics(clusterTop: top, coversVideo: coversVideo || other.coversVideo)
    }
}

struct PlayerControlsMetricsKey: PreferenceKey {
    static let defaultValue = PlayerControlsMetrics()

    static func reduce(value: inout PlayerControlsMetrics, nextValue: () -> PlayerControlsMetrics) {
        value = value.merged(with: nextValue())
    }
}

/// Die eine Sichtbarkeitsregel des Knopfs (B-907). Zählung, VoiceOver-Ansage, Trefferfläche und tvOS-Fokus folgen
/// genau einem Zustand: „Kapsel frei sichtbar und Wiedergabe läuft“. Verdeckte oder pausierte Zeit zählt nicht,
/// ein verdecktes Angebot sagt nichts an und gibt keinen Fokus frei. Reine Funktionen.
enum SkipOfferVisibility {
    /// Eine offene Fläche blendet die Kapsel aus und nimmt ihr Treffer, VoiceOver und Fokus.
    static func isShown(surfaceOpen: Bool) -> Bool { !surfaceOpen }

    /// Ein Angebot steht und keine Fläche verdeckt es: gezeichnet, ansprechbar, ansagefähig, fokusfähig.
    static func isFree(present: Bool, surfaceOpen: Bool) -> Bool { present && isShown(surfaceOpen: surfaceOpen) }

    /// Die Zählung läuft nur bei laufender Wiedergabe und ohne verdeckende Fläche: Sie läuft nie unbemerkt ab.
    static func countdownAdvances(isPlaying: Bool, surfaceOpen: Bool) -> Bool { isPlaying && !surfaceOpen }

    /// Wo der Fokus in der Kapsel liegt. Ohne freie Kapsel oder bei Fokus außerhalb: `.none`.
    static func capsuleFocus(isFree: Bool, focusInCapsule: Bool, showsCountdown: Bool) -> SkipOfferCapsuleFocus {
        guard isFree, focusInCapsule else { return .none }
        return showsCountdown ? .multiple : .single
    }

    /// Ausgeblendete Bedienung (tvOS): Der Hauptknopf nimmt den Fokus, aber nur wenn die Kapsel frei ist und der
    /// Fokus nicht schon in ihr liegt.
    static func takesFocusWhenControlsHide(
        controlsVisible: Bool, surfaceOpen: Bool, focusInCapsule: Bool
    ) -> Bool {
        !controlsVisible && isShown(surfaceOpen: surfaceOpen) && !focusInCapsule
    }
}

/// Wo der Fokus gerade in der Kapsel „Überspringen“/„Nächste Folge“ liegt (B-907, tvOS-Fokusregel). Die Wurzel
/// liest daraus, wem Links/Rechts/Hoch/Runter gehören.
enum SkipOfferCapsuleFocus: Equatable, Sendable {
    /// Keine Kapsel gezeichnet oder der Fokus liegt außerhalb.
    case none
    /// Ein einzelner Knopf trägt den Fokus („Überspringen“ oder „Nächste Folge“ ohne Zählung).
    case single
    /// Die Kapsel mit zwei Knöpfen („Nächste Folge“ und „Abbrechen“) trägt den Fokus.
    case multiple
}

/// Richtung eines Fernbedienungs-Kommandos an der Wurzel (unabhängig von `MoveCommandDirection`, damit die
/// Tabelle ohne tvOS testbar bleibt).
enum SkipOfferRootDirection: Equatable, Sendable {
    case left, right, up, down
}

/// Was die Wurzel mit einem Richtungskommando tut.
enum SkipOfferRootCommand: Equatable, Sendable {
    /// Nichts: Die Fokus-Engine (oder der Scrubber) behandelt den Druck allein.
    case none
    /// Bedienung einblenden, ohne zu spulen.
    case reveal
    /// Bedienung einblenden und spulen.
    case seek(SeekAccelerator.Direction)
}

/// Die eine Tabelle der Wurzel-Kommandos (Fokusregel R3). Reine Funktion.
///
/// - Fokus nicht in der Kapsel: wie bisher. Links/Rechts spulen nur bei ausgeblendeter Bedienung (sonst gehören
///   sie dem fokussierten Scrubber), Hoch/Runter tun nichts.
/// - Einzelknopf: Links/Rechts spulen immer (der Knopf hat dafür keine Fokusbewegung); Hoch/Runter blenden bei
///   ausgeblendeter Bedienung nur ein, bei sichtbarer navigiert die Fokus-Engine.
/// - Kapsel mit zwei Knöpfen: Links/Rechts wechseln nur den Fokus und spulen nie; Hoch/Runter wie beim Einzelknopf.
enum SkipOfferRootCommandPolicy {
    static func command(
        for direction: SkipOfferRootDirection,
        capsuleFocus: SkipOfferCapsuleFocus,
        controlsVisible: Bool
    ) -> SkipOfferRootCommand {
        switch direction {
        case .left, .right:
            let seek: SkipOfferRootCommand = .seek(direction == .left ? .backward : .forward)
            switch capsuleFocus {
            case .none: return controlsVisible ? .none : seek
            case .single: return seek
            case .multiple: return .none
            }
        case .up, .down:
            guard capsuleFocus != .none else { return .none }
            return controlsVisible ? .none : .reveal
        }
    }
}

extension View {
    /// Meldet die eigene Oberkante (global) als unteren Bedienblock.
    func reportsPlayerBottomCluster() -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: PlayerControlsMetricsKey.self,
                    value: PlayerControlsMetrics(clusterTop: proxy.frame(in: .global).minY)
                )
            }
        }
    }

    /// Meldet, ob eine Player-Fläche über dem Video liegt.
    func reportsCoveringSurface(_ isOpen: Bool) -> some View {
        preference(key: PlayerControlsMetricsKey.self, value: PlayerControlsMetrics(coversVideo: isOpen))
    }
}

extension VLCPlayerControls {
    /// Liegt Wiedergabe-Menü, Senderliste, Programm-Info bzw. ein tvOS-Panel über dem Video? Dieselben Zustände
    /// steuern die Overlays selbst (hier nur gelesen, kein neuer Zustand).
    var coversVideoWithSurface: Bool {
        #if os(tvOS)
        openPanel != nil
        #else
        isTrackSheetOpen || isChannelListOpen || isProgrammeInfoShown
        #endif
    }
}
