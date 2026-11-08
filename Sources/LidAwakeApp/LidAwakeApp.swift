import AppKit
import LidAwakeCore
import SwiftUI

@main
struct LidAwakeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    /// Off when another app (Clausium) hosts LidAwake's controls: the app keeps running without an icon.
    @AppStorage(MenuBarIcon.key) private var showIcon = true

    var body: some Scene {
        MenuBarExtra(isInserted: $showIcon) {
            PanelView()
                .environmentObject(AppModel.shared)
        } label: {
            MenuBarLabel(model: AppModel.shared)
        }
        .menuBarExtraStyle(.window)
    }
}

/// Menu bar icon: a laptop with a bolt while sleep is disabled, plus the time left when a timer runs.
struct MenuBarLabel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if model.status.sleepDisabled {
            HStack(spacing: 3) {
                Image(systemName: "laptopcomputer.trianglebadge.exclamationmark")
                if let left = model.remaining { Text(Duration.format(left)) }
            }
        } else {
            Image(systemName: "laptopcomputer")
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        MainActor.assumeIsolated {
            AppModel.shared.start()
            _ = PanelSnapshot.runIfRequested(model: AppModel.shared)
        }
    }

    /// `lidawake://apply` (widget tap while the app was closed) applies the pending request.
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            for url in urls where url.scheme == WidgetBridge.urlScheme {
                switch url.host {
                case "settings": SettingsWindow.open()
                case "menubar": MenuBarIcon.apply(url)  // lidawake://menubar?show=0|1
                case "set": RemoteSettings.apply(url)    // lidawake://set?batteryFloor=20 (from Clausium's settings)
                default: AppModel.shared.applyWidgetRequest()
                }
            }
        }
    }

    /// Opening the app again while its icon is hidden shows the settings (where the icon can come back).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated { if !MenuBarIcon.isShown { SettingsWindow.open() } }
        return true
    }

    /// Nothing enforces the timer or battery floor once the app quits, so offer to turn sleep back on.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let model = AppModel.shared
            model.refresh()
            guard model.status.sleepDisabled else { return .terminateNow }
            let alert = NSAlert()
            alert.messageText = "Turn sleep back on before quitting?"
            alert.informativeText = "LidAwake is keeping the Mac awake with the lid closed. After quitting, nothing will turn it off automatically."
            alert.addButton(withTitle: "Turn Off and Quit")
            alert.addButton(withTitle: "Keep Awake and Quit")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                model.turnOff()
                return .terminateNow
            case .alertSecondButtonReturn:
                return .terminateNow
            default:
                return .terminateCancel
            }
        }
    }
}

/// The settings window, managed in AppKit. SwiftUI's Settings scene (and SettingsLink) does not reliably open
/// or come to the front in a menu-bar-only app, so the window is created and fronted here.
@MainActor
enum SettingsWindow {
    private static var window: NSWindow?

    static func open() {
        let window = self.window ?? make()
        self.window = window
        // Close the menu bar panel so it does not sit on top of the settings window.
        NSApp.windows.filter { $0.className.contains("MenuBarExtra") && $0.isVisible }.forEach { $0.orderOut(nil) }
        NSApp.activate(ignoringOtherApps: true)
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    private static func make() -> NSWindow {
        let host = NSHostingController(rootView: SettingsView().environmentObject(AppModel.shared))
        let window = NSWindow(contentViewController: host)
        window.title = "LidAwake Settings"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.setContentSize(host.view.fittingSize)
        return window
    }
}


/// Whether LidAwake shows its menu bar icon. Hidden, it keeps running (timer, battery guard, agent mode)
/// and another app such as Clausium shows its controls; reopening the app shows the settings.
enum MenuBarIcon {
    static let key = "showMenuBarIcon"

    static var isShown: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    static func set(_ shown: Bool) { UserDefaults.standard.set(shown, forKey: key) }

    /// `lidawake://menubar?show=0|1`
    static func apply(_ url: URL) {
        let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "show" }?.value
        set(value != "0")
    }
}


/// Settings another app (Clausium) may change: `lidawake://set?batteryFloor=20`. Rules (agent mode,
/// auto-off) go through `lidawake rules`; this covers what only the app stores.
@MainActor
enum RemoteSettings {
    static func apply(_ url: URL) {
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            switch item.name {
            case "batteryFloor":
                if let n = item.value.flatMap(Int.init), (0...99).contains(n) { AppModel.shared.batteryFloor = n }
            default: break
            }
        }
    }
}
