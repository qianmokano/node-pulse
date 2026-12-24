import AppKit
import Foundation
import Observation

/// The app's display language. It is stored where macOS keeps its own per-app language setting, so this
/// and System Settings always agree. macOS reads it only at launch, so a change needs a restart.
@MainActor
@Observable
public final class LanguageController {
    /// The languages the app is translated into.
    public static let supported = ["en", "zh-Hans", "zh-Hant"]
    private static let key = "AppleLanguages"

    /// One of `supported`, or nil to follow the system.
    public private(set) var selected: String?
    /// Whether the app still shows another language than the one that would be used after a restart.
    public private(set) var needsRestart = false
    /// False outside an app bundle, which has no translations.
    public let isAvailable: Bool

    private let defaults: UserDefaults
    private let domain: String
    private let current: String?
    private let systemLanguages: () -> [String]

    public convenience init(bundle: Bundle = .main) {
        let isApp = bundle.bundleURL.pathExtension == "app"
        self.init(
            defaults: .standard,
            domain: isApp ? bundle.bundleIdentifier : nil,
            current: bundle.preferredLocalizations.first,
            systemLanguages: {
                let global = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)
                return global?[Self.key] as? [String] ?? []
            }
        )
    }

    init(defaults: UserDefaults, domain: String?, current: String?, systemLanguages: @escaping () -> [String]) {
        self.defaults = defaults
        self.domain = domain ?? ""
        self.isAvailable = domain != nil
        self.current = current
        self.systemLanguages = systemLanguages
        sync()
    }

    /// The language's own name, so that it can be found whatever the app currently shows.
    public static func name(of language: String) -> String {
        Locale(identifier: language).localizedString(forIdentifier: language) ?? language
    }

    public func select(_ language: String?) {
        guard isAvailable else { return }
        if let language {
            defaults.set([language], forKey: Self.key)
        } else {
            defaults.removeObject(forKey: Self.key)
        }
        sync()
    }

    /// Call when settings become visible, since the user can change this in System Settings.
    public func sync() {
        guard isAvailable else { return }
        // Reading the key normally would fall back to the system's languages.
        let own = defaults.persistentDomain(forName: domain)?[Self.key] as? [String] ?? []
        let newSelection = own.isEmpty ? nil : Self.bestMatch(for: own)
        if selected != newSelection { selected = newSelection }
        let restart = (newSelection ?? Self.bestMatch(for: systemLanguages())) != current
        if needsRestart != restart { needsRestart = restart }
    }

    private static func bestMatch(for preferences: [String]) -> String? {
        Bundle.preferredLocalizations(from: supported, forPreferences: preferences).first
    }

    /// Quits, and opens the app again once this process has ended and stopped its tunnels.
    public func restart() {
        guard isAvailable else { return }
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        // Gives up after 15 seconds, or a refused quit would reopen the app much later.
        process.arguments = [
            "-c",
            "for _ in $(seq 150); do kill -0 \"$1\" 2>/dev/null || exec /usr/bin/open \"$2\"; sleep 0.1; done",
            "sh", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath
        ]
        do {
            try process.run()
        } catch {
            return
        }
        NSApp.terminate(nil)
    }
}
