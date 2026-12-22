import Foundation
import IPTVModels

/// Physische Grenze des einmaligen B-699-Resets. Die feste Namensliste verhindert, dass ein
/// breiter rekursiver Löschbefehl Katalog- oder andere lokale Anwendungsdaten erfasst.
public struct DownloadArtifactReset: Sendable {
    private let root: URL
    private let directoryNames = ["Staging", "Files", "Artwork"]

    public init(root: URL) {
        self.root = root
    }

    public func removeAll() throws {
        let fileManager = FileManager.default
        for name in directoryNames {
            let directory = root.appending(path: name, directoryHint: .isDirectory)
            guard fileManager.fileExists(atPath: directory.path(percentEncoded: false)) else {
                continue
            }
            try fileManager.removeItem(at: directory)
        }
    }
}
