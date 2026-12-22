import Foundation

/// Woher die Client-Kennung ihre Bestandteile nimmt — **die eine Stelle im App-Target.**
///
/// Das Bundle kennt nur dieses Target; der Inhalt der Kennung entsteht dagegen im Paket
/// (`DownloadClientIdentity`), wo er geprüft werden kann. Hier steht ausschließlich das Ablesen.
///
/// **Warum es diese Datei gibt:** Zwei Stellen brauchen dieselben Angaben — die
/// Hintergrund-Sitzungen und die Vorauflösung des Heilwegs (B-676). Liefen sie auseinander, fragte
/// die Vorauflösung etwas anderes als der Transfer danach, und ihre Auskunft wäre wertlos: Der
/// Anbieter antwortet ohne passende Kennung mit HTTP 401 (B-654).
enum AppClientIdentity {
    static var name: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? ""
    }

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }
}
