import SwiftUI
import IPTVDesignSystem
import IPTVMetadata

#if !os(tvOS)
/// **Besetzung der Detailseiten auf iPhone und iPad** (B-898 R5b, Plan R5 3.1): Reihentitel und
/// Kreise (`CastCircle`: 56 in Klasse S, sonst 64) mit Name und — wie bisher — der Rolle darunter
/// (Nutzerentscheid). Ersetzt `CastRow`.
///
/// - Die Reihe läuft **randlos** über die volle Fensterbreite, die erste Karte sitzt auf der Randlinie
///   (`contentMargins` plus negativer Außenabstand um den Rand der Detailspalte, wie die Staffelzeile).
/// - Ab den Bedienungshilfe-Größen wird daraus eine **senkrechte Liste** (Kreis links, Name und Rolle
///   rechts): Ein Name unter einem 56-pt-Kreis wäre dort unlesbar.
/// - Die Identität einer Karte ist Name plus Vorkommen (`DetailCastRailLayout.ids`) — auch bei zwei
///   gleichen Namen stabil.
/// - Leere Besetzung → die Sektion (samt Titel) entfällt.
///
/// **VoiceOver:** Reihentitel ist eine Überschrift; jede Karte ein Element („Name, Rolle").
struct DetailCastRail: View {
    let cast: [CastMember]
    let metrics: DetailStageMetrics

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if !cast.isEmpty {
            VStack(alignment: .leading, spacing: metrics.grid.rowTitleToCards) {
                RailTitle(label: String(localized: "Besetzung"))
                if DetailCastRailLayout.usesVerticalList(dynamicTypeSize: dynamicTypeSize) {
                    verticalList
                } else {
                    horizontalRail
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var entries: [(id: String, member: CastMember)] {
        Array(zip(DetailCastRailLayout.ids(forNames: cast.map(\.name)), cast)).map { (id: $0, member: $1) }
    }

    private var diameter: CGFloat {
        DetailCastRailLayout.circleDiameter(widthClass: metrics.grid.widthClass)
    }

    private var horizontalRail: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: metrics.grid.columnGap) {
                ForEach(entries, id: \.id) { entry in
                    circle(entry.member, layout: .stacked)
                }
            }
        }
        .scrollIndicators(.hidden)
        // Randlos: Die Reihe läuft über den Rand der Detailspalte hinaus, die erste Karte steht über den
        // Inhaltsrand auf der Randlinie.
        .contentMargins(.leading, metrics.contentLeading, for: .scrollContent)
        .contentMargins(.trailing, metrics.contentTrailing, for: .scrollContent)
        .padding(.leading, -metrics.contentLeading)
        .padding(.trailing, -metrics.contentTrailing)
    }

    private var verticalList: some View {
        VStack(alignment: .leading, spacing: metrics.grid.columnGap) {
            ForEach(entries, id: \.id) { entry in
                circle(entry.member, layout: .row)
            }
        }
    }

    private func circle(_ member: CastMember, layout: CastCircle.Layout) -> some View {
        CastCircle(
            name: member.name,
            imageURL: member.profileURL.flatMap(URL.init(string:)),
            role: member.character,
            diameter: diameter,
            layout: layout
        )
    }
}
#endif
