import AppKit
import SwiftUI
import UserNotifications

@main
struct NodePulseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var appState = AppState()

    var body: some Scene {
        MenuBarExtra {
            PopoverRootView(appState: appState)
                .onAppear {
                    appDelegate.appState = appState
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
    weak var appState: AppState?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if Bundle.main.bundleIdentifier != nil {
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        guard let state = appState else { return }
        let sem = DispatchSemaphore(value: 0)
        Task {
            await state.shutdown()
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + 1.5)
    }
}
