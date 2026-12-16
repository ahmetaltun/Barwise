import BarwiseKit
import Foundation
import Testing

@Test
func coreVersionMatchesAppInfoPlist() throws {
    let bridge = CoreBridge()
    let infoPlistURL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // BarwiseTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // macos
        .appendingPathComponent("Resources/Info.plist")
    let plistData = try Data(contentsOf: infoPlistURL)
    let plist = try #require(
        try PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
    )
    let expectedVersion = try #require(plist["CFBundleShortVersionString"] as? String)
    #expect(!expectedVersion.isEmpty)
    #expect(bridge.version() == expectedVersion)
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
