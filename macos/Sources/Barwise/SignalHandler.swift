import Darwin
import Foundation
import os

/// Captures `SIGTERM` and `SIGINT` so normal external termination restores all
/// Barwise-hidden menu bar switches cleanly before exiting (`P1-12`).
@MainActor
final class TerminationSignalHandler {
    private let logger = Logger(subsystem: "com.barwise.app", category: "signals")
    private var sources: [DispatchSourceSignal] = []

    func install(onTerminate: @escaping @MainActor () -> Void) {
        uninstall()

        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { [weak self] in
                self?.logger.info("Received POSIX signal \(sig, privacy: .public); restoring menu bar switches before exit")
                onTerminate()
                exit(0)
            }
            source.resume()
            sources.append(source)
        }
    }

    func uninstall() {
        for source in sources {
            source.cancel()
        }
        sources.removeAll()
    }
}
