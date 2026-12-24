import Foundation
import Testing
@testable import NodePulse

@MainActor
struct LanguageControllerTests {
    private func withController(
        system: [String], current: String, stored: [String]? = nil,
        _ body: (LanguageController, UserDefaults) -> Void
    ) throws {
        let domain = "NodePulseTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        if let stored { defaults.set(stored, forKey: "AppleLanguages") }
        body(
            LanguageController(defaults: defaults, domain: domain, current: current, systemLanguages: { system }),
            defaults
        )
    }

    @Test func followsTheSystemUntilALanguageIsSelected() throws {
        try withController(system: ["zh-Hant-TW", "en-US"], current: "zh-Hant") { language, _ in
            #expect(language.selected == nil)
            #expect(!language.needsRestart)

            language.select("en")
            #expect(language.selected == "en")
            #expect(language.needsRestart)

            // Same language as the system's, so nothing on screen would change.
            language.select("zh-Hant")
            #expect(!language.needsRestart)

            language.select(nil)
            #expect(language.selected == nil)
            #expect(!language.needsRestart)
        }
    }

    @Test func returningToTheSystemLanguageNeedsARestart() throws {
        try withController(system: ["fr-FR"], current: "zh-Hans", stored: ["zh-Hans"]) { language, _ in
            #expect(!language.needsRestart)
            language.select(nil)
            #expect(language.needsRestart)
        }
    }

    @Test func picksUpChangesFromSystemSettings() throws {
        try withController(system: ["en-US"], current: "en") { language, defaults in
            defaults.set(["zh-Hant-TW", "en-US"], forKey: "AppleLanguages")
            language.sync()
            #expect(language.selected == "zh-Hant")
            #expect(language.needsRestart)
        }
    }

    @Test func isUnavailableOutsideAnApp() throws {
        let defaults = try #require(UserDefaults(suiteName: "NodePulseTests.unused"))
        let language = LanguageController(defaults: defaults, domain: nil, current: nil, systemLanguages: { ["en"] })
        language.select("en")
        #expect(!language.isAvailable && language.selected == nil && !language.needsRestart)
    }

    @Test func languagesAreShownInTheirOwnName() {
        #expect(LanguageController.supported.map(LanguageController.name) == ["English", "简体中文", "繁體中文"])
    }
}
