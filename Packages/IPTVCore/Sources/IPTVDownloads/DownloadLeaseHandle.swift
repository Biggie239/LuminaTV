import Foundation
import os
import IPTVModels

/// Ein erworbener Wiedergabe-Lease — **als Besitz, nicht als Merkzettel** (B-624, PR 4).
///
/// Der Lease des Coordinators ist gezählt: Zwei Halter desselben Titels bedeuten zwei Erwerbe und
/// müssen zwei Freigaben ergeben. Wer sich stattdessen nur eine Kennung merkt, kann nicht
/// unterscheiden, welchen der Erwerbe er gerade zurückgibt — und genau daran ist die erste Fassung
/// gescheitert: Ein abgebrochener Ladeversuch gab die Kennung frei, die inzwischen dem **neuen**
/// Versuch gehörte, und die Datei wurde löschbar, während sie spielte.
///
/// **Freigabe oder Besitzübergabe sind genau einmal wirksam.** Ein Handle, das zweimal
/// zurückgegeben wird, senkte den Zähler unter den tatsächlichen Stand und öffnete dieselbe Lücke
/// von der anderen Seite. Eine Übergabe verbraucht deshalb den bisherigen Besitzer atomar und
/// erzeugt keinen zweiten Coordinator-Lease.
///
/// **Derselbe Besitz trägt auch die Wiedergabe-Sperre einer Quelle** (B-859 PR 2): Ein Player hält
/// entweder eine lokale Datei (Lease) oder eine Netz-Wiedergabe (Sperre), nie beides. Beide haben
/// dieselben Zusagen — genau einmal freigeben, einmal übergeben (Bild-in-Bild) —, also teilen sie
/// sich den Typ und damit jeden Übergabeweg, statt ihn zu verdoppeln. `holdSourceID` unterscheidet
/// sie; bei einer Sperre steht die Quelle auch in `downloadID`.
///
/// Bewusst hier im Paket und nicht im App-Target: Nur hier ist sie prüfbar.
public final class DownloadLeaseHandle: Sendable {
    public let downloadID: UUID
    /// Gesetzt, wenn dieser Besitz eine Wiedergabe-Sperre der Quelle ist, kein Datei-Lease.
    public let holdSourceID: UUID?
    private let releaseAction: @Sendable () async -> Void
    private let hasBeenConsumed = OSAllocatedUnfairLock(initialState: false)

    public init(downloadID: UUID, release: @escaping @Sendable () async -> Void) {
        self.downloadID = downloadID
        self.holdSourceID = nil
        self.releaseAction = release
    }

    /// Eine Wiedergabe-Sperre der Quelle (`DownloadCoordinator.beginPlaybackHold`).
    public init(playbackHoldSourceID sourceID: UUID, release: @escaping @Sendable () async -> Void) {
        self.downloadID = sourceID
        self.holdSourceID = sourceID
        self.releaseAction = release
    }

    private init(
        downloadID: UUID, holdSourceID: UUID?, release: @escaping @Sendable () async -> Void
    ) {
        self.downloadID = downloadID
        self.holdSourceID = holdSourceID
        self.releaseAction = release
    }

    /// Überträgt denselben Coordinator-Lease auf einen neuen Besitzer.
    ///
    /// Nur ein noch aktiver Handle kann übertragen werden. Gewinnt gleichzeitig eine Freigabe,
    /// liefert diese Methode `nil`; gewinnt die Übergabe, werden Freigabe und weitere Übergaben
    /// am alten Handle wirkungslos. Der Coordinator-Zähler bleibt bei beiden Wegen unverändert,
    /// bis der jeweils letzte Besitzer `release()` aufruft.
    public func transfer() -> DownloadLeaseHandle? {
        let didTransfer = hasBeenConsumed.withLock { consumed -> Bool in
            guard !consumed else { return false }
            consumed = true
            return true
        }
        guard didTransfer else { return nil }
        return DownloadLeaseHandle(
            downloadID: downloadID, holdSourceID: holdSourceID, release: releaseAction
        )
    }

    /// Gibt den Lease zurück. Jeder weitere Aufruf tut nichts.
    public func release() async {
        let shouldRelease = hasBeenConsumed.withLock { consumed -> Bool in
            guard !consumed else { return false }
            consumed = true
            return true
        }
        guard shouldRelease else { return }
        await releaseAction()
    }
}
