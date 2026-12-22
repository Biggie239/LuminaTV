import Foundation
import Testing
@testable import IPTVModels

/// B-667. Die eine Zusage, die dieser Typ hält: Was auf dem Bildschirm landet, stammt aus der
/// Positivliste oder vom Aufrufer — **nie** aus dem Fehler selbst (ADR 0002).
@Suite("UserFacingErrorText")
struct UserFacingErrorTextTests {
    private static let fallback = "Neutraler Rückfallsatz."

    /// Der Kern. Ein realistischer URLSession-Fehler trägt die scheiternde Adresse samt
    /// Zugangsdaten in `userInfo` und in seiner Beschreibung — beides darf nirgends auftauchen.
    @Test("Adresse und Zugangsdaten aus dem Fehler erscheinen nie im Text")
    func keineAdresseImText() throws {
        let leakingURL = "http://anbieter.example:8080/live/nutzer/geheim123/42.ts"
        let error = NSError(
            domain: NSURLErrorDomain,
            code: NSURLErrorUserAuthenticationRequired,
            userInfo: [
                NSLocalizedDescriptionKey: "Zugriff verweigert für \(leakingURL)",
                NSURLErrorFailingURLErrorKey: try #require(URL(string: leakingURL)),
            ]
        )

        let text = UserFacingErrorText.message(for: error, fallback: Self.fallback)

        #expect(!text.contains("anbieter.example"))
        #expect(!text.contains("geheim123"))
        #expect(!text.contains(leakingURL))
        #expect(!text.contains(error.localizedDescription))
    }

    /// Gleiches Versprechen für den unbekannten Fall — gerade dort war der alte Rückfallzweig.
    @Test("Unbekannte Kennung ergibt den Rückfallsatz, nicht den Fremdtext")
    func unbekannteKennung() {
        let error = NSError(
            domain: "FremdeBibliothek",
            code: 4_711,
            userInfo: [NSLocalizedDescriptionKey: "Fehler bei http://host/geheim"]
        )

        let text = UserFacingErrorText.message(for: error, fallback: Self.fallback)

        #expect(text.hasPrefix(Self.fallback))
        #expect(!text.contains("geheim"))
        // Der Bereichsname einer fremden Bibliothek wird nicht gezeigt (siehe unten), der Code schon.
        #expect(text.contains("\(UserFacingErrorText.foreignDomainToken) 4711"))
    }

    /// `NSError.domain` ist ein beliebiger String. Eine fremde Bibliothek kann dort die
    /// scheiternde Adresse hineinschreiben — dann hätte der Zahlencode selbst die Zusage gebrochen,
    /// die der Satz darüber hält.
    @Test("Ein nicht gelisteter Bereichsname wird ersetzt, sein Code bleibt")
    func fremderBereichsname() {
        let error = NSError(domain: "http://anbieter.example/nutzer/geheim123", code: 7)

        let text = UserFacingErrorText.message(for: error, fallback: Self.fallback)

        #expect(!text.contains("anbieter.example"))
        #expect(!text.contains("geheim123"))
        #expect(text.contains("\(UserFacingErrorText.foreignDomainToken) 7"))
    }

    /// Und dieselbe Prüfung für den verschachtelten Fehler — der zweite Weg in denselben Text.
    @Test("Auch der verschachtelte Bereichsname wird ersetzt")
    func fremderBereichsnameVerschachtelt() {
        let underlying = NSError(domain: "http://host/user/pw", code: 9)
        let error = NSError(
            domain: NSURLErrorDomain, code: NSURLErrorTimedOut,
            userInfo: [NSUnderlyingErrorKey: underlying]
        )

        let text = UserFacingErrorText.message(for: error, fallback: Self.fallback)

        #expect(!text.contains("host/user/pw"))
        #expect(text.contains("\(NSURLErrorDomain) \(NSURLErrorTimedOut)"))
        #expect(text.contains("\(UserFacingErrorText.foreignDomainToken) 9"))
    }

    /// Apples eigene Kennungen müssen weiterhin lesbar durchkommen — sonst wäre die Fehlersuche
    /// wieder blind, und genau dafür steht der Zahlencode überhaupt da.
    @Test("Bekannte Bereiche bleiben sichtbar")
    func bekannteBereicheBleiben() {
        let text = UserFacingErrorText.message(
            for: NSError(domain: NSCocoaErrorDomain, code: 134_060), fallback: Self.fallback
        )

        #expect(text.contains("\(NSCocoaErrorDomain) 134060"))
    }

    @Test("Bekannte Kennung ergibt ihren eigenen Satz")
    func bekannteKennung() {
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet)
        let erwartet = UserFacingErrorText.knownReason(
            domain: NSURLErrorDomain, code: NSURLErrorNotConnectedToInternet
        )

        let text = UserFacingErrorText.message(for: error, fallback: Self.fallback)

        #expect(erwartet != nil)
        #expect(text.hasPrefix(erwartet!))
        #expect(!text.hasPrefix(Self.fallback))
    }

    /// Der Offline-Satz hängt an der FehlerKLASSE, nicht an einer Schreibweise: Flugmodus VOR der
    /// Anfrage meldet `-1009`, Flugmodus WÄHREND der Anfrage `-1005`. Beide sind derselbe Zustand.
    @Test("Fehlender Weg ins Netz erhält den gezielten Offline-Satz")
    func offlineGrundNurBeiFehlenderVerbindung() {
        let offlineSatz = String(localized: "Keine Internetverbindung.")
        for code in [URLError.Code.notConnectedToInternet, .networkConnectionLost,
                     .dataNotAllowed, .internationalRoamingOff] {
            #expect(UserFacingErrorText.offlineReason(for: code) == offlineSatz)
        }
        // Ein unerreichbarer Wirt ist KEINE Offline-Aussage — er tritt bei bester Verbindung auf.
        #expect(UserFacingErrorText.offlineReason(for: .cannotFindHost) == nil)
        #expect(UserFacingErrorText.offlineReason(for: .cannotConnectToHost) == nil)
        #expect(UserFacingErrorText.offlineReason(for: .timedOut) == nil)
        #expect(UserFacingErrorText.offlineReason(for: nil) == nil)
    }

    /// SwiftData und AVFoundation tragen den eigentlichen Grund regelmäßig nur im verschachtelten
    /// Fehler. Ohne diesen Schritt bekäme der häufigste echte Fall den neutralen Satz.
    @Test("Der verschachtelte Fehler zählt mit")
    func verschachtelterFehler() {
        let underlying = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        let error = NSError(
            domain: "NSCocoaErrorDomain",
            code: 134_060,
            userInfo: [NSUnderlyingErrorKey: underlying]
        )
        let erwartet = UserFacingErrorText.knownReason(
            domain: NSURLErrorDomain, code: NSURLErrorTimedOut
        )

        let text = UserFacingErrorText.message(for: error, fallback: Self.fallback)

        #expect(text.hasPrefix(erwartet!))
        #expect(text.contains("\(NSCocoaErrorDomain) 134060 · \(NSURLErrorDomain) \(NSURLErrorTimedOut)"))
    }

    @Test("Zusätzliche Kennungen des Aufrufers greifen — aber erst nach der gemeinsamen Liste")
    func zusaetzlicheKennungen() {
        let eigener = "Dieses Format kann nicht abgespielt werden."
        let extra: (String, Int) -> String? = { domain, code in
            (domain == "AVFoundationErrorDomain" && code == -11_828) ? eigener : nil
        }

        let eigenerFall = UserFacingErrorText.message(
            for: NSError(domain: "AVFoundationErrorDomain", code: -11_828),
            fallback: Self.fallback,
            extraReason: extra
        )
        #expect(eigenerFall.hasPrefix(eigener))

        // Die gemeinsame Liste gewinnt: Ein `extraReason`, das dieselbe Kennung anders beantwortet,
        // darf den netzweiten Satz nicht verdrängen.
        let gemeinsamerFall = UserFacingErrorText.message(
            for: NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut),
            fallback: Self.fallback,
            extraReason: { _, _ in "Abweichender Satz" }
        )
        #expect(!gemeinsamerFall.hasPrefix("Abweichender Satz"))
    }

    /// Ohne Fehler gibt es keinen Zahlencode, den man zeigen könnte — dann bleibt es beim Satz.
    @Test("Ohne Fehler nur der Rückfallsatz")
    func ohneFehler() {
        #expect(UserFacingErrorText.message(for: nil, fallback: Self.fallback) == Self.fallback)
        #expect(UserFacingErrorText.reason(for: nil, fallback: Self.fallback) == Self.fallback)
    }

    @Test("Die einzeilige Fassung trägt keinen Zahlencode")
    func einzeiligeFassung() {
        let error = NSError(domain: "FremdeBibliothek", code: 4_711)

        let text = UserFacingErrorText.reason(for: error, fallback: Self.fallback)

        #expect(text == Self.fallback)
        #expect(!text.contains("4711"))
    }

    // MARK: - detailedNetworkReason (B-744)

    /// **Der Befund aus B-744.** Wird die App während einer langen Übertragung eingefroren, stirbt
    /// die Verbindung als `-1005`. Die grobe Auskunft nennt das „Keine Internetverbindung." —
    /// und das stand am Gerät auf dem Schirm, während das WLAN nachweislich lief. Die feine
    /// Auskunft muss hier einen ANDEREN Satz liefern, sonst ist der Befund zurück.
    @Test("Abgerissene Verbindung wird nicht mehr als fehlendes Netz beschrieben")
    func abgerisseneVerbindungBekommtEigenenSatz() throws {
        let fein = try #require(UserFacingErrorText.detailedNetworkReason(for: .networkConnectionLost))
        let grob = try #require(UserFacingErrorText.offlineReason(for: .networkConnectionLost))

        #expect(
            fein == UserFacingErrorText.knownReason(
                domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost
            )
        )
        #expect(fein != grob, "Der abgerissene Transfer liest sich wieder wie ein fehlendes Netz.")
    }

    /// Die Gegenprobe zu B-701: Wer im Flugmodus startet, ist wirklich offline und behält seinen
    /// Satz. Dieser Fall ist der Grund, warum die grobe Auskunft nicht ersetzt, sondern nur
    /// nachgeordnet wurde.
    @Test("Ein wirklich offline stehendes Gerät behält seinen Offline-Satz")
    func offlineGeraetBehaeltSeinenSatz() {
        #expect(
            UserFacingErrorText.detailedNetworkReason(for: .notConnectedToInternet)
                == UserFacingErrorText.offlineReason(for: .notConnectedToInternet)
        )
    }

    /// **Die zweite Stufe ist tragend, nicht dekorativ.** Diese beiden Codes kennt `knownReason`
    /// nicht, sie bedeuten aber sehr wohl „kein Weg ins Netz". Fiele die Offline-Stufe weg,
    /// landete genau der Mobilfunk-Fall im neutralen Rückfallsatz.
    @Test("Mobilfunk-Regeln fallen auf die Offline-Stufe durch")
    func mobilfunkRegelnFallenDurch() throws {
        for code in [URLError.Code.dataNotAllowed, .internationalRoamingOff] {
            #expect(
                UserFacingErrorText.knownReason(domain: NSURLErrorDomain, code: code.rawValue) == nil,
                "\(code) steht inzwischen in der feinen Liste — dieser Test prüft die Stufe dann nicht mehr."
            )
            let grob = try #require(UserFacingErrorText.offlineReason(for: code))
            #expect(UserFacingErrorText.detailedNetworkReason(for: code) == grob)
        }
    }

    /// Was die feine Liste kennt, wird jetzt genau benannt, statt in den Rückfallsatz zu laufen.
    @Test("Bekannte Netzcodes bekommen ihren eigenen Satz")
    func bekannteNetzcodesBekommenIhrenSatz() throws {
        for code in [URLError.Code.timedOut, .cannotFindHost, .cannotConnectToHost] {
            let erwartet = try #require(
                UserFacingErrorText.knownReason(domain: NSURLErrorDomain, code: code.rawValue),
                "\(code) fehlt in der feinen Liste."
            )
            #expect(UserFacingErrorText.detailedNetworkReason(for: code) == erwartet)
        }
    }

    /// `nil` heißt „gar kein `URLError`" — dafür gibt es bewusst keine Behauptung über die Ursache,
    /// genau wie bei `offlineReason`. Unbekannte Codes bleiben beim Satz des Aufrufers (ADR 0002:
    /// nie Fremdtext raten).
    @Test("Ohne bekannten Code bleibt es beim Aufrufer-Satz")
    func ohneBekanntenCodeKeinSatz() {
        #expect(UserFacingErrorText.detailedNetworkReason(for: nil) == nil)
        #expect(UserFacingErrorText.detailedNetworkReason(for: .badServerResponse) == nil)
    }
}
