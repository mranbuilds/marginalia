import AppKit
import ApplicationServices

@MainActor
enum ReaderJump {
    private static let preferred = ["com.readdle.PDFExpert-Mac", "net.sourceforge.skim-app.skim", "com.apple.Preview", "com.adobe.Acrobat.Pro", "com.bilingify.readest"]

    private static func readerApp() -> NSRunningApplication? {
        let running = NSWorkspace.shared.runningApplications
        for id in preferred {
            if let app = running.first(where: { $0.bundleIdentifier == id }) { return app }
        }
        return nil
    }

    static func go(to page: Int, in url: URL) {
        guard let app = readerApp(), let appURL = app.bundleURL else {
            NSWorkspace.shared.open(url)
            Log.write("Jump to page \(page): no PDF reader running, opened the file instead")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: configuration) { _, _ in
            Task { @MainActor in
                await perform(page: page, app: app)
            }
        }
    }

    private static func perform(page: Int, app: NSRunningApplication) async {
        let pid = app.processIdentifier
        let axApp = AXUIElementCreateApplication(pid)
        var steps: [String] = []
        var front = false
        for attempt in 0..<30 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
                front = true
                break
            }
            if attempt % 5 == 0 { app.activate(options: [.activateAllWindows]) }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        steps.append(front ? "reader in front" : "reader did not come to the front")
        try? await Task.sleep(nanoseconds: 250_000_000)
        if let page = documentArea(in: axApp) {
            let focus = AXUIElementSetAttributeValue(page, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            steps.append("page area focused (\(focus.rawValue))")
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        if let item = menuItem(in: axApp, containing: "go to page") {
            var enabled = false
            for _ in 0..<15 {
                if (attribute(item, kAXEnabledAttribute) as? Bool) == true {
                    enabled = true
                    break
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            let result = AXUIElementPerformAction(item, kAXPressAction as CFString)
            steps.append("menu “\(title(item))” \(enabled ? "enabled" : "still disabled"), pressed (\(result.rawValue))")
        } else {
            post(key: 5, flags: [.maskCommand, .maskAlternate], to: pid)
            steps.append("menu not found, sent ⌥⌘G")
        }
        var field: AXUIElement?
        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if let focused = focusedElement(in: axApp), isTextField(focused) {
                field = focused
                break
            }
        }
        let number = String(page)
        if let field {
            let set = AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, number as CFTypeRef)
            steps.append("page field found, value set (\(set.rawValue))")
            try? await Task.sleep(nanoseconds: 100_000_000)
            if let button = goButton(in: axApp) {
                let press = AXUIElementPerformAction(button, kAXPressAction as CFString)
                steps.append("pressed “\(title(button))” (\(press.rawValue))")
            } else {
                post(key: 36, flags: [], to: pid)
                steps.append("no Go button found, sent Return")
            }
        } else {
            let role = focusedElement(in: axApp).flatMap { attribute($0, kAXRoleAttribute) as? String } ?? "none"
            steps.append("no page field found (focus: \(role)); nothing typed")
        }
        Log.write("Jump to page \(page) in \(app.localizedName ?? "the reader"): " + steps.joined(separator: "; "))
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private static func title(_ element: AXUIElement) -> String {
        attribute(element, kAXTitleAttribute) as? String ?? ""
    }

    private static func focusedElement(in app: AXUIElement) -> AXUIElement? {
        guard let value = attribute(app, kAXFocusedUIElementAttribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func documentArea(in app: AXUIElement) -> AXUIElement? {
        guard let value = attribute(app, kAXFocusedWindowAttribute) ?? attribute(app, kAXMainWindowAttribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let window = value as! AXUIElement
        var best: (element: AXUIElement, area: CGFloat)?
        func size(_ element: AXUIElement) -> CGFloat {
            guard let raw = attribute(element, kAXSizeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return 0 }
            var size = CGSize.zero
            AXValueGetValue(raw as! AXValue, .cgSize, &size)
            return size.width * size.height
        }
        func walk(_ element: AXUIElement, depth: Int) {
            let role = attribute(element, kAXRoleAttribute) as? String ?? ""
            if role == kAXScrollAreaRole {
                let area = size(element)
                if area > (best?.area ?? 0) { best = (element, area) }
            }
            guard depth < 7 else { return }
            for child in children(element) { walk(child, depth: depth + 1) }
        }
        walk(window, depth: 0)
        return best?.element
    }

    private static func goButton(in app: AXUIElement) -> AXUIElement? {
        guard let value = attribute(app, kAXFocusedWindowAttribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let window = value as! AXUIElement
        if let button = attribute(window, kAXDefaultButtonAttribute), CFGetTypeID(button) == AXUIElementGetTypeID() {
            return (button as! AXUIElement)
        }
        func search(_ element: AXUIElement, depth: Int) -> AXUIElement? {
            let role = attribute(element, kAXRoleAttribute) as? String ?? ""
            if role == kAXButtonRole, ["go", "ok", "go to page"].contains(title(element).lowercased()) { return element }
            guard depth < 8 else { return nil }
            for child in children(element) {
                if let found = search(child, depth: depth + 1) { return found }
            }
            return nil
        }
        return search(window, depth: 0)
    }

    private static func isTextField(_ element: AXUIElement) -> Bool {
        let role = attribute(element, kAXRoleAttribute) as? String ?? ""
        return role == kAXTextFieldRole || role == "AXSearchField" || role == kAXComboBoxRole
    }

    private static func menuItem(in app: AXUIElement, containing text: String) -> AXUIElement? {
        guard let bar = attribute(app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        func search(_ element: AXUIElement, depth: Int) -> AXUIElement? {
            let name = title(element).lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "")
            if name.contains(text) { return element }
            guard depth < 4 else { return nil }
            for child in children(element) {
                if let found = search(child, depth: depth + 1) { return found }
            }
            return nil
        }
        return search(bar as! AXUIElement, depth: 0)
    }

    private static func post(key: CGKeyCode, flags: CGEventFlags, to pid: pid_t) {
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
            event?.flags = flags
            event?.postToPid(pid)
        }
    }

    private static func post(character: UInt16, to pid: pid_t) {
        let source = CGEventSource(stateID: .hidSystemState)
        var unit = character
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
            event?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &unit)
            event?.postToPid(pid)
        }
    }
}
