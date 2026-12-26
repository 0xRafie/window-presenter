import AppKit
import ScreenCaptureKit

@MainActor
final class Presenter: NSObject, NSApplicationDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private var windows: [SCWindow] = []
    private var presenting = false
    private var shown: CGWindowID?
    private var practice: PracticeScreen?
    private var target: CGDirectDisplayID?
    private var previewed: CGDirectDisplayID?
    private var awake: NSObjectProtocol?

    private let audience = AudienceWindow()
    private var capture: Capture?
    private var preview: Capture?

    private let table = NSTableView()
    private let screenMenu = NSPopUpButton()
    private let presentButton = NSButton(title: "Present", target: nil, action: nil)
    private let blackButton = NSButton(checkboxWithTitle: "Black (B)", target: nil, action: nil)
    private let freezeButton = NSButton(checkboxWithTitle: "Freeze (F)", target: nil, action: nil)
    private let status = NSTextField(wrappingLabelWithString: "")
    private let previewView = NSView()
    private var control: NSWindow!

    // MARK: Start

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        buildControl()
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] in self?.key($0) == true ? nil : $0 }
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
        let arguments = CommandLine.arguments
        if arguments.contains("--practice") { usePractice() }
        screensChanged()
        Task {
            await reload()
            if let i = arguments.firstIndex(of: "--show"), i + 1 < arguments.count,
               let row = windows.firstIndex(where: { name($0).contains(arguments[i + 1]) }) {
                table.selectRowIndexes([row], byExtendingSelection: false)
                if !presenting { togglePresent() }
            }
        }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.control.occlusionState.contains(.visible) { Task { await self.reload() } } }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    // MARK: The list of windows

    private func reload() async {
        guard CGPreflightScreenCaptureAccess() else {
            status.stringValue = "Allow Window Presenter in System Settings → Privacy & Security → Screen & System Audio Recording, then open it again."
            return
        }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else { return }
        let own = ProcessInfo.processInfo.processIdentifier
        let found = content.windows.filter { window in
            guard let app = window.owningApplication, app.processID != own, window.title?.isEmpty == false else { return false }
            return window.frame.width >= 200 && window.frame.height >= 150
                && NSRunningApplication(processIdentifier: app.processID)?.activationPolicy == .regular
        }.sorted { (name($0), $0.windowID) < (name($1), $1.windowID) }
        guard found.map(\.windowID) != windows.map(\.windowID) || found.map(\.title) != windows.map(\.title) else { return }
        let selected = selection?.windowID
        windows = found
        table.reloadData()
        if let row = windows.firstIndex(where: { $0.windowID == selected }) { table.selectRowIndexes([row], byExtendingSelection: false) }
        update()
    }

    private func name(_ window: SCWindow) -> String { "\(window.owningApplication?.applicationName ?? ""): \(window.title ?? "")" }

    private var selection: SCWindow? { windows.indices.contains(table.selectedRow) ? windows[table.selectedRow] : nil }

    func numberOfRows(in tableView: NSTableView) -> Int { windows.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let window = windows[row]
        let icon = NSImageView()
        icon.image = window.owningApplication.flatMap { NSRunningApplication(processIdentifier: $0.processID)?.icon }
        icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 20).isActive = true
        let label = NSTextField(labelWithString: name(window))
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.toolTip = name(window)
        return NSStackView(views: [icon, label])
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if presenting, let window = selection, window.windowID != shown { show(window) }
        update()
    }

    // MARK: Presenting

    @objc private func togglePresent() {
        if presenting {
            presenting = false
            shown = nil
            capture?.stop()
            capture = nil
            audience.orderOut(nil)
            awake.map(ProcessInfo.processInfo.endActivity)
            awake = nil
        } else if let window = selection {
            if target == nil { usePractice() }
            presenting = true
            awake = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .userInitiated], reason: "Presenting")
            blackButton.state = .off
            freezeButton.state = .off
            audience.picture.contents = nil
            audience.picture.isHidden = false
            place()
            show(window)
        }
        update()
    }

    private func show(_ window: SCWindow) {
        shown = window.windowID
        capture?.stop()
        freezeButton.state = .off
        let capture = Capture(layer: audience.picture)
        self.capture = capture
        capture.onStop = { [weak self] in self?.lost() }
        // The pointer is already visible when the window itself is on the projector.
        let onTarget = target.map { CGDisplayBounds($0).intersects(window.frame) } ?? false
        Task {
            do { try await capture.start(window: window, cursor: !onTarget) } catch { if self.capture === capture { lost() } }
        }
    }

    private func lost() {
        shown = nil
        capture = nil
        audience.picture.contents = nil
        table.deselectAll(nil)
        update()
        status.stringValue = "That window was closed. The projector is black: pick another window."
    }

    @objc private func toggleBlack() { audience.picture.isHidden = blackButton.state == .on }
    @objc private func toggleFreeze() { capture?.frozen = freezeButton.state == .on }

    private func key(_ event: NSEvent) -> Bool {
        guard event.window === control, event.modifierFlags.intersection([.command, .control, .option]).isEmpty, presenting else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "\u{1b}": togglePresent()
        case "b": blackButton.performClick(nil)
        case "f": freezeButton.performClick(nil)
        default: return false
        }
        return true
    }

    // MARK: Screens

    private func usePractice() {
        if practice == nil { practice = PracticeScreen() }
        target = practice?.displayID
        if practice == nil { status.stringValue = "This macOS version does not allow a practice projector." }
    }

    @objc private func chooseScreen() {
        let id = CGDirectDisplayID(screenMenu.selectedTag())
        if id == 0 { usePractice() } else {
            target = id
            if id != practice?.displayID { practice = nil }
        }
        screensChanged()
    }

    @objc private func screensChanged() {
        let screens = NSScreen.external
        let connected = target.map { id in screens.contains { $0.displayID == id } } ?? false
        if !connected, target == nil || target != practice?.displayID { target = screens.first?.displayID ?? target }
        screenMenu.removeAllItems()
        for screen in screens where screen.displayID != practice?.displayID {
            screenMenu.addItem(withTitle: screen.localizedName)
            screenMenu.lastItem!.tag = Int(screen.displayID)
        }
        screenMenu.addItem(withTitle: "Practice projector (no HDMI needed)")
        screenMenu.lastItem!.tag = Int(practice?.displayID ?? 0)
        if target == nil { screenMenu.select(nil) } else { screenMenu.selectItem(withTag: Int(target!)) }
        place()
        update()
        Task { await showPreview() }
    }

    private var targetScreen: NSScreen? { NSScreen.external.first { $0.displayID == target } }

    private func place() {
        guard presenting else { return }
        if let screen = targetScreen { audience.cover(screen) } else { audience.orderOut(nil) }
    }

    private func showPreview() async {
        let wanted = targetScreen?.displayID
        guard wanted != previewed, CGPreflightScreenCaptureAccess() else { return }
        previewed = wanted
        preview?.stop()
        preview = nil
        previewView.layer!.contents = nil
        guard let wanted, let content = try? await SCShareableContent.current, previewed == wanted,
              let display = content.displays.first(where: { $0.displayID == wanted }) else {
            if previewed == wanted { previewed = nil }
            return
        }
        let capture = Capture(layer: previewView.layer!)
        capture.onStop = { [weak self] in self?.previewed = nil }
        preview = capture
        try? await capture.start(screen: display)
    }

    // MARK: The control window

    private func update() {
        presentButton.title = presenting ? "Stop (Esc)" : "Present"
        presentButton.isEnabled = presenting || selection != nil
        blackButton.isEnabled = presenting
        freezeButton.isEnabled = presenting && shown != nil
        if presenting, targetScreen == nil {
            status.stringValue = "The projector is disconnected. The picture returns when you connect it."
        } else if presenting, shown != nil {
            status.stringValue = "The audience sees only this window. Mission Control and notifications stay on this Mac."
        } else if presenting {
            status.stringValue = "The projector is black: pick a window."
        } else {
            status.stringValue = target == nil ? "No projector connected. Choose the practice projector to try it out." : "Pick a window, then press Present."
        }
    }

    private func buildControl() {
        table.addTableColumn(NSTableColumn(identifier: .init("window")))
        table.headerView = nil
        table.rowHeight = 28
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Windows")
        let list = NSScrollView()
        list.documentView = table
        list.hasVerticalScroller = true
        list.borderType = .bezelBorder

        previewView.wantsLayer = true
        previewView.layer!.backgroundColor = NSColor.black.cgColor
        previewView.layer!.contentsGravity = .resizeAspect
        previewView.setAccessibilityLabel("What the audience sees")

        for (button, action) in [(presentButton, #selector(togglePresent)), (blackButton, #selector(toggleBlack)), (freezeButton, #selector(toggleFreeze))] {
            button.target = self
            button.action = action
        }
        presentButton.keyEquivalent = "\r"
        presentButton.controlSize = .large
        screenMenu.target = self
        screenMenu.action = #selector(chooseScreen)
        status.textColor = .secondaryLabelColor

        let left = NSStackView(views: [heading("Window to show"), list, heading("Projector"), screenMenu])
        let buttons = NSStackView(views: [presentButton, blackButton, freezeButton])
        buttons.spacing = 14
        let right = NSStackView(views: [heading("What the audience sees"), previewView, buttons, status])
        for column in [left, right] {
            column.orientation = .vertical
            column.alignment = .leading
        }
        right.setHuggingPriority(.defaultLow, for: .vertical)
        let root = NSStackView(views: [left, right])
        root.alignment = .top
        root.spacing = 20
        root.edgeInsets = .init(top: 16, left: 20, bottom: 20, right: 20)

        control = NSWindow(contentRect: .init(x: 0, y: 0, width: 900, height: 440), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        control.title = "Window Presenter"
        control.isReleasedWhenClosed = false
        control.contentView = root
        NSLayoutConstraint.activate([
            list.widthAnchor.constraint(equalToConstant: 300),
            list.heightAnchor.constraint(equalToConstant: 316),
            screenMenu.widthAnchor.constraint(equalToConstant: 300),
            previewView.widthAnchor.constraint(equalToConstant: 540),
            previewView.heightAnchor.constraint(equalToConstant: 304),
            status.widthAnchor.constraint(equalToConstant: 540),
        ])
        control.center()
        control.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func heading(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        return label
    }

    private func buildMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: "Hide Window Presenter", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        menu.addItem(withTitle: "Quit Window Presenter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let item = NSMenuItem()
        item.submenu = menu
        NSApp.mainMenu = NSMenu()
        NSApp.mainMenu!.addItem(item)
    }
}

MainActor.assumeIsolated {
    let presenter = Presenter()
    NSApplication.shared.setActivationPolicy(.regular)
    NSApplication.shared.delegate = presenter
    withExtendedLifetime(presenter) { NSApplication.shared.run() }
}
