import Foundation
import Testing
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

@Suite struct DownloadCancellationPermitTests {

    @Test func anInvalidPermitDoesNotRunTheWork() {
        let permit = DownloadCancellationPermit()
        permit.invalidate()
        var ran = false
        #expect(permit.cancelIfValid { ran = true } == false)
        #expect(ran == false)
    }

    @Test func aValidPermitRunsTheWorkOnce() {
        let permit = DownloadCancellationPermit()
        var ran = 0
        #expect(permit.cancelIfValid { ran += 1 } == true)
        #expect(permit.cancelIfValid { ran += 1 } == false)
        #expect(ran == 1)
    }

    @Test func invalidateWaitsUntilCancelIfValidFinishesTheWork() {
        // Zwischen dem Lesen der Gültigkeit und dem Abbruch darf niemand
        // dazwischenfunken. `invalidate` wartet, bis die Arbeit unter dem Schloss fertig ist.
        let permit = DownloadCancellationPermit()
        let bodyEntered = DispatchSemaphore(value: 0)
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            _ = permit.cancelIfValid {
                bodyEntered.signal()
                Thread.sleep(forTimeInterval: 0.05)
            }
            group.leave()
        }
        bodyEntered.wait()
        let started = ContinuousClock.now
        permit.invalidate()
        let elapsed = ContinuousClock.now - started
        group.wait()
        #expect(elapsed >= .milliseconds(40))
    }
}
