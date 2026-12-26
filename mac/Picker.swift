import AppKit

/// Points at a window or a screen itself instead of choosing it from the list. It looks like macOS's own picker, which
/// Zoom and Teams use. That one does not open while this app captures anything, as its preview always does, and it does
/// not tell the app when the presenter presses Esc.
@MainActor
final class Picker {
    enum Kind { case window, screen }

    private var panels: [NSPanel] = []
    private var watch: NSObjectProtocol?
    private let done: (Source?) -> Void

    /// `done` gets nothing when the presenter cancels.
    init(done: @escaping (Source?) -> Void) { self.done = done }

    /// Only the windows in `allowed` can be picked.
    func open(_ kind: Kind, on screens: [NSScreen], allowed: Set<CGWindowID>) {
        close()
        panels = screens.map { screen in
            let panel = PickerPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.title = "Pick"
            panel.isReleasedWhenClosed = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hidesOnDeactivate = false
            panel.level = .init(NSWindow.Level.statusBar.rawValue + 1)
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            panel.contentView = PickerView(kind, screen: screen, allowed: allowed) { [weak self] in self?.finish($0) }
            panel.setFrame(screen.frame, display: true)
            panel.orderFrontRegardless()
            return panel
        }
        let here = NSEvent.mouseLocation
        NSApp.activate()
        (panels.first { $0.frame.contains(here) } ?? panels.first)?.makeKey()
        watch = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(nil) }
        }
    }

    private func finish(_ source: Source?) {
        guard !panels.isEmpty else { return }
        close()
        done(source)
    }

    private func close() {
        watch.map(NotificationCenter.default.removeObserver)
        watch = nil
        for panel in panels { panel.orderOut(nil) }
        panels = []
    }
}

private final class PickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private final class PickerView: NSView {
    private let kind: Picker.Kind, screen: NSScreen, allowed: Set<CGWindowID>, picked: (Source?) -> Void
    private var found: (source: Source, frame: NSRect)?

    init(_ kind: Picker.Kind, screen: NSScreen, allowed: Set<CGWindowID>, picked: @escaping (Source?) -> Void) {
        (self.kind, self.screen, self.allowed, self.picked) = (kind, screen, allowed, picked)
        super.init(frame: .init(origin: .zero, size: screen.frame.size))
        addTrackingArea(.init(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        addBar()
        look()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseMoved(with event: NSEvent) { look() }
    override func mouseEntered(with event: NSEvent) { look() }
    override func mouseExited(with event: NSEvent) { look() }
    override func rightMouseDown(with event: NSEvent) { picked(nil) }
    override func cancelOperation(_ sender: Any?) { picked(nil) }

    override func mouseDown(with event: NSEvent) {
        look()
        if let found { picked(found.source) }
    }

    /// Finds what is under the pointer. A window that may not be shared also hides the ones behind it.
    private func look() {
        let pointer = NSEvent.mouseLocation
        found = nil
        needsDisplay = true
        guard screen.frame.contains(pointer) else { return }
        if kind == .screen {
            found = (.screen(screen.displayID), bounds)
            return
        }
        let top = NSScreen.screens[0].frame.maxY, own = ProcessInfo.processInfo.processIdentifier
        for window in CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? [] {
            guard window["kCGWindowLayer"] as? Int == 0, window["kCGWindowOwnerPID"] as? pid_t != own, let id = window["kCGWindowNumber"] as? CGWindowID,
                  let b = window["kCGWindowBounds"] as? [String: Double], let x = b["X"], let y = b["Y"], let width = b["Width"], let height = b["Height"] else { continue }
            let frame = NSRect(x: x, y: top - y - height, width: width, height: height)
            guard frame.contains(pointer), (window["kCGWindowAlpha"] as? Double ?? 1) > 0 else { continue }
            if allowed.contains(id) { found = (.window(id), frame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)) }
            return
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.05).setFill() // clicks fall through where a window is completely clear
        bounds.fill()
        guard let found else { return }
        let frame = found.frame.intersection(bounds)
        NSColor.systemBlue.withAlphaComponent(0.4).setFill()
        NSBezierPath(roundedRect: frame, xRadius: kind == .window ? 12 : 0, yRadius: kind == .window ? 12 : 0).fill()

        let white = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium).applying(.init(paletteColors: [.white]))
        let icon = NSImage(systemSymbolName: kind == .window ? "macwindow" : "display", accessibilityDescription: nil)?.withSymbolConfiguration(white)
        let label = NSAttributedString(string: kind == .window ? "Share This Window" : "Share This Screen",
                                       attributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 14, weight: .medium)])
        let text = label.size(), image = icon?.size ?? .zero
        let button = NSRect(x: frame.midX - 102, y: frame.midY - 15, width: 204, height: 30)
        NSColor(white: 0.1, alpha: 0.6).setFill()
        NSBezierPath(roundedRect: button.insetBy(dx: -14, dy: -14), xRadius: 16, yRadius: 16).fill()
        NSColor(srgbRed: 0.48, green: 0.40, blue: 0.98, alpha: 1).setFill()
        NSBezierPath(roundedRect: button, xRadius: 6, yRadius: 6).fill()
        let start = button.midX - (image.width + 9 + text.width) / 2
        icon?.draw(at: .init(x: start, y: button.midY - image.height / 2), from: .zero, operation: .sourceOver, fraction: 1)
        label.draw(at: .init(x: start + image.width + 9, y: button.midY - text.height / 2))
    }

    /// The bar along the top, in the place of the menu bar.
    private func addBar() {
        let bar = NSVisualEffectView()
        bar.material = .headerView
        bar.blendingMode = .behindWindow
        bar.state = .active
        let icon = NSImageView(image: NSApp.applicationIconImage)
        let title = NSTextField(labelWithString: kind == .window ? "Share a Window" : "Share a Screen")
        title.font = .systemFont(ofSize: 16, weight: .semibold)
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelPicking))
        cancel.bezelStyle = .rounded
        cancel.controlSize = .large
        for part in [icon, title, cancel] {
            part.translatesAutoresizingMaskIntoConstraints = false
            bar.addSubview(part)
        }
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: topAnchor),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 56),
            icon.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 16),
            icon.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 32),
            icon.heightAnchor.constraint(equalToConstant: 32),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            title.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            cancel.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -16),
            cancel.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
            cancel.widthAnchor.constraint(equalToConstant: 104),
        ])
    }

    @objc private func cancelPicking() { picked(nil) }
}
