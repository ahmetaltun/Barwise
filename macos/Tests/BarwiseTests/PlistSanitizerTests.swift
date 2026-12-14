import BarwiseKit
import Foundation
import Testing

private func binaryPlistData(_ object: Any) throws -> Data {
    try PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0)
}

private func jsonString(_ report: SanitizedPlistReport) throws -> String {
    String(decoding: try report.encodePrettyJSON(), as: UTF8.self)
}

@Test
func sanitizerRedactsUserPathsAndAnonymizesBundleIDs() throws {
    let nested: [String: Any] = [
        "com.example.vendorapp": [
            "bundle": [
                "bundleIdentifier": "com.example.vendorapp",
                "path": "/Users/alice/Applications/Vendor.app"
            ] as [String: Any],
            "isAllowed": true,
            "location": 1
        ] as [String: Any],
        "com.apple.controlcenter": [
            "isAllowed": true
        ] as [String: Any],
        "status:com.acme.widget::slot1": [
            "isAllowed": false
        ] as [String: Any]
    ]
    let topLevel: [String: Any] = [
        "trackedApplications": try binaryPlistData(nested),
        "someUserPath": "/Users/alice/Library/Foo",
        "count": 3
    ]

    let report = try PlistSanitizer.sanitize(data: try binaryPlistData(topLevel), target: .controlCenter)
    #expect(report.target == .controlCenter)

    let json = try jsonString(report)
    #expect(json.contains("com.thirdparty.app-01"))
    #expect(json.contains("com.thirdparty.app-02"))
    #expect(json.contains("status:com.thirdparty.app-02::slot1"))
    #expect(json.contains("com.example.vendorapp") == false)
    #expect(json.contains("com.acme.widget") == false)
    #expect(json.contains("/Users/<redacted>/"))
    #expect(json.contains("/Users/alice") == false)
    #expect(json.contains("alice") == false)
    #expect(json.contains("com.apple.controlcenter"))
    #expect(json.contains("isAllowed"))
    #expect(json.contains("trackedApplications"))

    guard case .dictionary(let top) = report.root,
        case .nestedPlist(let nestedValue) = top["trackedApplications"],
        case .dictionary(let nestedEntries) = nestedValue
    else {
        Issue.record("Expected trackedApplications to sanitize as a nested plist dictionary")
        return
    }
    #expect(nestedEntries["com.apple.controlcenter"] != nil)
    #expect(nestedEntries["com.thirdparty.app-01"] != nil)
    #expect(nestedEntries["status:com.thirdparty.app-02::slot1"] != nil)
}

@Test
func sanitizerHandlesMenuBarLayoutNestedPlist() throws {
    let positions: [String: Any] = [
        "status:com.apple.systemstatus::itemB": 7,
        "status:com.example.vendorapp::itemA": 42
    ]
    let topLevel: [String: Any] = [
        "TrailingItemPreferredPositions": try binaryPlistData(positions)
    ]

    let report = try PlistSanitizer.sanitize(data: try binaryPlistData(topLevel), target: .menuBarLayout)

    guard case .dictionary(let top) = report.root,
        case .nestedPlist(let nestedValue) = top["TrailingItemPreferredPositions"],
        case .dictionary(let entries) = nestedValue
    else {
        Issue.record("Expected TrailingItemPreferredPositions to sanitize as a nested plist dictionary")
        return
    }

    #expect(entries["status:com.apple.systemstatus::itemB"] == .int(7))
    #expect(entries["status:com.thirdparty.app-01::itemA"] == .int(42))
}

@Test
func sanitizerPreservesSchemaKeysAndSummarizesOpaqueData() throws {
    let topLevel: [String: Any] = [
        "blob": Data([0, 1, 2, 3]),
        "adhocBinary": "module:com.apple.controlcenter",
        "relative": "_0",
        "ratio": 0.5,
        "enabled": true
    ]

    let report = try PlistSanitizer.sanitize(data: try binaryPlistData(topLevel), target: .menuBarLayout)

    guard case .dictionary(let top) = report.root else {
        Issue.record("Expected dictionary root")
        return
    }
    #expect(top["blob"] == .dataSummary(byteCount: 4))
    #expect(top["adhocBinary"] == .string("module:com.apple.controlcenter"))
    #expect(top["relative"] == .string("_0"))
    #expect(top["ratio"] == .double(0.5))
    #expect(top["enabled"] == .bool(true))
}

@Test
func sanitizerPrettyJSONIsSortedAndDeterministic() throws {
    let topLevel: [String: Any] = ["b": 1, "a": "/Users/bob/x"]
    let data = try binaryPlistData(topLevel)
    let first = try PlistSanitizer.sanitize(data: data, target: .controlCenter)
    let second = try PlistSanitizer.sanitize(data: data, target: .controlCenter)
    #expect(first == second)
    #expect(try first.encodePrettyJSON() == second.encodePrettyJSON())
    let json = try jsonString(first)
    #expect(json.contains("/Users/<redacted>/x"))
}
