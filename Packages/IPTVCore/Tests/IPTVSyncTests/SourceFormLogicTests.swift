import Foundation
import Testing
import IPTVModels
@testable import IPTVSync

/// B-765: `SourceFormLogic` zog von `Apple/Shared` hierher (reine Ortsänderung, kein
/// Verhaltenswechsel) — bislang gab es dafür keine eigenständige Testdatei, nur den iOS-Build als
/// Regressionscheck. Diese Suite deckt die drei Funktionen ab, die jetzt auch `SourceImporter`
/// (Import) und `CredentialPairingStore` (Kopplungs-Empfang) über dieselbe Kern-Regel
/// (`M3UEPGAddressResolution.validHTTPURL`) nutzen — `errorDescription(for:)` bleibt bewusst in
/// `Apple/Shared/SourceFormLogic+ErrorDescription.swift` (App-Layer-Text) und ist hier nicht
/// mitgetestet.
struct SourceFormLogicTests {
    // MARK: - isValidHTTPURL

    @Test func acceptsPlainHTTPSURL() {
        #expect(SourceFormLogic.isValidHTTPURL("https://provider.example/playlist.m3u"))
    }

    @Test func acceptsHTTPURLWithUserinfoPortQueryAndFragment() {
        // Projektlehre „URL.host reicht nicht" (Positivliste über die volle URL, nicht nur den
        // Host): Nutzerinfo, Port, Query und Fragment dürfen die Prüfung nicht aus dem Tritt
        // bringen — `validHTTPURL` liest weiterhin Schema http/https und einen nicht-leeren Host.
        #expect(SourceFormLogic.isValidHTTPURL("http://user:pass@host.example:8080/get.php?a=1#frag"))
    }

    @Test(arguments: [
        "file:///etc/passwd",
        "javascript:alert(1)",
        "data:text/plain;base64,SGVsbG8=",
        "http://",
        "https://",
        "ftp://host.example/playlist.m3u",
        "",
        "   ",
    ])
    func rejectsNonHTTPOrHostlessAddresses(raw: String) {
        #expect(SourceFormLogic.isValidHTTPURL(raw) == false)
    }

    // MARK: - isPlainHTTPAddress

    @Test func isPlainHTTPAddressDetectsLowercaseHTTP() {
        #expect(SourceFormLogic.isPlainHTTPAddress("http://provider.example/playlist.m3u"))
    }

    @Test func isPlainHTTPAddressRejectsHTTPS() {
        #expect(SourceFormLogic.isPlainHTTPAddress("https://provider.example/playlist.m3u") == false)
    }

    @Test func isPlainHTTPAddressIgnoresLeadingWhitespace() {
        #expect(SourceFormLogic.isPlainHTTPAddress("   http://provider.example"))
    }

    @Test func isPlainHTTPAddressIsCaseInsensitive() {
        #expect(SourceFormLogic.isPlainHTTPAddress("HTTP://provider.example"))
    }

    // MARK: - isFormValid

    @Test func m3uFormValidWithPlaylistOnly() {
        #expect(SourceFormLogic.isFormValid(
            kind: .m3uURL,
            displayName: "Testanbieter B",
            playlistURL: "https://provider.example/playlist.m3u",
            serverURL: "",
            username: "",
            password: ""
        ))
    }

    @Test func m3uFormInvalidWithFileSchemePlaylist() {
        #expect(SourceFormLogic.isFormValid(
            kind: .m3uURL,
            displayName: "Testanbieter B",
            playlistURL: "file:///tmp/playlist.m3u",
            serverURL: "",
            username: "",
            password: ""
        ) == false)
    }

    @Test func m3uFormInvalidWithInvalidOverrideEvenIfPlaylistValid() {
        #expect(SourceFormLogic.isFormValid(
            kind: .m3uURL,
            displayName: "Testanbieter B",
            playlistURL: "https://provider.example/playlist.m3u",
            serverURL: "",
            username: "",
            password: "",
            epgOverrideURL: "javascript:alert(1)"
        ) == false)
    }

    @Test func xtreamFormValidWithServerUsernamePassword() {
        #expect(SourceFormLogic.isFormValid(
            kind: .xtream,
            displayName: "Testanbieter A",
            playlistURL: "",
            serverURL: "http://provider.example:8080",
            username: "demo",
            password: "secret"
        ))
    }

    @Test func xtreamFormInvalidWithoutPassword() {
        #expect(SourceFormLogic.isFormValid(
            kind: .xtream,
            displayName: "Testanbieter A",
            playlistURL: "",
            serverURL: "http://provider.example:8080",
            username: "demo",
            password: ""
        ) == false)
    }

    @Test func stalkerIsAlwaysInvalid() {
        #expect(SourceFormLogic.isFormValid(
            kind: .stalker,
            displayName: "Stalker",
            playlistURL: "https://provider.example/playlist.m3u",
            serverURL: "http://provider.example",
            username: "demo",
            password: "secret"
        ) == false)
    }

    @Test func emptyDisplayNameIsAlwaysInvalid() {
        #expect(SourceFormLogic.isFormValid(
            kind: .m3uURL,
            displayName: "   ",
            playlistURL: "https://provider.example/playlist.m3u",
            serverURL: "",
            username: "",
            password: ""
        ) == false)
    }

    // MARK: - encodeSecret

    @Test func encodesM3UPlaylistAsUTF8Bytes() throws {
        let raw = "https://provider.example/playlist.m3u"
        let secret = try #require(SourceFormLogic.encodeSecret(
            kind: .m3uURL, playlistURL: raw, serverURL: "", username: "", password: ""
        ))
        #expect(String(data: secret, encoding: .utf8) == raw)
    }

    @Test func encodesXtreamAsDecodablePayload() throws {
        let secret = try #require(SourceFormLogic.encodeSecret(
            kind: .xtream,
            playlistURL: "",
            serverURL: "https://provider.example:8443",
            username: "demo",
            password: "secret"
        ))
        let payload = try XtreamCredentialPayload.decoded(from: secret)
        #expect(payload.host == "provider.example")
        #expect(payload.port == 8443)
        #expect(payload.https)
        #expect(payload.username == "demo")
        #expect(payload.password == "secret")
    }

    @Test func encodeSecretReturnsNilForStalker() {
        #expect(SourceFormLogic.encodeSecret(
            kind: .stalker, playlistURL: "https://provider.example", serverURL: "", username: "", password: ""
        ) == nil)
    }

    // MARK: - resolveForCreate / get.php → Xtream (B-805)

    @Test func resolveForCreatePromotesGetPhpM3UToXtream() throws {
        let url = "http://line.example/get.php?username=demo&password=secret&type=m3u_plus&output=ts"
        let resolution = try #require(SourceFormLogic.resolveForCreate(
            kind: .m3uURL, playlistURL: url, serverURL: "", username: "", password: ""
        ))
        #expect(resolution.kind == .xtream)
        let payload = try XtreamCredentialPayload.decoded(from: resolution.secret)
        #expect(payload.host == "line.example")
        #expect(payload.port == 80)
        #expect(payload.https == false)
        #expect(payload.username == "demo")
        #expect(payload.password == "secret")
    }

    @Test func resolveForCreateKeepsPlainM3U() throws {
        let url = "https://cdn.example/playlist.m3u"
        let resolution = try #require(SourceFormLogic.resolveForCreate(
            kind: .m3uURL, playlistURL: url, serverURL: "", username: "", password: ""
        ))
        #expect(resolution.kind == .m3uURL)
        #expect(String(data: resolution.secret, encoding: .utf8) == url)
    }

    @Test func resolveForCreateSkipsPromotionWhenEPGOverrideSet() throws {
        let url = "http://line.example/get.php?username=demo&password=secret"
        let resolution = try #require(SourceFormLogic.resolveForCreate(
            kind: .m3uURL,
            playlistURL: url,
            serverURL: "",
            username: "",
            password: "",
            epgOverrideURL: "https://epg.example/guide.xml"
        ))
        #expect(resolution.kind == .m3uURL)
    }

    @Test func xtreamCredentialsRequiresUsernameAndPassword() {
        #expect(SourceFormLogic.xtreamCredentials(
            fromPlaylistURL: "http://line.example/get.php?username=demo"
        ) == nil)
        #expect(SourceFormLogic.xtreamCredentials(
            fromPlaylistURL: "http://line.example/playlist.m3u?username=demo&password=secret"
        ) == nil)
    }

    @Test func xtreamCredentialsIsCaseInsensitiveOnQueryKeys() throws {
        let payload = try #require(SourceFormLogic.xtreamCredentials(
            fromPlaylistURL: "https://host.example:8443/get.php?USERNAME=Demo&PASSWORD=s%2Becret"
        ))
        #expect(payload.host == "host.example")
        #expect(payload.port == 8443)
        #expect(payload.https)
        #expect(payload.username == "Demo")
        #expect(payload.password == "s+ecret")
    }

    @Test func promotedXtreamCreateFromV1Secret() throws {
        let url = "http://line.example/get.php?username=demo&password=secret"
        let secret = Data(url.utf8)
        let resolution = try #require(SourceFormLogic.promotedXtreamCreate(fromM3USecret: secret))
        #expect(resolution.kind == .xtream)
        let payload = try XtreamCredentialPayload.decoded(from: resolution.secret)
        #expect(payload.username == "demo")
    }

    @Test func promotedXtreamCreateNilWhenOverridePresent() throws {
        let secret = try #require(M3UCredentialPayload.secretData(
            playlistURL: "http://line.example/get.php?username=demo&password=secret",
            epgOverrideURL: "https://epg.example/guide.xml"
        ))
        #expect(SourceFormLogic.promotedXtreamCreate(fromM3USecret: secret) == nil)
    }

    @Test func editPathKeepsExistingM3UKindWithoutPromotion() throws {
        let url = "http://line.example/get.php?username=demo&password=secret"
        let secret = Data(url.utf8)
        // Bearbeiten speichert `CreateResolution(kind:secret:)` direkt — nie `resolveForCreate`.
        let edit = SourceFormLogic.CreateResolution(kind: .m3uURL, secret: secret)
        #expect(edit.kind == .m3uURL)
        #expect(edit.secret == secret)
        let create = try #require(SourceFormLogic.resolveForCreate(
            kind: .m3uURL, playlistURL: url, serverURL: "", username: "", password: ""
        ))
        #expect(create.kind == .xtream)
    }

    @Test func resolveForPairingSendFallsBackWhenOnlyM3UAccepted() throws {
        let url = "http://line.example/get.php?username=demo&password=secret"
        let resolution = try #require(SourceFormLogic.resolveForPairingSend(
            kind: .m3uURL, playlistURL: url, serverURL: "", username: "", password: "",
            acceptedKinds: [.m3uURL]
        ))
        #expect(resolution.kind == .m3uURL)
        #expect(String(data: resolution.secret, encoding: .utf8) == url)
    }

    @Test func resolveForPairingSendPromotesWhenXtreamAccepted() throws {
        let url = "http://line.example/get.php?username=demo&password=secret"
        let resolution = try #require(SourceFormLogic.resolveForPairingSend(
            kind: .m3uURL, playlistURL: url, serverURL: "", username: "", password: "",
            acceptedKinds: [.m3uURL, .xtream]
        ))
        #expect(resolution.kind == .xtream)
        let payload = try XtreamCredentialPayload.decoded(from: resolution.secret)
        #expect(payload.host == "line.example")
        #expect(payload.username == "demo")
        #expect(payload.password == "secret")
    }

    @Test func provisionalResubmitPlansReplaceWhenKindChanges() throws {
        let url = "http://line.example/get.php?username=demo&password=secret"
        let resolution = try #require(SourceFormLogic.resolveForCreate(
            kind: .m3uURL, playlistURL: url, serverURL: "", username: "", password: ""
        ))
        let plan = SourceFormLogic.provisionalResubmitPlan(
            existingKind: .m3uURL, resolution: resolution
        )
        guard case .replaceAfterDelete(let kind, let secret) = plan else {
            Issue.record("expected replaceAfterDelete")
            return
        }
        #expect(kind == .xtream)
        let payload = try XtreamCredentialPayload.decoded(from: secret)
        #expect(payload.username == "demo")
    }

    @Test func provisionalResubmitPlansUpdateWhenKindMatches() {
        let secret = Data("https://cdn.example/list.m3u".utf8)
        let resolution = SourceFormLogic.CreateResolution(kind: .m3uURL, secret: secret)
        let plan = SourceFormLogic.provisionalResubmitPlan(
            existingKind: .m3uURL, resolution: resolution
        )
        guard case .updateInPlace(let updated) = plan else {
            Issue.record("expected updateInPlace")
            return
        }
        #expect(updated == secret)
    }

    @MainActor
    @Test func createAfterSuccessfulDeleteSkipsCreateWhenDeleteFails() async {
        enum Probe: Error { case deleteFailed }
        var created = false
        do {
            try await SourceFormLogic.createAfterSuccessfulDelete(
                delete: { throw Probe.deleteFailed },
                create: { created = true }
            )
            Issue.record("expected delete failure to propagate")
        } catch is Probe {
            #expect(!created)
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    @MainActor
    @Test func createAfterSuccessfulDeleteRunsCreateAfterDelete() async throws {
        var order: [String] = []
        try await SourceFormLogic.createAfterSuccessfulDelete(
            delete: { order.append("delete") },
            create: { order.append("create") }
        )
        #expect(order == ["delete", "create"])
    }

    @Test func promotedXtreamCreatePreservesHostPortCredentials() throws {
        let url = "https://line.example:8443/get.php?username=demo&password=s%2Becret"
        let secret = Data(url.utf8)
        let resolution = try #require(SourceFormLogic.promotedXtreamCreate(fromM3USecret: secret))
        let payload = try XtreamCredentialPayload.decoded(from: resolution.secret)
        #expect(payload.host == "line.example")
        #expect(payload.port == 8443)
        #expect(payload.https)
        #expect(payload.username == "demo")
        #expect(payload.password == "s+ecret")
    }
}

@Suite("SourceFormLogic — Xtream-Passwort (B-994)")
struct SourceFormLogicXtreamPasswordTests {
    @Test("Mitkopierte Leerzeichen und Zeilenumbrüche am Rand fallen weg, innere bleiben", arguments: [
        ("geheim", "geheim"), ("geheim ", "geheim"), (" geheim\n", "geheim"), ("ge heim", "ge heim")
    ])
    func passwordIsTrimmed(entered: String, expected: String) throws {
        let secret = try #require(SourceFormLogic.encodeSecret(
            kind: .xtream, playlistURL: "", serverURL: "http://provider.example:80",
            username: "demo", password: entered
        ))
        #expect(try XtreamCredentialPayload.decoded(from: secret).password == expected)
    }

    @Test("Anlegen und manuelle Kopplung senden das bereinigte Passwort")
    func createAndPairingUseTheTrimmedPassword() throws {
        let create = try #require(SourceFormLogic.resolveForCreate(
            kind: .xtream, playlistURL: "", serverURL: "http://provider.example:80",
            username: "demo", password: "geheim "
        ))
        let pairing = try #require(SourceFormLogic.resolveForPairingSend(
            kind: .xtream, playlistURL: "", serverURL: "http://provider.example:80",
            username: "demo", password: "geheim ", acceptedKinds: [.xtream]
        ))
        #expect(try XtreamCredentialPayload.decoded(from: create.secret).password == "geheim")
        #expect(try XtreamCredentialPayload.decoded(from: pairing.secret).password == "geheim")
    }

    @Test("Ein Passwort nur aus Leerzeichen gilt als leer")
    func blankPasswordIsInvalid() {
        #expect(!SourceFormLogic.isFormValid(
            kind: .xtream, displayName: "Quelle", playlistURL: "",
            serverURL: "http://provider.example:80", username: "demo", password: "  "
        ))
    }
}
