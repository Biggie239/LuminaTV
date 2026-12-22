import Foundation
import Testing
@testable import IPTVSync

/// B-733 PR 2: Reine Adressauflösung — kein I/O, keine Logs, keine Keychain.
struct M3UEPGAddressResolutionTests {
    private let playlist = URL(string: "https://provider.example/get.php?username=demo&password=secret")!
    private let nonXtream = URL(string: "https://provider.example/playlist.m3u")!
    private let headerGuide = "https://guide.example/xmltv.xml"
    private let customGuide = "https://custom.example/xmltv.php?username=demo&password=secret"

    private func url(_ raw: String) throws -> URL {
        try #require(URL(string: raw))
    }

    // MARK: - Ableitung

    @Test(arguments: [
        "http://host.example/get.php",
        "https://host.example/get.php",
        "http://host.example:8080/get.php",
        "https://host.example/sub/get.php",
        "http://127.0.0.1/get.php",
        "http://host.example/get.php?username=demo&password=secret",
        "http://user:pass@host.example/get.php?username=demo",
    ])
    func derivesXMLTVByReplacingLastPathComponent(raw: String) throws {
        let playlistURL = try url(raw)
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: nil, overrideExpected: false, rawHeaderValue: nil, playlistURL: playlistURL
        )
        guard case .feeds(let feeds, origin: .derived, droppedHeaderCandidates: _) = outcome else {
            Issue.record("erwartete Ableitung für \(raw), bekam \(outcome)")
            return
        }
        let derived = try #require(feeds.first)
        #expect(feeds.count == 1)
        #expect(derived.lastPathComponent == "xmltv.php")
        #expect(derived.scheme == playlistURL.scheme)
        #expect(derived.host == playlistURL.host)
        #expect(derived.port == playlistURL.port)
        #expect(derived.user == playlistURL.user)
        #expect(derived.password == playlistURL.password)
        #expect(derived.query == playlistURL.query)
        #expect(derived.path.hasSuffix("/xmltv.php"))
        #expect(derived.path.contains("get.php") == false)
    }

    @Test(arguments: [
        "http://host.example/GET.PHP",
        "http://host.example/get.php/",
        "http://host.example/getx.php",
        "http://host.example/xmltv.php",
        "http://host.example/",
        "http://host.example/playlist.m3u?file=get.php",
        "rtsp://host.example/get.php",
        "file:///tmp/get.php",
    ])
    func doesNotDeriveFromNonMatchingPlaylistURL(raw: String) throws {
        let playlistURL = try url(raw)
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: nil, overrideExpected: false, rawHeaderValue: nil, playlistURL: playlistURL
        )
        guard case .none = outcome else {
            Issue.record("erwartete keine Ableitung für \(raw), bekam \(outcome)")
            return
        }
    }

    /// T1: Ein kodierter Trenner (`%2F`) im Pfad-Präfix muss kodiert bleiben. Über `path` (dekodiert)
    /// würde der Rundlauf über `URLComponents` aus dem einen Pfadsegment `tenant%2Ftoken` zwei
    /// Segmente `tenant/token` machen — eine andere Ressource. `percentEncodedPath` verhindert das.
    @Test func derivationKeepsAnEncodedSeparatorInThePathPrefixEncoded() throws {
        let playlistURL = try url("http://host.example/tenant%2Ftoken/get.php")
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: nil, overrideExpected: false, rawHeaderValue: nil, playlistURL: playlistURL
        )
        guard case .feeds(let feeds, origin: .derived, droppedHeaderCandidates: _) = outcome else {
            Issue.record("erwartete Ableitung, bekam \(outcome)")
            return
        }
        let derived = try #require(feeds.first)
        #expect(derived.absoluteString == "http://host.example/tenant%2Ftoken/xmltv.php")
    }

    /// Query, Userinfo und Passwort dürfen beim Zusammenbauen über
    /// `URLComponents` nicht umkodiert werden. `URL.query`/`.user`/`.password` sind bereits
    /// dekodiert und würden ein `+` oder ein kodiertes `/` in der Query nicht sichtbar machen —
    /// deshalb wird hier gegen `absoluteString` geprüft.
    @Test func derivationFreezesPercentEncodedQueryAndUserinfo() throws {
        let playlistURL = try url(
            "http://user%2Bname:pa%2Bss@host.example/get.php?token=a%2Bb&path=x%2Fy"
        )
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: nil, overrideExpected: false, rawHeaderValue: nil, playlistURL: playlistURL
        )
        guard case .feeds(let feeds, origin: .derived, droppedHeaderCandidates: _) = outcome else {
            Issue.record("erwartete Ableitung, bekam \(outcome)")
            return
        }
        let derived = try #require(feeds.first)
        #expect(derived.absoluteString == "http://user%2Bname:pa%2Bss@host.example/xmltv.php?token=a%2Bb&path=x%2Fy")
    }

    /// Ein Host, der über `URLComponents` als leerer String geparst wird
    /// (drei Slashes), muss den Host-Guard treffen — bisher deckte kein Testfall diesen Zweig ab.
    @Test func doesNotDeriveFromURLWithEmptyHost() throws {
        let playlistURL = try url("http:///get.php")
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: nil, overrideExpected: false, rawHeaderValue: nil, playlistURL: playlistURL
        )
        guard case .none = outcome else {
            Issue.record("erwartete keine Ableitung bei leerem Host, bekam \(outcome)")
            return
        }
    }

    // MARK: - Kopfwert

    @Test func nilHeaderWithoutDerivationIsNoAddress() {
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: nil, overrideExpected: false, rawHeaderValue: nil, playlistURL: nonXtream
        )
        #expect(outcome == .none(.noAddress))
    }

    @Test func whitespaceHeaderWithoutDerivationIsNoAddress() {
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: nil, overrideExpected: false, rawHeaderValue: "   ", playlistURL: nonXtream
        )
        #expect(outcome == .none(.noAddress))
    }

    @Test func singleHeaderAddressBecomesOneFeed() throws {
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: nil, overrideExpected: false,
            rawHeaderValue: headerGuide, playlistURL: nonXtream
        )
        #expect(outcome == .feeds([try url(headerGuide)], origin: .playlistHeader))
    }

    @Test func commaListSplitsIntoHeaderFeeds() throws {
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: nil, overrideExpected: false,
            rawHeaderValue: "http://a.example/x.xml, https://b.example/y.xml",
            playlistURL: nonXtream
        )
        #expect(outcome == .feeds(
            [try url("http://a.example/x.xml"), try url("https://b.example/y.xml")],
            origin: .playlistHeader
        ))
    }

    @Test func headerCapKeepsFirstFiveValidAddresses() {
        let six = (1...6).map { "http://feed\($0).example/g.xml" }.joined(separator: ",")
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: nil, overrideExpected: false, rawHeaderValue: six, playlistURL: nonXtream
        )
        guard case .feeds(let feeds, origin: .playlistHeader, droppedHeaderCandidates: _) = outcome else {
            Issue.record("erwartete Kopf-Feeds, bekam \(outcome)")
            return
        }
        #expect(feeds.count == 5)
        #expect(feeds.last?.absoluteString == "http://feed5.example/g.xml")
    }

    @Test func onlyUnusableHeaderWithoutDerivationIsUnusableHeaderAddress() {
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: nil, overrideExpected: false,
            rawHeaderValue: "ftp://bad.example/x.xml", playlistURL: nonXtream
        )
        #expect(outcome == .none(.unusableHeaderAddress))
    }

    @Test func mixedHeaderKeepsValidDropsUnusable() throws {
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: nil, overrideExpected: false,
            rawHeaderValue: "ftp://bad.example/x.xml,http://good.example/y.xml",
            playlistURL: nonXtream
        )
        #expect(outcome == .feeds([try url("http://good.example/y.xml")], origin: .playlistHeader))
    }

    // MARK: - Übersteuerung × Marker

    @Test func customAddressWinsOverHeaderAndDerivation() throws {
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: customGuide, overrideExpected: true,
            rawHeaderValue: headerGuide, playlistURL: playlist
        )
        #expect(outcome == .feeds([try url(customGuide)], origin: .custom))
    }

    @Test func customAddressWithoutMarkerStillWins() throws {
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: customGuide, overrideExpected: false,
            rawHeaderValue: headerGuide, playlistURL: playlist
        )
        #expect(outcome == .feeds([try url(customGuide)], origin: .custom))
    }

    @Test func markerWithoutLocalAddressDoesNotFallBack() {
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: nil, overrideExpected: true,
            rawHeaderValue: headerGuide, playlistURL: playlist
        )
        #expect(outcome == .none(.customAddressMissingOnDevice))
    }

    /// Arbeitsliste Punkt 1: Eine GESETZTE, aber unbrauchbare eigene Adresse fällt nicht mehr
    /// still auf Kopf/Ableitung zurück — sie zählt genauso als „keine benutzbare eigene Adresse"
    /// wie eine gar nicht vorhandene. Vor dem Fix nahm dieser Zweig den Kopf, weil `presentCustom`
    /// hier nicht `nil` ist.
    @Test func markerWithUnusableLocalAddressDoesNotFallBack() {
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: "kein url", overrideExpected: true,
            rawHeaderValue: headerGuide, playlistURL: playlist
        )
        #expect(outcome == .none(.customAddressMissingOnDevice))
    }

    /// Custom-Seite: Eine eigene Adresse ohne Host (drei Slashes) ist
    /// laut `validHTTPURL` unbrauchbar und muss denselben Marker-Zweig treffen wie ein leerer oder
    /// syntaktisch ungültiger Wert — bisher deckte kein Testfall den fehlenden Host ab.
    @Test func markerWithHostlessLocalAddressDoesNotFallBack() {
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: "http:///get.php", overrideExpected: true,
            rawHeaderValue: headerGuide, playlistURL: playlist
        )
        #expect(outcome == .none(.customAddressMissingOnDevice))
    }

    @Test func neitherCustomNorMarkerFallsThroughToHeader() throws {
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: nil, overrideExpected: false,
            rawHeaderValue: headerGuide, playlistURL: playlist
        )
        #expect(outcome == .feeds([try url(headerGuide)], origin: .playlistHeader))
    }

    @Test func invalidCustomDoesNotAbortAndFallsThrough() throws {
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: "kein url", overrideExpected: false,
            rawHeaderValue: headerGuide, playlistURL: playlist
        )
        #expect(outcome == .feeds([try url(headerGuide)], origin: .playlistHeader))
    }

    // MARK: - Priorität

    @Test func headerBeatsPossibleDerivation() throws {
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: nil, overrideExpected: false,
            rawHeaderValue: headerGuide, playlistURL: playlist
        )
        #expect(outcome == .feeds([try url(headerGuide)], origin: .playlistHeader))
    }

    @Test func derivationUsedWhenHeaderEmpty() {
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: nil, overrideExpected: false,
            rawHeaderValue: nil, playlistURL: playlist
        )
        guard case .feeds(let feeds, origin: .derived, droppedHeaderCandidates: _) = outcome else {
            Issue.record("erwartete Ableitung, bekam \(outcome)")
            return
        }
        #expect(feeds.count == 1)
        #expect(feeds.first?.lastPathComponent == "xmltv.php")
    }

    @Test func clearingCustomReturnsToHeaderOrDerivation() {
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: nil, overrideExpected: false,
            rawHeaderValue: nil, playlistURL: playlist
        )
        guard case .feeds(_, origin: .derived, droppedHeaderCandidates: _) = outcome else {
            Issue.record("geleerte Übersteuerung muss wieder ableiten, bekam \(outcome)")
            return
        }
    }

    @Test func unusableHeaderStillAllowsDerivation() {
        let outcome = M3UEPGAddressResolution.resolve(
            customAddress: nil, overrideExpected: false,
            rawHeaderValue: "ftp://bad.example/x.xml", playlistURL: playlist
        )
        guard case .feeds(_, origin: .derived, droppedHeaderCandidates: _) = outcome else {
            Issue.record("unbrauchbarer Kopf darf eine Ableitung nicht blockieren, bekam \(outcome)")
            return
        }
    }

}

// MARK: - Kopf-Deckel (T2)

/// Eigene Erweiterung statt weiterer Methoden im Haupttyp: hält `M3UEPGAddressResolutionTests`
/// unter der SwiftLint-Grenze für die Typkörperlänge, ohne die Tests auf mehrere Dateien zu verteilen.
extension M3UEPGAddressResolutionTests {
    /// Sechs gültige Adressen → fünf Feeds, eine durch den Deckel verworfen.
    @Test func headerFeedsReportsOneDroppedWhenSixValidExceedTheCap() {
        let six = (1...6).map { "http://feed\($0).example/g.xml" }.joined(separator: ",")
        let result = M3UEPGAddressResolution.headerFeeds(from: six)
        #expect(result.feeds.count == 5)
        #expect(result.droppedCount == 1)
    }

    /// Drei gültige Adressen bleiben unter dem Deckel → nichts verworfen.
    @Test func headerFeedsReportsNoDroppedWhenUnderTheCap() {
        let three = (1...3).map { "http://feed\($0).example/g.xml" }.joined(separator: ",")
        let result = M3UEPGAddressResolution.headerFeeds(from: three)
        #expect(result.feeds.count == 3)
        #expect(result.droppedCount == 0)
    }

    /// Mischung aus gültigen und unbrauchbaren Kandidaten: `droppedCount` zählt nur die über den
    /// Deckel hinausgehenden GÜLTIGEN Adressen, nicht die separat aussortierten unbrauchbaren.
    /// Sechs gültige plus zwei unbrauchbare → fünf Feeds, genau eine verworfen (nicht drei).
    @Test func headerFeedsCountsOnlyValidAddressesDroppedByTheCapNotTheUnusableOnes() {
        let candidates = (["ftp://bad1.example/x.xml"]
            + (1...6).map { "http://feed\($0).example/g.xml" }
            + ["ftp://bad2.example/y.xml"]).joined(separator: ",")
        let result = M3UEPGAddressResolution.headerFeeds(from: candidates)
        #expect(result.feeds.count == 5)
        #expect(result.droppedCount == 1)
    }
}
