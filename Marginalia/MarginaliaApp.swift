import SwiftUI
import AppKit
import ServiceManagement

@main
struct MarginaliaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        MenuBarExtra("Marginalia", systemImage: "text.bubble") {
            Button("Ask About Selection  ⌃⌥A") {
                appDelegate.startSession()
            }
            Divider()
            SettingsLink {
                Text("Settings…")
            }
            .keyboardShortcut(",")
            Button("Check Accessibility Permission") {
                Permissions.checkAndExplain()
            }
            Divider()
            Button("Quit Marginalia") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        Settings {
            SettingsView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var hotKey: HotKey?
    private var controllers: [ChatWindowController] = []
    private var lastExternalApp: NSRunningApplication?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.trimIfLarge()
        let version = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        Log.write("Launched build \(version) from \(Bundle.main.bundlePath), pid \(ProcessInfo.processInfo.processIdentifier)")
        if let id = Bundle.main.bundleIdentifier {
            for other in NSRunningApplication.runningApplications(withBundleIdentifier: id)
            where other.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                Log.write("Closing older copy, pid \(other.processIdentifier)")
                if !other.terminate() { other.forceTerminate() }
            }
        }
        Log.write("Accessibility trusted: \(AXIsProcessTrusted())")
        Permissions.requestAccessibility(prompt: true)
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        ServicesRepair.runAtLaunch()
        MainActor.assumeIsolated {
            CloudFloat.onClick = { [weak self] in self?.startSession() }
            CloudFloat.restore()
        }
        LoginItem.applyDefaultOnce()
        if let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier != Bundle.main.bundleIdentifier {
            lastExternalApp = front
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
            self?.lastExternalApp = app
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            self.hotKey = HotKey(keyCode: HotKey.keyA, modifiers: HotKey.control | HotKey.option) { [weak self] in
                self?.startSession()
            }
            Log.write("Shortcut registered: \(self.hotKey?.isRegistered == true)")
            SelfTest.runIfRequested()
        }
    }

    @objc func askMarginalia(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let text = pboard.string(forType: .string)
        Log.write("Right-click menu used; \(text?.count ?? 0) characters")
        startSession(selectedText: text)
    }

    private func appBehindMarginalia() -> NSRunningApplication? {
        let me = ProcessInfo.processInfo.processIdentifier
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        for window in windows {
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t, pid != me,
                  let app = NSRunningApplication(processIdentifier: pid),
                  app.activationPolicy == .regular else { continue }
            return app
        }
        return nil
    }

    private static let readers: Set<String> = ["com.readdle.PDFExpert-Mac", "com.bilingify.readest", "com.apple.Preview", "net.sourceforge.skim-app.skim", "com.adobe.Acrobat.Pro"]

    private func topReaderApp() -> NSRunningApplication? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let windows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        for window in windows {
            guard (window[kCGWindowLayer as String] as? Int) == 0,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  let app = NSRunningApplication(processIdentifier: pid),
                  let id = app.bundleIdentifier, Self.readers.contains(id) else { continue }
            return app
        }
        return nil
    }

    func startSession(selectedText: String? = nil) {
        MainActor.assumeIsolated { CloudFloat.enable() }
        var source = NSWorkspace.shared.frontmostApplication
        if source == nil || source?.bundleIdentifier == Bundle.main.bundleIdentifier {
            source = lastExternalApp ?? appBehindMarginalia()
        }
        if selectedText != nil, !Self.readers.contains(source?.bundleIdentifier ?? ""), let reader = topReaderApp() {
            Log.write("Front app \(source?.bundleIdentifier ?? "none") is not a PDF reader; using \(reader.bundleIdentifier ?? "") instead")
            source = reader
        }
        Log.write("\(selectedText == nil ? "Shortcut pressed" : "Started from right-click menu"); front app \(source?.bundleIdentifier ?? "none")")
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard selectedText != nil || Permissions.requestAccessibility(prompt: false) else {
                Log.write("Stopped: Accessibility not granted")
                Permissions.checkAndExplain()
                return
            }
            let capture = await SelectionGrabber.capture(from: source, selectedText: selectedText)
            Log.write("Selection: \(capture?.text.count ?? 0) characters; window title “\(capture?.windowTitle ?? "")”; document from reader: \(capture?.documentURL?.path ?? "none"); page shown: \(capture?.pageHint.map { String($0 + 1) } ?? "unknown")")
            if let capture, capture.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, Self.readers.contains(capture.bundleID) {
                Log.write("Nothing selected in a PDF reader; opening facts for the document")
                guard let url = await DocumentResolver.resolve(capture) else {
                    Log.write("Stopped: no PDF chosen")
                    return
                }
                FactsWindows.show(url: url)
                return
            }
            guard let capture, !capture.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                Alerts.show(
                    title: "No text selected",
                    message: "Select a passage in your PDF reader, then press ⌃⌥A or right-click and choose Ask Marginalia. In a PDF reader, ⌃⌥A with nothing selected shows facts about the whole PDF."
                )
                return
            }
            guard let url = await DocumentResolver.resolve(capture) else {
                Log.write("Stopped: no PDF chosen")
                return
            }
            Log.write("Using file \(url.path)")
            let session = ChatSession(passage: capture.text, documentURL: url, sourceApp: capture.appName, windowKey: DocumentResolver.key(for: capture), pageHint: capture.pageHint)
            let controller = ChatWindowController(session: session)
            controller.onClose = { [weak controller] in
                self.controllers.removeAll { $0 === controller }
            }
            let stored = UserDefaults.standard.integer(forKey: SettingsKeys.maxWindows)
            let limit = min(max(stored == 0 ? 4 : stored, 1), 5)
            while controllers.count >= limit, let oldest = controllers.first {
                Log.write("Closing the oldest chat window to keep \(limit) open")
                controllers.removeFirst()
                oldest.close()
            }
            controllers.append(controller)
            controller.present(slot: controllers.count - 1)
        }
    }
}

enum LoginItem {
    private static let configuredKey = "loginItemConfigured.v2"
    private static let wantedKey = "loginItemWanted"
    private static let pathKey = "loginItemPath"

    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    private static var installed: Bool {
        Bundle.main.bundlePath.hasPrefix("/Applications/")
    }

    static func set(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: wantedKey)
        guard installed else {
            Log.write("Open at login saved as \(enabled); applied when run from Applications")
            return
        }
        do {
            if enabled {
                try? SMAppService.mainApp.unregister()
                try SMAppService.mainApp.register()
                UserDefaults.standard.set(Bundle.main.bundlePath, forKey: pathKey)
            } else {
                try SMAppService.mainApp.unregister()
                UserDefaults.standard.removeObject(forKey: pathKey)
            }
            Log.write("Open at login set to \(enabled) for \(Bundle.main.bundlePath)")
        } catch {
            Log.write("Open at login could not be changed: \(error.localizedDescription)")
        }
    }

    static func applyDefaultOnce() {
        guard installed else { return }
        if !UserDefaults.standard.bool(forKey: configuredKey) {
            UserDefaults.standard.set(true, forKey: configuredKey)
            UserDefaults.standard.set(true, forKey: wantedKey)
        }
        let wanted = UserDefaults.standard.bool(forKey: wantedKey)
        let registeredPath = UserDefaults.standard.string(forKey: pathKey)
        if wanted, registeredPath != Bundle.main.bundlePath || !isEnabled {
            set(true)
        }
    }
}

enum Permissions {
    @discardableResult
    static func requestAccessibility(prompt: Bool) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        return AXIsProcessTrustedWithOptions([key: prompt] as CFDictionary)
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @MainActor
    static func checkAndExplain() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        if AXIsProcessTrusted() {
            alert.messageText = "Marginalia has Accessibility access"
            alert.informativeText = "You are ready. Select a passage in your PDF reader and press ⌃⌥A."
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return
        }
        let appPath = Bundle.main.bundleURL.deletingLastPathComponent().path
        alert.messageText = "Marginalia needs Accessibility access"
        alert.informativeText = "Turn on Marginalia in the list that opens. If it is not listed, click +, press ⌘⇧G, paste the path below (it is already copied), and choose Marginalia.\n\n\(appPath)\n\nIf Marginalia is listed but already on, remove it with – and add it again: each rebuild in Xcode counts as a new app."
        alert.addButton(withTitle: "Open Accessibility Settings")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(Bundle.main.bundleURL.deletingLastPathComponent().path, forType: .string)
            openAccessibilitySettings()
        }
    }
}

enum Alerts {
    @MainActor
    static func show(title: String, message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }
}
