import BarwiseCoreBindings
import Foundation

/// Swift-side snapshot of the Rust core health report.
public struct CoreHealthSnapshot: Equatable, Hashable, Sendable {
    public var version: String
    public var targetArch: String
    public var status: String

    public init(version: String, targetArch: String, status: String) {
        self.version = version
        self.targetArch = targetArch
        self.status = status
    }

    public var summaryText: String {
        "v\(version) (\(targetArch)) — \(status)"
    }
}

/// Errors surfaced by `CoreBridge`, mapped from the UniFFI `BarwiseError`.
public enum CoreBridgeError: Error, LocalizedError, Equatable, Sendable {
    case invalidInput(String)
    case internalError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidInput(let message):
            return "Invalid input: \(message)"
        case .internalError(let message):
            return "Internal core error: \(message)"
        }
    }
}

/// Thin, `Sendable` wrapper around the generated UniFFI bindings.
public struct CoreBridge: Sendable {
    public init() {}

    public func version() -> String {
        BarwiseCoreBindings.coreVersion()
    }

    public func coreVersion() -> String {
        version()
    }

    public func health() -> CoreHealthSnapshot {
        let health = BarwiseCoreBindings.coreHealth()
        return CoreHealthSnapshot(
            version: health.version,
            targetArch: health.targetArch,
            status: health.status
        )
    }

    public func coreHealth() -> CoreHealthSnapshot {
        health()
    }

    /// Trims and returns `message` via the Rust core, rejecting empty input.
    public func echoChecked(message: String) throws -> String {
        do {
            return try BarwiseCoreBindings.echoChecked(message: message)
        } catch let error as BarwiseError {
            switch error {
            case .InvalidInput(let message):
                throw CoreBridgeError.invalidInput(message)
            case .Internal(let message):
                throw CoreBridgeError.internalError(message)
            }
        } catch {
            throw CoreBridgeError.internalError(error.localizedDescription)
        }
    }
}
