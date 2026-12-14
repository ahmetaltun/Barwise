import BarwiseKit
import Foundation
import Testing

@Test
func coreVersionIsNonEmpty() {
    let bridge = CoreBridge()
    #expect(bridge.version().isEmpty == false)
}

@Test
func coreHealthMatchesVersionAndArch() {
    let bridge = CoreBridge()
    let health = bridge.health()
    #expect(health.version == bridge.version())
    #expect(health.targetArch == "aarch64")
    #expect(health.status == "ok")
}

@Test
func echoCheckedTrimsWhitespace() throws {
    let bridge = CoreBridge()
    #expect(try bridge.echoChecked(message: "  hello  ") == "hello")
}

@Test
func echoCheckedRejectsEmptyInput() throws {
    let bridge = CoreBridge()
    do {
        _ = try bridge.echoChecked(message: "   ")
        Issue.record("Expected CoreBridgeError.invalidInput for empty input")
    } catch let error as CoreBridgeError {
        guard case .invalidInput = error else {
            Issue.record("Expected invalidInput, got \(error)")
            return
        }
    }
}
