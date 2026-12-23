import AppKit
import SwiftUI
import UserNotifications

@main
struct NodePulseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private var appState: AppState { appDelegate.appState }

    var body: some Scene {
        MenuBarExtra {
            PopoverRootView(appState: appState)
                .onAppear {
                    appState.setPopoverVisible(true)
                }
                .onDisappear {
                    appState.setPopoverVisible(false)
                }
        } label: {
            MenuBarLabelView(appState: appState)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView(appState: appState)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Owned here so that quitting stops the tunnels even if the panel was never opened.
    let appState = AppState()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState.shutdownAndWait()
    }
}
