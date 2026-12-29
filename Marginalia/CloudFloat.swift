import AppKit
import SwiftUI

struct CloudShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 96
        let sy = rect.height / 62
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy) }
        var path = Path()
        path.move(to: p(24, 58))
        path.addCurve(to: p(8, 37), control1: p(8, 58), control2: p(2, 46))
        path.addCurve(to: p(26, 19), control1: p(2, 25), control2: p(14, 14))
        path.addCurve(to: p(58, 14), control1: p(30, 6), control2: p(50, 2))
        path.addCurve(to: p(84, 27), control1: p(68, 6), control2: p(86, 12))
        path.addCurve(to: p(82, 56), control1: p(96, 30), control2: p(96, 52))
        path.addCurve(to: p(70, 58), control1: p(78, 58), control2: p(74, 58))
        path.closeSubpath()
        return path
    }
}

struct CloudView: View {
    @State private var up = false
    let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

    var body: some View {
        ZStack {
            CloudShape().fill(Color(red: 0.50, green: 0.47, blue: 0.87))
            HStack(spacing: 13) {
                Circle().fill(Color(red: 0.93, green: 0.93, blue: 1.0)).frame(width: 5, height: 5)
                Circle().fill(Color(red: 0.93, green: 0.93, blue: 1.0)).frame(width: 5, height: 5)
            }
            .offset(y: 5)
        }
        .frame(width: 76, height: 50)
        .offset(y: still ? 0 : (up ? -4 : 3))
        .animation(still ? nil : .easeInOut(duration: 1.9).repeatForever(autoreverses: true), value: up)
        .frame(width: 92, height: 70)
        .onAppear { up = true }
    }
}

final class CloudHostView: NSHostingView<CloudView> {
    var onClick: (@MainActor () -> Void)?
    var onHide: (@MainActor () -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            showMenu(event)
        } else {
            onClick?()
        }
    }

    override func rightMouseDown(with event: NSEvent) { showMenu(event) }

    private func showMenu(_ event: NSEvent) {
        let menu = NSMenu()
        let ask = NSMenuItem(title: "Ask about the selection", action: #selector(askItem), keyEquivalent: "")
        ask.target = self
        let hide = NSMenuItem(title: "Hide the cloud", action: #selector(hideItem), keyEquivalent: "")
        hide.target = self
        menu.addItem(ask)
        menu.addItem(.separator())
        menu.addItem(hide)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func askItem() { onClick?() }
    @objc private func hideItem() { onHide?() }
}

@MainActor
enum CloudFloat {
    static let enabledKey = "cloudEnabled"
    private static var panel: NSPanel?
    private static var windows: [NSWindow] = []
    static var onClick: (@MainActor () -> Void)?

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

    private static func cornerFrame() -> NSRect {
        let size = NSSize(width: 92, height: 70)
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSRect(x: visible.maxX - size.width - 18, y: visible.minY + 18, width: size.width, height: size.height)
    }

    private static func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: cornerFrame(), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        let host = CloudHostView(rootView: CloudView())
        host.onClick = { CloudFloat.onClick?() }
        host.onHide = { CloudFloat.hide() }
        panel.contentView = host
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                CloudFloat.panel?.setFrame(CloudFloat.cornerFrame(), display: true)
            }
        }
        return panel
    }

    static func restore() {
        if isEnabled { show() }
    }

    static func enable() {
        if !isEnabled {
            UserDefaults.standard.set(true, forKey: enabledKey)
            Log.write("Cloud turned on")
        }
        if panel == nil { show() }
    }

    static func show(hidden: Bool = false) {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.setFrame(cornerFrame(), display: false)
        panel.alphaValue = hidden || !windows.isEmpty ? 0 : 1
        panel.orderFrontRegardless()
    }

    static func hide() {
        UserDefaults.standard.set(false, forKey: enabledKey)
        panel?.orderOut(nil)
        Log.write("Cloud hidden; it comes back the next time you press ⌃⌥A")
    }

    private static func ghost(from start: NSRect, to end: NSRect, duration: TimeInterval, fadeOut: Bool, done: @escaping () -> Void) {
        let ghost = NSPanel(contentRect: start, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        ghost.isOpaque = false
        ghost.backgroundColor = .clear
        ghost.hasShadow = false
        ghost.level = .floating
        ghost.ignoresMouseEvents = true
        ghost.isReleasedWhenClosed = false
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor(red: 0.50, green: 0.47, blue: 0.87, alpha: 1).cgColor
        view.layer?.cornerRadius = min(start.width, start.height) / 2.4
        ghost.contentView = view
        ghost.orderFrontRegardless()
        let corner = CABasicAnimation(keyPath: "cornerRadius")
        corner.fromValue = view.layer?.cornerRadius
        corner.toValue = 14
        corner.duration = duration
        view.layer?.add(corner, forKey: "corner")
        view.layer?.cornerRadius = 14
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1.0)
            ghost.animator().setFrame(end, display: true)
            ghost.animator().alphaValue = fadeOut ? 0.0 : 0.85
        }, completionHandler: {
            MainActor.assumeIsolated {
                if fadeOut {
                    ghost.orderOut(nil)
                    done()
                    return
                }
                done()
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = 0.16
                    ghost.animator().alphaValue = 0
                }, completionHandler: {
                    MainActor.assumeIsolated { ghost.orderOut(nil) }
                })
            }
        })
    }

    static func open(_ window: NSWindow) {
        if !windows.contains(where: { $0 === window }) {
            windows.append(window)
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { note in
                MainActor.assumeIsolated {
                    if let closing = note.object as? NSWindow { CloudFloat.closed(closing) }
                }
            }
        }
        guard let panel, panel.isVisible, isEnabled, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let target = window.frame
        let start = panel.frame.insetBy(dx: 8, dy: 10)
        window.alphaValue = 0
        window.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            panel.animator().alphaValue = 0
        }
        ghost(from: start, to: target, duration: 0.34, fadeOut: false) {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                window.animator().alphaValue = 1
            }
        }
    }

    private static func closed(_ window: NSWindow) {
        let frame = window.frame
        windows.removeAll { $0 === window }
        guard let panel, isEnabled, windows.isEmpty else { return }
        let end = panel.frame.insetBy(dx: 8, dy: 10)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.alphaValue = 1
            return
        }
        ghost(from: frame, to: end, duration: 0.32, fadeOut: true) {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                panel.animator().alphaValue = 1
            }
        }
    }
}
