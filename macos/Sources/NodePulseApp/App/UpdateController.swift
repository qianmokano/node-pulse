import AppKit
import Combine
import Observation
import Sparkle

/// The Sparkle settings read from the app's Info.plist, checked before Sparkle is started so a
/// development build or a misconfigured bundle does not show Sparkle's configuration alert.
struct UpdateConfiguration: Equatable, Sendable {
    let feedURL: URL
    let publicKey: String

    init?(infoDictionary: [String: Any]?) {
        guard let feedString = infoDictionary?["SUFeedURL"] as? String,
              let feedURL = URL(string: feedString.trimmingCharacters(in: .whitespacesAndNewlines)),
              feedURL.scheme?.lowercased() == "https",
              let publicKey = (infoDictionary?["SUPublicEDKey"] as? String)?
                  .trimmingCharacters(in: .whitespacesAndNewlines),
              let keyData = Data(base64Encoded: publicKey),
              keyData.count == 32 else {
            return nil
        }
        self.feedURL = feedURL
        self.publicKey = publicKey
    }
}

/// Owns Sparkle's standard updater and exposes its settings to SwiftUI.
@MainActor
@Observable
public final class UpdateController {
    public let currentVersion: String
    public private(set) var canCheckForUpdates = false
    public private(set) var allowsAutomaticUpdates = false
    public private(set) var automaticallyChecksForUpdates = true
    public private(set) var automaticallyDownloadsUpdates = false
    public private(set) var unavailableMessage: String?

    private var updaterController: SPUStandardUpdaterController?
    private var cancellables: [AnyCancellable] = []

    public var isAvailable: Bool {
        updaterController != nil
    }

    public init(bundle: Bundle = .main) {
        self.currentVersion = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
            ?? String(localized: "未知版本")

        guard bundle.bundleIdentifier != nil, bundle.bundleURL.pathExtension == "app" else {
            unavailableMessage = String(localized: "仅打包后的 App 支持检查更新")
            return
        }
        guard UpdateConfiguration(infoDictionary: bundle.infoDictionary) != nil else {
            unavailableMessage = String(localized: "应用尚未配置 Sparkle 更新源或签名公钥")
            return
        }

        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        self.updaterController = controller
        sync(from: controller.updater)
        observe(controller.updater)
    }

    public func checkForUpdates() {
        guard let controller = updaterController else { return }
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }

    public func setAutomaticallyChecksForUpdates(_ enabled: Bool) {
        automaticallyChecksForUpdates = enabled
        updaterController?.updater.automaticallyChecksForUpdates = enabled
    }

    public func setAutomaticallyDownloadsUpdates(_ enabled: Bool) {
        automaticallyDownloadsUpdates = enabled
        updaterController?.updater.automaticallyDownloadsUpdates = enabled
    }

    private func sync(from updater: SPUUpdater) {
        canCheckForUpdates = updater.canCheckForUpdates
        allowsAutomaticUpdates = updater.allowsAutomaticUpdates
        automaticallyChecksForUpdates = updater.automaticallyChecksForUpdates
        automaticallyDownloadsUpdates = updater.automaticallyDownloadsUpdates
    }

    private func observe(_ updater: SPUUpdater) {
        updater.publisher(for: \.canCheckForUpdates)
            .sink { [weak self] value in
                Task { @MainActor [weak self] in self?.canCheckForUpdates = value }
            }
            .store(in: &cancellables)

        updater.publisher(for: \.allowsAutomaticUpdates)
            .sink { [weak self] value in
                Task { @MainActor [weak self] in self?.allowsAutomaticUpdates = value }
            }
            .store(in: &cancellables)

        updater.publisher(for: \.automaticallyChecksForUpdates)
            .sink { [weak self] value in
                Task { @MainActor [weak self] in self?.automaticallyChecksForUpdates = value }
            }
            .store(in: &cancellables)

        updater.publisher(for: \.automaticallyDownloadsUpdates)
            .sink { [weak self] value in
                Task { @MainActor [weak self] in self?.automaticallyDownloadsUpdates = value }
            }
            .store(in: &cancellables)
    }
}
