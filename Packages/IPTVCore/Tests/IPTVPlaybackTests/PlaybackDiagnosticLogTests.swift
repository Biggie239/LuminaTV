import Testing
@testable import IPTVPlayback

@Suite struct PlaybackDiagnosticLogTests {
    // MARK: - Schalter

    @Test func theLogIsOffUnlessANamedLevelIsRequested() {
        #expect(PlaybackDiagnosticLog.level(environment: [:]) == nil)
        for unbekannt in ["", "1", "true", "yes", "verbose", "warnung"] {
            #expect(PlaybackDiagnosticLog.level(environment: ["LUMINA_VLC_DIAGNOSE": unbekannt]) == nil)
        }
        // Eine andere Variable schaltet nichts ein.
        #expect(PlaybackDiagnosticLog.level(environment: ["OS_ACTIVITY_DT_MODE": "enable"]) == nil)
    }

    @Test func everyNamedLevelMapsToItsVLCValue() {
        let erwartet: [(String, PlaybackDiagnosticLog.Level)] = [
            ("error", .error), ("warning", .warning), ("info", .info), ("DEBUG", .debug)
        ]
        for (angabe, stufe) in erwartet {
            #expect(PlaybackDiagnosticLog.level(environment: ["LUMINA_VLC_DIAGNOSE": angabe]) == stufe)
        }
        // Die Rohwerte sind die von `VLCLogLevel` — die App reicht sie unverändert durch.
        #expect(PlaybackDiagnosticLog.Level.error.rawValue == 0)
        #expect(PlaybackDiagnosticLog.Level.debug.rawValue == 3)
    }

    // MARK: - Modulname

    @Test(arguments: ["main", "es_out", "mkv", "http", "avcodec", "videotoolbox", "h264", "a"])
    func sourceModuleNamesPassUnchanged(_ modul: String) {
        #expect(PlaybackDiagnosticLog.moduleLabel(modul) == modul)
    }

    /// Alles, was nicht wie ein Quellmodul aussieht, wird zum festen Platzhalter — die Ausgabe
    /// ist immer entweder die Eingabe aus dem engen Zeichensatz oder genau `-`.
    @Test(arguments: [
        "", "ALICE", "Main", "es-out", "a b", "a\tb", "a\nb", "anbieter.example", "http://x",
        "user:pass", "a/b", "a@b", "a=b", "a%2fb", "ströme", "мкv", "１２３", "mkv\u{0}", "mkv\u{200B}",
        "abcdefghijklmnopqrstuvwxyz0123456"
    ])
    func everythingElseBecomesThePlaceholder(_ fremd: String) {
        #expect(PlaybackDiagnosticLog.moduleLabel(fremd) == PlaybackDiagnosticLog.unknownModule)
    }

    @Test func aMissingModuleBecomesThePlaceholderAndTheLimitIsExact() {
        #expect(PlaybackDiagnosticLog.moduleLabel(nil) == PlaybackDiagnosticLog.unknownModule)
        let genau = String(repeating: "a", count: 32)
        #expect(PlaybackDiagnosticLog.moduleLabel(genau) == genau)
        #expect(PlaybackDiagnosticLog.moduleLabel(genau + "a") == PlaybackDiagnosticLog.unknownModule)
    }

    /// Die Eigenschaft hinter den Beispielen: Für jedes einzelne Byte ist die Ausgabe entweder
    /// dieses Byte aus dem erlaubten Zeichensatz oder der Platzhalter.
    @Test func everySingleByteIsEitherAllowedOrReplaced() {
        let erlaubt = Set("abcdefghijklmnopqrstuvwxyz0123456789_".utf8)
        for byte in UInt8.min...UInt8.max {
            guard let zeichen = String(bytes: [byte], encoding: .utf8) else { continue }
            let ergebnis = PlaybackDiagnosticLog.moduleLabel(zeichen)
            #expect(ergebnis == (erlaubt.contains(byte) ? zeichen : PlaybackDiagnosticLog.unknownModule))
        }
    }
}
