import SwiftUI
import Testing
import UIKit
import IPTVDesignSystem
import IPTVSync
@testable import IPTVPlayer_iOS

#if DEBUG
/// B-898 R5c, Plan R5 Abschnitt 3.1 und 6: Messtest von Staffelzeile und Folgenzeilen am gerenderten Baustein
/// (Muster `DetailStageMeasureHostedTests`). Toleranz: ein Pixel. Geprüft wird:
/// - die Staffelzeile steht auf der Randlinie, der Chip hat eine Trefferfläche von 44 (Chip 32),
///   das Staffel-Download-Menü bleibt in der Zeile und hat dieselbe Trefferhöhe,
/// - die Folgenzeile trägt das Standbild aus `DetailStageMetrics.episodeArtworkSize` in beiden Breiten
///   (Klasse S: 2 von 6 Spalten, 820: 3 von 12), auf der Randlinie, mit Innenabstand 12,
/// - der Abstand zwischen Folgenzeilen ist der Rasterabstand,
/// - bei Bedienungshilfe-Schrift steht der Text unter dem Bild, sonst daneben mit Abstand 12.
@Suite @MainActor struct SeriesPartMeasureHostedTests {
    private final class Sink { var frames: [String: CGRect] = [:] }

    private func render<Content: View>(
        width: CGFloat, height: CGFloat, typeSize: DynamicTypeSize = .large, scheme: ColorScheme = .light,
        @ViewBuilder _ content: () -> Content
    ) async -> (frames: [String: CGRect], pixel: CGFloat) {
        let sink = Sink()
        let root = content()
            .environment(\.dynamicTypeSize, typeSize)
            .environment(\.colorScheme, scheme)
            .frame(width: width, height: height, alignment: .topLeading)
            .coordinateSpace(.named(DesignMeasure.space))
            .onPreferenceChange(DesignMeasureKey.self) { sink.frames = $0 }
            .ignoresSafeArea()
        let host = UIHostingController(rootView: root)
        host.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: height))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()
        for _ in 0..<12 {
            try? await Task.sleep(for: .milliseconds(40))
            host.view.layoutIfNeeded()
        }
        return (sink.frames, 1 / max(host.traitCollection.displayScale, 1))
    }

    private func approx(_ lhs: CGFloat, _ rhs: CGFloat, _ pixel: CGFloat) -> Bool { abs(lhs - rhs) <= pixel }

    private func presentation(_ index: Int, plot: String? = nil) -> SeriesEpisodePresentation {
        SeriesEpisodePresentation(
            episode: SeriesEpisodeProgressResolver.Episode(
                streamID: "s\(index)", seasonLabel: "Staffel 1", seasonNumber: 1,
                episodeLabel: "Folge \(index)", episodeNumber: index
            ),
            title: "Folge \(index)", imageURL: nil, durationText: "42 Min.", plot: plot,
            isFinished: false, progressFraction: nil, remainingText: nil, isLatest: false
        )
    }

    private func seasonRow(margin: CGFloat) -> some View {
        SeriesSeasonSegmentRow(
            labels: ["Staffel 1", "Staffel 2", "Staffel 3"], selection: .constant("Staffel 2"),
            downloadMenu: .init(
                title: "Staffel laden", accessibilityLabel: "Staffel laden", systemImage: "arrow.down.circle",
                isBusy: false, canStart: true, canStop: false, canRemove: false, action: { _ in }
            ),
            bleedInset: margin
        )
        .padding(.leading, margin)
        .padding(.trailing, margin)
    }

    private func episodeList(metrics: DetailStageMetrics, count: Int = 3) -> some View {
        LazyVStack(alignment: .leading, spacing: Spacing.s8) {
            ForEach(0..<count, id: \.self) { index in
                SeriesEpisodeRow(
                    item: presentation(index + 1), artworkSize: metrics.episodeArtworkSize, isExpanded: false,
                    requiresStartChoice: false, onPlay: { _ in }, onToggleDescription: {}
                )
                .designMeasured("row.\(index)")
            }
        }
        .padding(.leading, metrics.contentLeading)
        .padding(.trailing, metrics.contentTrailing)
    }

    // MARK: - Staffelzeile

    @Test(arguments: [393, 820] as [CGFloat])
    func seasonRowStartsOnTheMarginWithA44HitArea(width: CGFloat) async {
        let metrics = DetailStageMetrics(arrangement: .scene, windowWidth: width)
        let margin = metrics.contentLeading
        let result = await render(width: width, height: 200) { seasonRow(margin: margin) }
        guard let first = result.frames["season.chip.0"], let second = result.frames["season.chip.1"],
              let menu = result.frames["season.menu"], let row = result.frames["season.row"] else {
            Issue.record("Breite \(width): Messmarken fehlen: \(result.frames.keys.sorted())")
            return
        }
        #expect(approx(first.minX, margin, result.pixel), "erster Chip \(first.minX)")
        #expect(approx(row.minX, 0, result.pixel) && approx(row.maxX, width, result.pixel), "Leiste läuft bis zum Rand \(row.minX) … \(row.maxX)")
        #expect(approx(first.height, ChipButtonStyle.hitHeight, result.pixel), "Trefferhöhe \(first.height)")
        #expect(approx(second.minX - first.maxX, Spacing.s8, result.pixel), "Chipabstand \(second.minX - first.maxX)")
        #expect(approx(menu.height, ChipButtonStyle.hitHeight, result.pixel), "Menühöhe \(menu.height)")
        #expect(menu.minX > second.maxX, "Download-Menü bleibt am Ende der Zeile")
    }

    // MARK: - Folgenzeilen

    @Test(arguments: [393, 820] as [CGFloat])
    func episodeRowsCarryTheArtworkSizeOnTheMarginWithTwelveInset(width: CGFloat) async {
        let metrics = DetailStageMetrics(arrangement: .scene, windowWidth: width)
        // Eine Zeile: Die Marken von Standbild und Text sind je Zeile gleich und würden sich überschreiben.
        let result = await render(width: width, height: 600) { episodeList(metrics: metrics, count: 1) }
        let listResult = await render(width: width, height: 600) { episodeList(metrics: metrics) }
        guard let artwork = result.frames["episode.artwork"], let row0 = listResult.frames["row.0"],
              let row1 = listResult.frames["row.1"], let details = result.frames["episode.details"] else {
            Issue.record("Breite \(width): Messmarken fehlen: \(result.frames.keys.sorted())")
            return
        }
        let size = metrics.episodeArtworkSize
        #expect(approx(artwork.width, size.width, result.pixel), "Standbildbreite \(artwork.width)")
        #expect(approx(artwork.height, size.height, result.pixel), "Standbildhöhe \(artwork.height)")
        #expect(approx(row0.minX, metrics.contentLeading, result.pixel), "Zeile \(row0.minX)")
        #expect(approx(artwork.minY - row0.minY, Spacing.s12, result.pixel), "Innenabstand oben \(artwork.minY - row0.minY)")
        #expect(approx(row1.minY - row0.maxY, Spacing.s8, result.pixel), "Zeilenabstand \(row1.minY - row0.maxY)")
        #expect(details.minX >= artwork.maxX, "Text steht neben dem Bild")
        #expect(approx(details.minX - artwork.maxX, Spacing.s12, result.pixel), "Bild → Text \(details.minX - artwork.maxX)")
    }

    @Test func episodeRowsStackImageAboveTextWithAccessibilitySizes() async {
        let metrics = DetailStageMetrics(arrangement: .scene, windowWidth: 393, dynamicTypeSize: .accessibility3)
        let result = await render(width: 393, height: 900, typeSize: .accessibility3) { episodeList(metrics: metrics, count: 1) }
        guard let artwork = result.frames["episode.artwork"], let details = result.frames["episode.details"] else {
            Issue.record("Messmarken fehlen: \(result.frames.keys.sorted())")
            return
        }
        #expect(approx(artwork.width, metrics.episodeArtworkSize.width, result.pixel), "Das Bild behält sein Maß")
        #expect(details.minY >= artwork.maxY, "Text unter dem Bild")
        #expect(approx(details.minX, artwork.minX, result.pixel), "Text und Bild beginnen an derselben Kante")
    }

    /// Befund aus den Abnahmebildern (R5c): Ohne Standbild stand bei AX3/AX5 „Folge…" beziehungsweise „Fol…" in der
    /// Fläche. Die Schrift im Platzhalter ist auf xxxLarge gedeckelt (wie die Initialen im Besetzungskreis); die
    /// Fläche behält ihr Maß. Belegt wird, dass der gerenderte Text so breit ist wie sein natürlicher (ungekürzter)
    /// Zwilling und in die Fläche passt.
    @Test(arguments: [DynamicTypeSize.large, .accessibility3, .accessibility5])
    func theArtworkPlaceholderLabelIsNeverTruncated(typeSize: DynamicTypeSize) async {
        let metrics = DetailStageMetrics(arrangement: .scene, windowWidth: 393, dynamicTypeSize: typeSize)
        let size = metrics.episodeArtworkSize
        let result = await render(width: 393, height: 900, typeSize: typeSize) {
            VStack(alignment: .leading, spacing: Spacing.s16) {
                episodeList(metrics: metrics, count: 1)
                // Natürlicher Zwilling: dieselbe Schrift (auf xxxLarge gedeckelt) ohne Breitengrenze.
                Text(verbatim: "Folge 1")
                    .font(TextRole.mini.font.weight(.bold))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .fixedSize()
                    .designMeasured("twin.placeholder")
            }
        }
        guard let label = result.frames["episode.placeholder"], let twin = result.frames["twin.placeholder"],
              let artwork = result.frames["episode.artwork"] else {
            Issue.record("\(typeSize): Messmarken fehlen: \(result.frames.keys.sorted())")
            return
        }
        #expect(approx(artwork.width, size.width, result.pixel), "\(typeSize): Die Fläche behält ihr Maß \(artwork.width)")
        #expect(approx(label.width, twin.width, result.pixel), "\(typeSize): Text \(label.width) gekürzt gegen \(twin.width)")
        #expect(label.height <= twin.height + result.pixel, "\(typeSize): Text umgebrochen \(label.height) gegen \(twin.height)")
        #expect(label.width <= artwork.width, "\(typeSize): Text breiter als die Fläche")
    }
}
#endif
