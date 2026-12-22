// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "IPTVCore",
    platforms: [
        .iOS(.v26),
        .tvOS(.v26),
    ],
    products: [
        .library(name: "IPTVModels", targets: ["IPTVModels"]),
        .library(name: "IPTVParsing", targets: ["IPTVParsing"]),
        .library(name: "IPTVProviders", targets: ["IPTVProviders"]),
        .library(name: "IPTVPlayback", targets: ["IPTVPlayback"]),
        .library(name: "IPTVSync", targets: ["IPTVSync"]),
        .library(name: "IPTVDownloads", targets: ["IPTVDownloads"]),
        .library(name: "IPTVEPG", targets: ["IPTVEPG"]),
        .library(name: "IPTVMetadata", targets: ["IPTVMetadata"]),
        .library(name: "IPTVDesignSystem", targets: ["IPTVDesignSystem"]),
        .library(name: "IPTVPresentation", targets: ["IPTVPresentation"]),
        .library(name: "IPTVPairing", targets: ["IPTVPairing"]),
        .library(name: "IPTVPresence", targets: ["IPTVPresence"]),
        .library(name: "IPTVPresenceCloud", targets: ["IPTVPresenceCloud"]),
        .library(name: "IPTVPresenceLocal", targets: ["IPTVPresenceLocal"]),
        .library(name: "IPTVKeyVending", targets: ["IPTVKeyVending"]),
        .library(name: "IPTVTopShelf", targets: ["IPTVTopShelf"]),
        .library(name: "IPTVPlayerSession", targets: ["IPTVPlayerSession"]),
    ],
    dependencies: [],
    targets: [
        .target(
            name: "IPTVModels",
            path: "Sources/IPTVModels"
        ),
        .target(
            name: "IPTVParsing",
            dependencies: ["IPTVModels"],
            path: "Sources/IPTVParsing"
        ),
        .target(
            name: "IPTVProviders",
            dependencies: ["IPTVModels", "IPTVParsing"],
            path: "Sources/IPTVProviders"
        ),
        .target(
            name: "IPTVPlayback",
            dependencies: ["IPTVModels"],
            path: "Sources/IPTVPlayback"
        ),
        .target(
            name: "IPTVSync",
            dependencies: ["IPTVModels", "IPTVProviders", "IPTVParsing", "IPTVEPG"],
            path: "Sources/IPTVSync"
        ),
        .target(
            name: "IPTVEPG",
            dependencies: ["IPTVModels", "IPTVParsing"],
            path: "Sources/IPTVEPG"
        ),
        // Download-Subsystem (B-771): Warteschlange, Transport-Vertrag, Registry, Dateiablage,
        // Migration und Diagnostik der Offline-Downloads. Eigenes Modul, weil der Kern nur den
        // Wert-Typ `DownloadSnapshot` (in IPTVModels) und `MediaContainerExtension` teilt —
        // die Kopplung ist schmal und soll es bleiben. Hängt an IPTVSync für Quellen,
        // Zugangsdaten, Stream-Auflösung und Tore; nie umgekehrt.
        .target(
            name: "IPTVDownloads",
            dependencies: ["IPTVModels", "IPTVSync"],
            path: "Sources/IPTVDownloads"
        ),
        .target(
            name: "IPTVMetadata",
            dependencies: ["IPTVModels", "IPTVProviders", "IPTVSync"],
            path: "Sources/IPTVMetadata"
        ),
        .target(
            name: "IPTVDesignSystem",
            dependencies: ["IPTVModels"],
            path: "Sources/IPTVDesignSystem"
        ),
        // **Praesentationsregeln, die Programmdaten kennen duerfen** (B-787).
        // Eigenes Modul, weil weder `IPTVEPG` noch `IPTVDesignSystem` der richtige
        // Ort ist: Der EPG-Kern soll keine Anzeigehierarchie einer App-Zeile kennen, und das
        // Design-System ist laut Architecture.md auf DesignTokens/ScreenState/Atome ohne
        // Abhaengigkeiten begrenzt — eine Kante dorthin haette jedes Design-Atom transitiv
        // vom EPG abhaengig gemacht. Dieses Modul darf die Kante haben, weil genau das seine
        // Aufgabe ist.
        .target(
            name: "IPTVPresentation",
            dependencies: ["IPTVModels", "IPTVEPG"],
            path: "Sources/IPTVPresentation"
        ),
        .target(
            name: "IPTVPairing",
            path: "Sources/IPTVPairing"
        ),
        // Geräteabgleich (B-860): reine Logik für Präsenz, Vorfahrt, Versiegelung und Schlüsselregeln.
        // Bewusst ohne CloudKit und Netzwerk und ohne Abhängigkeit zu anderen Modulen.
        .target(
            name: "IPTVPresence",
            path: "Sources/IPTVPresence"
        ),
        // Geräteabgleich über iCloud (B-860, ADR 0008): CloudKit-Port, Schlüsselabgleich, Schreibtakt und
        // Abruf der Präsenz. Eigenes Ziel, damit die Ausnahme „direkter CloudKit-Zugriff nur in der Zone
        // `Presence`“ per Import-Prüfung nachweisbar bleibt und `IPTVPresence` rein und CloudKit-frei.
        .target(
            name: "IPTVPresenceCloud",
            dependencies: ["IPTVPresence", "IPTVSync", "IPTVModels"],
            path: "Sources/IPTVPresenceCloud"
        ),
        // Präsenz-Link im lokalen Netz (B-860 PR 3b, ADR 0008): Handschlag, versiegelte Rahmen, Deckel und
        // Fristen hinter einem Transport-Port. Bewusst nur von `IPTVPresence` abhängig — weder CloudKit
        // (bleibt in `IPTVPresenceCloud`) noch `IPTVPairing` (eigenes Framing, 64 KiB statt 1 MiB). Der echte
        // Netz-Transport (`Network`-Framework) kommt als Adapter in der App.
        .target(
            name: "IPTVPresenceLocal",
            dependencies: ["IPTVPresence"],
            path: "Sources/IPTVPresenceLocal"
        ),
        // Holt den zentral ausgelieferten TMDB-Schlüssel ab. Bewusst ein eigenes
        // Modul und nicht Teil von IPTVMetadata: Sonst zoege das Metadaten-Modul
        // Apples DeviceCheck mit, obwohl es damit inhaltlich nichts zu tun hat —
        // und seine Tests liefen gegen echte Geraete-APIs.
        .target(
            name: "IPTVKeyVending",
            dependencies: ["IPTVMetadata", "IPTVSync"],
            path: "Sources/IPTVKeyVending"
        ),
        // Top-Shelf-Grundlagen (B-747): Deep-Link-Format und spaeter Buehnen-Datei.
        // Bewusst schmal und nur von IPTVModels abhaengig — die Erweiterung (PR 3)
        // soll ausschliesslich dieses Modul linken und darf weder SwiftData noch
        // Netzwerk- oder Provider-Code mitziehen.
        .target(
            name: "IPTVTopShelf",
            dependencies: ["IPTVModels"],
            path: "Sources/IPTVTopShelf"
        ),
        .target(
            name: "IPTVPlayerSession",
            dependencies: ["IPTVModels", "IPTVPlayback", "IPTVSync", "IPTVEPG", "IPTVDownloads"],
            path: "Sources/IPTVPlayerSession"
        ),
        .testTarget(
            name: "IPTVModelsTests",
            dependencies: ["IPTVModels"],
            path: "Tests/IPTVModelsTests"
        ),
        .testTarget(
            name: "IPTVParsingTests",
            dependencies: ["IPTVParsing"],
            path: "Tests/IPTVParsingTests"
        ),
        .testTarget(
            name: "IPTVProvidersTests",
            dependencies: ["IPTVProviders", "IPTVParsing"],
            path: "Tests/IPTVProvidersTests",
            resources: [.process("Fixtures")]
        ),
        .testTarget(
            name: "IPTVSyncTests",
            dependencies: ["IPTVSync", "IPTVModels", "IPTVProviders", "IPTVParsing", "IPTVEPG"],
            path: "Tests/IPTVSyncTests"
        ),
        .testTarget(
            name: "IPTVDownloadsTests",
            dependencies: ["IPTVDownloads", "IPTVSync", "IPTVModels", "IPTVProviders"],
            path: "Tests/IPTVDownloadsTests"
        ),
        .testTarget(
            name: "IPTVPlaybackTests",
            dependencies: ["IPTVPlayback", "IPTVModels"],
            path: "Tests/IPTVPlaybackTests"
        ),
        .testTarget(
            name: "IPTVEPGTests",
            dependencies: ["IPTVEPG"],
            path: "Tests/IPTVEPGTests"
        ),
        .testTarget(
            name: "IPTVMetadataTests",
            dependencies: ["IPTVMetadata", "IPTVModels", "IPTVProviders", "IPTVSync"],
            path: "Tests/IPTVMetadataTests",
            resources: [.process("Fixtures")]
        ),
        .testTarget(
            name: "IPTVDesignSystemTests",
            dependencies: ["IPTVDesignSystem", "IPTVModels"],
            path: "Tests/IPTVDesignSystemTests"
        ),
        .testTarget(
            name: "IPTVPresentationTests",
            dependencies: ["IPTVPresentation", "IPTVEPG"],
            path: "Tests/IPTVPresentationTests"
        ),
        .testTarget(
            name: "IPTVKeyVendingTests",
            dependencies: ["IPTVKeyVending"],
            path: "Tests/IPTVKeyVendingTests"
        ),
        .testTarget(
            name: "IPTVTopShelfTests",
            dependencies: ["IPTVTopShelf", "IPTVModels"],
            path: "Tests/IPTVTopShelfTests"
        ),
        .testTarget(
            name: "IPTVPairingTests",
            dependencies: ["IPTVPairing"],
            path: "Tests/IPTVPairingTests"
        ),
        .testTarget(
            name: "IPTVPresenceTests",
            dependencies: ["IPTVPresence"],
            path: "Tests/IPTVPresenceTests"
        ),
        .testTarget(
            name: "IPTVPresenceCloudTests",
            dependencies: ["IPTVPresenceCloud", "IPTVPresence", "IPTVSync", "IPTVModels"],
            path: "Tests/IPTVPresenceCloudTests"
        ),
        .testTarget(
            name: "IPTVPresenceLocalTests",
            dependencies: ["IPTVPresenceLocal", "IPTVPresence"],
            path: "Tests/IPTVPresenceLocalTests"
        ),
        .testTarget(
            name: "IPTVPlayerSessionTests",
            dependencies: ["IPTVPlayerSession", "IPTVModels", "IPTVPlayback", "IPTVSync", "IPTVEPG", "IPTVDownloads"],
            path: "Tests/IPTVPlayerSessionTests"
        ),
    ]
)
