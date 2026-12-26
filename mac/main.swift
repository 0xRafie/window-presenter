import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit

@MainActor
final class Presenter: NSObject, NSApplicationDelegate, NSCollectionViewDataSource, NSCollectionViewDelegate, NSSearchFieldDelegate, NSWindowDelegate {
    private var windows: [SCWindow] = []
    private var pictures: [CGWindowID: CGImage] = [:]
    private var picturesTaken = Date.distantPast
    private var presenting = false
    private var shown: CGWindowID?
    private var shownApp: pid_t?
    private var wholeScreen = false
    /// Windows shown before, oldest first. They stay at the front of the list so their numbers do not change.
    private var history: [CGWindowID] = []
    private var last: CGWindowID?
    private var practice: PracticeScreen?
    private var target: CGDirectDisplayID?
    private var previewed: CGDirectDisplayID?
    private var awake: NSObjectProtocol?

    private let audience = AudienceWindow()
    private var capture: Capture?
    private var preview: Capture?

    private let grid = NSCollectionView()
    private let search = NSSearchField()
    private let screenMenu = NSPopUpButton()
    private let presentButton = NSButton(title: "Present", target: nil, action: nil)
    private let blackButton = NSButton(title: "Black", target: nil, action: nil)
    private let freezeButton = NSButton(title: "Freeze", target: nil, action: nil)
    private let flipButton = NSButton(title: "Flip", target: nil, action: nil)
    private let screenButton = NSButton(title: "Show the whole Mac screen", target: nil, action: nil)
    private let status = NSTextField(wrappingLabelWithString: "")
    private let previewView = NSView()
    private var control: NSWindow!
    private lazy var remote = Remote(buttons: [
        NSButton(title: "Black", target: self, action: #selector(flipBlack)),
        NSButton(title: "Freeze", target: self, action: #selector(flipFreeze)),
        NSButton(title: "Stop", target: self, action: #selector(stop)),
        NSButton(title: "Windows", target: self, action: #selector(openControl)),
    ])

    // MARK: Start

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        buildControl()
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] in self?.key($0) == true ? nil : $0 }
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
        Shortcuts.add(kVK_ANSI_P) { [weak self] in self?.presentFrontWindow() }
        Shortcuts.add(kVK_ANSI_S) { [weak self] in self?.presentWholeScreen() }
        Shortcuts.add(kVK_ANSI_B) { [weak self] in self?.flipBlack() }
        Shortcuts.add(kVK_ANSI_F) { [weak self] in self?.flipFreeze() }
        let arguments = CommandLine.arguments
        if arguments.contains("--practice") { usePractice() }
        screensChanged()
        Task {
            await reload()
            defer { Task { await takePictures() } }
            if let i = arguments.firstIndex(of: "--show"), i + 1 < arguments.count,
               let window = windows.first(where: { name($0).contains(arguments[i + 1]) }) { present(window) }
        }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.checkShown()
                let visible = self.control.occlusionState.contains(.visible)
                if visible || self.presenting {
                    Task {
                        await self.reload()
                        if visible { await self.takePictures() }
                    }
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Closing the window ends the app, but never in the middle of a presentation.
    func windowWillClose(_ notification: Notification) { if !presenting { NSApp.terminate(nil) } }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        openControl()
        return true
    }

    // MARK: The list of windows

    private func reload() async {
        guard CGPreflightScreenCaptureAccess() else {
            status.stringValue = "Allow Window Presenter in System Settings → Privacy & Security → Screen & System Audio Recording, then open it again."
            return
        }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else { return }
        let own = ProcessInfo.processInfo.processIdentifier
        let found = content.windows.filter { window in
            guard let app = window.owningApplication, app.processID != own, let title = window.title, !title.isEmpty else { return false }
            // PowerPoint's Presenter View holds the speaker notes, which the audience must never see.
            if title.contains("Presenter View") { return false }
            return window.frame.width >= 200 && window.frame.height >= 150 && isOpen(window.windowID, app: app.processID)
                && NSRunningApplication(processIdentifier: app.processID)?.activationPolicy == .regular
        }.sorted { (rank($0), name($0), $0.windowID) < (rank($1), name($1), $1.windowID) }
        guard found.map(\.windowID) != windows.map(\.windowID) || found.map(\.title) != windows.map(\.title) else { return }
        let before = Set(windows.filter(isSlideShow).map(\.windowID))
        windows = found
        grid.reloadData()
        update()
        // A slide show that starts during a presentation is what the audience came for.
        if presenting, let slides = windows.first(where: { isSlideShow($0) && !before.contains($0.windowID) }) { present(slides) }
    }

    /// Small pictures for the cards, taken again every few seconds.
    private func takePictures() async {
        guard Date().timeIntervalSince(picturesTaken) > 5 || windows.contains(where: { pictures[$0.windowID] == nil }) else { return }
        picturesTaken = Date()
        for window in windows {
            let filter = SCContentFilter(desktopIndependentWindow: window), configuration = SCStreamConfiguration()
            let zoom = min(1, 480 / max(window.frame.width, 1))
            configuration.width = Int(window.frame.width * zoom)
            configuration.height = Int(window.frame.height * zoom)
            configuration.showsCursor = false
            configuration.ignoreShadowsSingleWindow = true
            guard let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) else { continue }
            pictures[window.windowID] = image
            refreshCards()
        }
        pictures = pictures.filter { id, _ in windows.contains { $0.windowID == id } }
    }

    /// Apps keep closed windows around. macOS still counts a window as open on any desktop, but not a minimized one
    /// or one of a hidden app, so those two are asked for separately.
    private func isOpen(_ id: CGWindowID, app: pid_t?) -> Bool {
        if (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [Any])?.isEmpty == false { return true }
        var tags: UInt64 = 0
        CGSGetWindowTags(CGSMainConnectionID(), id, &tags, 64)
        let minimized = tags & (1 << 60) != 0
        return minimized || app.flatMap(NSRunningApplication.init(processIdentifier:))?.isHidden == true
    }

    private func name(_ window: SCWindow) -> String { "\(window.owningApplication?.applicationName ?? ""): \(window.title ?? "")" }

    /// Windows shown before come first, then slide shows, then the rest.
    private func rank(_ window: SCWindow) -> Int {
        history.firstIndex(of: window.windowID) ?? (isSlideShow(window) ? history.count : history.count + 1)
    }

    private func isSlideShow(_ window: SCWindow) -> Bool { window.title?.contains("Slide Show") == true }

    /// The windows that match the search field.
    private var listed: [SCWindow] {
        let text = search.stringValue
        return text.isEmpty ? windows : windows.filter { name($0).localizedCaseInsensitiveContains(text) }
    }

    func controlTextDidChange(_ notification: Notification) { grid.reloadData() }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { listed.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        let card = collectionView.makeItem(withIdentifier: Card.id, for: path) as! Card
        fill(card, listed[path.item], key: path.item + 1)
        return card
    }

    private func fill(_ card: Card, _ window: SCWindow, key: Int) {
        let icon = window.owningApplication.flatMap { NSRunningApplication(processIdentifier: $0.processID)?.icon }
        card.fill(name: name(window), key: key, icon: icon, picture: pictures[window.windowID], live: window.windowID == shown)
    }

    private func refreshCards() {
        let listed = listed
        for path in grid.indexPathsForVisibleItems() where path.item < listed.count {
            if let card = grid.item(at: path) as? Card { fill(card, listed[path.item], key: path.item + 1) }
        }
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt paths: Set<IndexPath>) {
        guard let path = paths.first else { return }
        collectionView.deselectItems(at: paths)
        present(listed[path.item])
    }

    // MARK: Presenting

    private func openProjector() {
        guard !presenting else { return }
        if target == nil { usePractice() }
        presenting = true
        awake = ProcessInfo.processInfo.beginActivity(options: [.idleDisplaySleepDisabled, .userInitiated], reason: "Presenting")
        blackButton.state = .off
        audience.picture.isHidden = false
        audience.picture.contents = nil
        place()
    }

    /// Shows a window on the projector, opening the projector view first if needed.
    private func present(_ window: SCWindow) {
        openProjector()
        if window.windowID != shown {
            shown = window.windowID
            shownApp = window.owningApplication?.processID
            wholeScreen = false
            // The pointer is already visible when the window itself is on the projector.
            let onTarget = target.map { CGDisplayBounds($0).intersects(window.frame) } ?? false
            stream { try await $0.start(window: window, cursor: !onTarget) }
        }
        last = window.windowID
        if !history.contains(window.windowID) { history.append(window.windowID) }
        update()
    }

    /// Shows everything on the Mac's own screen, apart from this app.
    @objc private func presentWholeScreen() {
        openProjector()
        if !wholeScreen, let own = NSScreen.own?.displayID {
            shown = nil
            wholeScreen = true
            stream {
                let content = try await SCShareableContent.current
                guard let screen = content.displays.first(where: { $0.displayID == own }) else { throw CocoaError(.fileNoSuchFile) }
                let me = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
                try await $0.start(screen: screen, without: me, framesPerSecond: 60)
            }
        }
        update()
    }

    private var lastShown: SCWindow? { windows.first { $0.windowID == last } }

    /// Shows the window the presenter is working in, from any app. From this app it is the window right behind it.
    /// An app that runs a slide show always gives the slide show.
    private func presentFrontWindow() {
        let app = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return }
        func isFront(_ window: [String: Any]) -> Bool { window["kCGWindowOwnerPID"] as? pid_t == app }
        let order = (all.filter(isFront) + all.filter { !isFront($0) }).compactMap { $0["kCGWindowNumber"] as? CGWindowID }
        Task {
            await reload()
            let slides = windows.first { isSlideShow($0) && $0.owningApplication?.processID == app }
            if let window = slides ?? order.lazy.compactMap({ id in self.windows.first { $0.windowID == id } }).first {
                present(window)
            } else {
                NSSound.beep()
            }
        }
    }

    @objc private func stop() {
        if presenting { togglePresent() }
        if !control.isVisible { openControl() }
    }

    @objc private func flipBlack() { if presenting { blackButton.performClick(nil) } }
    @objc private func flipFreeze() { if presenting { freezeButton.performClick(nil) } }

    @objc private func openControl() {
        control.deminiaturize(nil)
        control.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowDidBecomeKey(_ notification: Notification) { remote.orderOut(nil) }
    func windowDidResignKey(_ notification: Notification) { if presenting { remote.appear() } }

    @objc private func togglePresent() {
        if !presenting {
            if let window = lastShown { present(window) }
            return
        }
        presenting = false
        shown = nil
        wholeScreen = false
        capture?.stop()
        capture = nil
        audience.orderOut(nil)
        awake.map(ProcessInfo.processInfo.endActivity)
        awake = nil
        update()
    }

    private func stream(_ start: @escaping (Capture) async throws -> Void) {
        capture?.stop()
        freezeButton.state = .off
        let capture = Capture(layers: [audience.picture])
        self.capture = capture
        capture.onStop = { [weak self] in self?.lost() }
        Task {
            do { try await start(capture) } catch { if self.capture === capture { lost() } }
        }
    }

    /// The capture does not always end when the window is closed.
    private func checkShown() {
        if let shown, !isOpen(shown, app: shownApp) {
            capture?.stop()
            lost()
        }
    }

    private func lost() {
        shown = nil
        wholeScreen = false
        capture = nil
        audience.picture.contents = nil
        update()
        status.stringValue = "That window was closed. The projector is black: click another window."
    }

    @objc private func toggleBlack() { audience.picture.isHidden = blackButton.state == .on }
    @objc private func toggleFreeze() { capture?.frozen = freezeButton.state == .on }
    @objc private func toggleFlip() { audience.flipped = flipButton.state == .on }

    private func key(_ event: NSEvent) -> Bool {
        guard event.window === control, event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
              !(control.firstResponder is NSText), let pressed = event.charactersIgnoringModifiers?.lowercased() else { return false }
        if let number = Int(pressed), number >= 1, number <= listed.count { present(listed[number - 1]); return true }
        guard presenting else { return false }
        switch pressed {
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
        screenMenu.selectItem(withTag: Int(target ?? 0))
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
        let capture = Capture(layers: [previewView.layer!, remote.picture.layer!])
        capture.onStop = { [weak self] in self?.previewed = nil }
        preview = capture
        try? await capture.start(screen: display, without: [], framesPerSecond: 15)
    }

    // MARK: The control window

    private func update() {
        presentButton.state = presenting ? .on : .off
        presentButton.isEnabled = presenting || lastShown != nil
        blackButton.isEnabled = presenting
        freezeButton.isEnabled = presenting && (shown != nil || wholeScreen)
        screenButton.state = wholeScreen ? .on : .off
        refreshCards()
        if !presenting { remote.orderOut(nil) } else if !control.isKeyWindow { remote.appear() }
        if presenting, targetScreen == nil {
            status.stringValue = "The projector is disconnected. The picture returns when you connect it."
        } else if wholeScreen {
            status.stringValue = "Careful: the audience sees everything on this Mac, also notes, notifications and Mission Control."
        } else if presenting, shown != nil {
            status.stringValue = "The audience sees only this window. Mission Control and notifications stay on this Mac."
        } else if presenting {
            status.stringValue = "The projector is black: click a window to show it."
        } else {
            status.stringValue = target == nil ? "No projector connected. Click a window to try it on a practice projector." : "Click a window to show it on the projector."
        }
    }

    private func buildControl() {
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = .init(width: 262, height: 200)
        layout.minimumInteritemSpacing = 8
        layout.minimumLineSpacing = 8
        grid.collectionViewLayout = layout
        grid.register(Card.self, forItemWithIdentifier: Card.id)
        grid.dataSource = self
        grid.delegate = self
        grid.isSelectable = true
        grid.backgroundColors = [.clear]
        grid.setAccessibilityLabel("Windows")
        let scroll = NSScrollView()
        scroll.documentView = grid
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        search.placeholderString = "Search windows"
        search.delegate = self

        previewView.wantsLayer = true
        previewView.layer!.backgroundColor = NSColor.black.cgColor
        previewView.layer!.contentsGravity = .resizeAspect
        previewView.layer!.cornerRadius = 6
        previewView.layer!.masksToBounds = true
        previewView.setAccessibilityLabel("What the audience sees")

        for (button, action, help) in [(presentButton, #selector(togglePresent), "Open or close the projector view (Esc closes)"),
                                       (blackButton, #selector(toggleBlack), "Black screen for a moment (B)"),
                                       (freezeButton, #selector(toggleFreeze), "Hold the current picture (F)"),
                                       (screenButton, #selector(presentWholeScreen), "Everything on this Mac, not just one window (Control-Option-S)"),
                                       (flipButton, #selector(toggleFlip), "Mirror left and right")] {
            button.setButtonType(.pushOnPushOff)
            button.bezelStyle = .rounded
            button.controlSize = .large
            button.target = self
            button.action = action
            button.toolTip = help
        }
        screenMenu.controlSize = .large
        screenMenu.target = self
        screenMenu.action = #selector(chooseScreen)
        status.textColor = .secondaryLabelColor
        let title = NSTextField(labelWithString: "What the audience sees")
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)

        control = NSWindow(contentRect: .init(x: 0, y: 0, width: 880, height: 560), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        control.title = "Window Presenter"
        control.isReleasedWhenClosed = false
        control.delegate = self
        control.contentMinSize = .init(width: 610, height: 420)
        let root = control.contentView!
        let bar = NSStackView(views: [screenMenu, presentButton, blackButton, freezeButton, flipButton])
        for part in [search, title, previewView, status, screenButton, scroll, bar] {
            part.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(part)
        }
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            search.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 8),
            search.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            title.centerYAnchor.constraint(equalTo: search.centerYAnchor),
            previewView.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 14),
            previewView.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            previewView.widthAnchor.constraint(equalToConstant: 272),
            previewView.heightAnchor.constraint(equalToConstant: 153),
            status.topAnchor.constraint(equalTo: previewView.bottomAnchor, constant: 10),
            status.leadingAnchor.constraint(equalTo: previewView.leadingAnchor),
            status.widthAnchor.constraint(equalTo: previewView.widthAnchor),
            screenButton.leadingAnchor.constraint(equalTo: previewView.leadingAnchor),
            screenButton.widthAnchor.constraint(equalTo: previewView.widthAnchor),
            screenButton.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: previewView.trailingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            scroll.bottomAnchor.constraint(equalTo: bar.topAnchor, constant: -10),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            bar.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
            screenMenu.widthAnchor.constraint(equalToConstant: 272),
        ])
        control.initialFirstResponder = grid
        control.center()
        control.makeKeyAndOrderFront(nil)
        NSApp.activate()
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
