import Foundation

/// Port der Wiedergabesitzung zum Abschnittsdienst (B-907, Plan 3.1, 11/A4).
///
/// **Ablageort `IPTVModels`, nicht `IPTVPlayerSession`:** Der Dienst (`EpisodeSegmentService`) liegt in
/// `IPTVMetadata`, die Sitzung kennt Metadaten nicht, und `IPTVMetadata` darf nicht von `IPTVPlayerSession`
/// abhängen. Liegt das Protokoll im gemeinsamen Grundmodul, sehen beide Seiten es, und die App reicht den Dienst
/// ohne Adapter durch.
///
/// Die Ausgabe ist versiegelt (`EpisodeSegmentDelivery.apply`): Marken gibt es nur unter Freigabe und Reset-Schutz.
public protocol EpisodeSegmentProviding: Sendable {
    func segments(for request: EpisodeSegmentRequest, permit: EpisodeSegmentFetchPermit) async -> EpisodeSegmentDelivery
}
