import Foundation
@testable import NodePulse
import Testing

@MainActor
@Suite("Update Controller")
struct UpdateControllerTests {
    private let validKey = Data(repeating: 0x42, count: 32).base64EncodedString()

    @Test("Accepts an HTTPS feed with a valid EdDSA public key")
    func validConfiguration() {
        let configuration = UpdateConfiguration(infoDictionary: [
            "SUFeedURL": " https://example.com/appcast.xml ",
            "SUPublicEDKey": " \(validKey) ",
        ])
        #expect(configuration?.feedURL.absoluteString == "https://example.com/appcast.xml")
        #expect(configuration?.publicKey == validKey)
    }

    @Test("Rejects missing, insecure or placeholder update settings")
    func invalidConfiguration() {
        let feed = "https://example.com/appcast.xml"
        #expect(UpdateConfiguration(infoDictionary: nil) == nil)
        #expect(UpdateConfiguration(infoDictionary: ["SUPublicEDKey": validKey]) == nil)
        #expect(UpdateConfiguration(infoDictionary: ["SUFeedURL": feed]) == nil)
        #expect(UpdateConfiguration(infoDictionary: ["SUFeedURL": "http://example.com/appcast.xml", "SUPublicEDKey": validKey]) == nil)
        #expect(
            UpdateConfiguration(infoDictionary: [
                "SUFeedURL": feed,
                "SUPublicEDKey": "REPLACE_WITH_SPARKLE_PUBLIC_ED_KEY",
            ]) == nil
        )
        #expect(
            UpdateConfiguration(infoDictionary: [
                "SUFeedURL": feed,
                "SUPublicEDKey": Data(repeating: 1, count: 16).base64EncodedString(),
            ]) == nil
        )
        #expect(UpdateConfiguration(infoDictionary: ["SUFeedURL": feed, "SUPublicEDKey": "not base64!"]) == nil)
    }

    @Test("A configured app bundle still waits for a real Sparkle key")
    func placeholderKeyInBundle() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("NodePulse-\(UUID().uuidString).app")
        let contents = root.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.example.nodepulse.test",
            "CFBundleShortVersionString": "9.8.7",
            "SUFeedURL": "https://example.com/appcast.xml",
            "SUPublicEDKey": "REPLACE_WITH_SPARKLE_PUBLIC_ED_KEY",
        ]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        let bundle = try #require(Bundle(path: root.path))

        let controller = UpdateController(bundle: bundle)

        #expect(controller.currentVersion == "9.8.7")
        #expect(!controller.isAvailable)
        #expect(controller.unavailableMessage != nil)
    }
}
