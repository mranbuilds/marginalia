import AppKit
import ApplicationServices

struct Capture {
    let text: String
    let documentURL: URL?
    let windowTitle: String
    let appName: String
    let bundleID: String
    let pid: pid_t
    let pageHint: Int?
}

enum SelectionGrabber {
    @MainActor
    static func capture(from app: NSRunningApplication?, selectedText: String? = nil) async -> Capture? {
        guard let app, app.bundleIdentifier != Bundle.main.bundleIdentifier else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        let window: AXUIElement? = attribute(axApp, kAXFocusedWindowAttribute)
        let title: String = window.flatMap { attribute($0, kAXTitleAttribute) as String? } ?? ""
        var url: URL?
        if let window, let doc: String = attribute(window, kAXDocumentAttribute) {
            url = URL(string: doc)
        }
        var text: String? = selectedText
        if text == nil, let focused: AXUIElement = attribute(axApp, kAXFocusedUIElementAttribute) {
            text = attribute(focused, kAXSelectedTextAttribute)
        }
        if text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true {
            text = await copyViaPasteboard()
        }
        guard let text else { return nil }
        let hint = window.flatMap { pageHint(in: $0) }
        return Capture(
            text: text,
            documentURL: url?.isFileURL == true ? url : nil,
            windowTitle: title,
            appName: app.localizedName ?? "PDF reader",
            bundleID: app.bundleIdentifier ?? "",
            pid: app.processIdentifier,
            pageHint: hint
        )
    }

    private static func pageHint(in window: AXUIElement) -> Int? {
        guard let pattern = try? NSRegularExpression(pattern: "^\\s*(\\d+)\\s+of\\s+(\\d+)\\s*$") else { return nil }
        let deadline = Date().addingTimeInterval(0.4)
        var queue: [AXUIElement] = [window]
        var visited = 0
        while !queue.isEmpty, visited < 1500, Date() < deadline {
            let element = queue.removeFirst()
            visited += 1
            for name in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
                guard let value: String = attribute(element, name), value.count < 20 else { continue }
                let range = NSRange(value.startIndex..., in: value)
                if let found = pattern.firstMatch(in: value, range: range),
                   let pageRange = Range(found.range(at: 1), in: value),
                   let page = Int(value[pageRange]), page > 0 {
                    return page - 1
                }
            }
            if let children: [AXUIElement] = attribute(element, kAXChildrenAttribute) {
                queue.append(contentsOf: children)
            }
        }
        return nil
    }

    private static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success, let value else { return nil }
        if T.self == AXUIElement.self {
            guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! T)
        }
        return value as? T
    }

    @MainActor
    private static func copyViaPasteboard() async -> String? {
        let pasteboard = NSPasteboard.general
        let saved: [[NSPasteboard.PasteboardType: Data]] = (pasteboard.pasteboardItems ?? []).map { item in
            var entry: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) { entry[type] = data }
            }
            return entry
        }
        for _ in 0..<20 where !NSEvent.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        let before = pasteboard.changeCount
        let source = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: 8, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: 8, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
        var copied: String?
        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            if pasteboard.changeCount != before {
                copied = pasteboard.string(forType: .string)
                break
            }
        }
        if pasteboard.changeCount != before {
            pasteboard.clearContents()
            let items: [NSPasteboardItem] = saved.map { entry in
                let item = NSPasteboardItem()
                for (type, data) in entry { item.setData(data, forType: type) }
                return item
            }
            if !items.isEmpty { pasteboard.writeObjects(items) }
        }
        return copied
    }
}
