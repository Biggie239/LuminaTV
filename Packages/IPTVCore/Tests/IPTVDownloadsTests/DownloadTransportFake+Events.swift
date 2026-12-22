import Foundation
import IPTVModels
@testable import IPTVSync
@testable import IPTVDownloads

struct DownloadFakeEventStreamState {
    let stream: AsyncStream<DownloadTransportEvent>
    let continuation: AsyncStream<DownloadTransportEvent>.Continuation
    var isFinished: Bool
    var onPrepared: (@Sendable () -> Void)?
}

final class DownloadFakeEventStreamBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: DownloadFakeEventStreamState

    init(_ value: DownloadFakeEventStreamState) { self.value = value }

    func withLock<Result>(
        _ body: (inout DownloadFakeEventStreamState) -> Result
    ) -> Result {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}

private struct DownloadFakeEventStreamRotation {
    let previous: AsyncStream<DownloadTransportEvent>.Continuation
    let shouldFinish: Bool
    let onPrepared: (@Sendable () -> Void)?
}

extension DownloadTransportFake {
    nonisolated var events: AsyncStream<DownloadTransportEvent> {
        eventStream.withLock { $0.stream }
    }

    nonisolated func emit(_ event: DownloadTransportEvent) {
        _ = eventStream.withLock { $0.continuation.yield(event) }
    }

    nonisolated func finish() {
        eventStream.withLock { state in
            state.isFinished = true
            state.continuation.finish()
        }
    }

    /// Die interne Abgleich-Grenze bewahrt ein bereits ausgesprochenes Test-Ende.
    nonisolated func prepareForNewPipeline() { replaceEventStream(preservingFinish: true) }

    /// Ein ausdrücklich neuer Testlauf hebt das Ende dagegen auf.
    nonisolated func rotateEventStream() { replaceEventStream(preservingFinish: false) }

    private nonisolated func replaceEventStream(preservingFinish: Bool) {
        let (stream, continuation) = AsyncStream<DownloadTransportEvent>.makeStream()
        let rotation = eventStream.withLock { state in
            let result = DownloadFakeEventStreamRotation(
                previous: state.continuation,
                shouldFinish: preservingFinish && state.isFinished,
                onPrepared: state.onPrepared
            )
            state = DownloadFakeEventStreamState(
                stream: stream, continuation: continuation,
                isFinished: result.shouldFinish, onPrepared: nil
            )
            return result
        }
        rotation.previous.finish()
        if rotation.shouldFinish { continuation.finish() }
        // Erst NACH dem Wechsel: So landet das Skript deterministisch im frischen Strom.
        rotation.onPrepared?()
    }

    func setOnPrepared(_ action: (@Sendable () -> Void)?) {
        eventStream.withLock { $0.onPrepared = action }
    }
}
