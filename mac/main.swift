import AppKit
import Carbon.HIToolbox
import ScreenCaptureKit

/// Something that can be put on the projector.
enum Source: Equatable {
    case window(CGWindowID)
    case desktop(Desktop)
    /// A screen of this Mac with everything on it, whatever desktop is open.
    case screen(CGDirectDisplayID)
}

@MainActor
final class Presenter: NSObject, NSApplicationDelegate, NSCollectionViewDataSource, NSCollectionViewDelegate, NSSearchFieldDelegate, NSWindowDelegate {
    private var windows: [SCWindow] = []
    private var pictures: [CGWindowID: CGImage] = [:]
    private var picturesTaken = Date.distantPast
    private var presenting = false
    private var shown: Source?
    /// Picked while nothing is shared. The audience sees it after Present now.
    private var chosen: Source?
    private var shownApp: pid_t?
    private var shownName = ""
    /// The windows of the shared desktop that are captured now.
    private var captured: Set<CGWindowID> = []
    private var away = false
    private var lostScreen = false
    private var desktops: [Desktop] = []
    private var desktopPictures: [UInt64: CGImage] = [:]
    private var screenPictures: [CGDirectDisplayID: CGImage] = [:]
    private var watch: Timer?
    /// Windows shown before, oldest first. They stay at the front of the list so their numbers do not change.
    private var history: [CGWindowID] = []
    private var practice: PracticeScreen?
    /// The presenter asked for the practice projector, so a real one does not replace it.
    private var practiceChosen = false
    private var target: CGDirectDisplayID?
    private var previewed: CGDirectDisplayID?
    private var awake: NSObjectProtocol?

    private let audience = AudienceWindow()
    private let outline = Outline()
    private lazy var picker = Picker { [weak self] in self?.picked($0) }
    private var capture: Capture?
    private var preview: Capture?

    private let grid = NSCollectionView()
    private let search = NSSearchField()
    private let screenMenu = NSPopUpButton()
    private let tabs = NSSegmentedControl(labels: ["Windows", "Screens"], trackingMode: .selectOne, target: nil, action: nil)
    private lazy var stopButton = PillButton("Stop sharing", colour: .systemRed, size: 13, target: self, action: #selector(stop))
    private lazy var presentButton = PillButton("Present now", colour: .systemBlue, size: 13, target: self, action: #selector(presentChosen))
    private let pickButton = NSButton(title: "Pick on screen…", target: nil, action: nil)
    private let panelBox = NSButton(checkboxWithTitle: "Small panel while sharing", target: nil, action: nil)
    private let blackButton = NSButton(title: "Black", target: nil, action: nil)
    private let freezeButton = NSButton(title: "Freeze", target: nil, action: nil)
    private let flipButton = NSButton(title: "Flip", target: nil, action: nil)
    private let banner = NSView()
    private let light = NSView()
    private let headline = NSTextField(labelWithString: "")
    private let status = NSTextField(labelWithString: "")
    private let idle = NSTextField(labelWithString: "Not sharing")
    private let previewView = NSView()
    private var control: NSWindow!
    private lazy var remote = Remote(buttons: [
        NSButton(title: "Black", target: self, action: #selector(flipBlack)),
        NSButton(title: "Freeze", target: self, action: #selector(flipFreeze)),
        PillButton("Stop", colour: .systemRed, size: 11, target: self, action: #selector(stopFromPanel)),
        NSButton(title: "Change", target: self, action: #selector(openControl)),
    ], onClose: { [weak self] in self?.panelBox.performClick(nil) })

    // MARK: Start

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        buildControl()
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] in self?.key($0) == true ? nil : $0 }
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
        Shortcuts.add(kVK_ANSI_P) { [weak self] in self?.presentFrontWindow() }
        Shortcuts.add(kVK_ANSI_S) { [weak self] in NSScreen.own.map { self?.presentFresh(.screen($0.displayID)) } }
        Shortcuts.add(kVK_ANSI_D) { [weak self] in self?.presentThisDesktop() }
        Shortcuts.add(kVK_ANSI_B) { [weak self] in self?.flipBlack() }
        Shortcuts.add(kVK_ANSI_F) { [weak self] in self?.flipFreeze() }
        let arguments = CommandLine.arguments
        if arguments.contains("--practice") {
            practiceChosen = true
            usePractice()
        }
        screensChanged()
        Task {
            await reload()
            defer { Task { await takePictures() } }
            if let i = arguments.firstIndex(of: "--show"), i + 1 < arguments.count,
               let window = windows.first(where: { name($0).contains(arguments[i + 1]) }) { present(.window(window.windowID)) }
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

    /// The small panel keeps the keyboard after it was dragged, and would stay in front of the main window.
    func applicationDidBecomeActive(_ notification: Notification) {
        if control.isVisible, remote.isKeyWindow { control.makeKeyAndOrderFront(nil) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        openControl()
        return true
    }

    // MARK: The list of windows

    private func reload() async {
        guard CGPreflightScreenCaptureAccess() else { return }
        let open = Desktop.all
        if open != desktops {
            desktops = open
            grid.reloadData()
        }
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else { return }
        let own = ProcessInfo.processInfo.processIdentifier
        var notes: CGWindowID?
        if case .window(let id) = shown, id != confirmed, content.windows.contains(where: { $0.windowID == id && showsNotes($0) }) {
            notes = id
            capture?.stop()
            lost()
        }
        let found = content.windows.filter { window in
            guard let app = window.owningApplication, app.processID != own, let title = window.title, !title.isEmpty else { return false }
            return window.frame.width >= 200 && window.frame.height >= 150 && isOpen(window.windowID, app: app.processID)
                && NSRunningApplication(processIdentifier: app.processID)?.activationPolicy == .regular
        }.sorted { (rank($0), name($0), $0.windowID) < (rank($1), name($1), $1.windowID) }
        guard found.map(\.windowID) != windows.map(\.windowID) || found.map(\.title) != windows.map(\.title) else { return }
        let before = Set(windows.filter(isSlideShow).map(\.windowID))
        windows = found
        grid.reloadData()
        update()
        // A slide show that starts during a presentation is what the audience came for.
        if presenting, let slides = windows.first(where: { isSlideShow($0) && !before.contains($0.windowID) }) { present(.window(slides.windowID)) } else if let notes { warn(notes) }
    }

    /// Small pictures for the cards, taken again every few seconds.
    private func takePictures() async {
        guard Date().timeIntervalSince(picturesTaken) > 5 || windows.contains(where: { pictures[$0.windowID] == nil }) else { return }
        picturesTaken = Date()
        for window in windows {
            guard let image = await picture(of: window, width: 480) else { continue }
            pictures[window.windowID] = image
            refreshCards()
        }
        pictures = pictures.filter { id, _ in windows.contains { $0.windowID == id } }
        if let content = try? await SCShareableContent.current {
            for screen in content.displays where sources.contains(where: { $0.displayID == screen.displayID }) {
                let configuration = SCStreamConfiguration()
                configuration.width = 480
                configuration.height = 480 * screen.height / max(screen.width, 1)
                let filter = SCContentFilter(display: screen, excludingApplications: ownApp(content), exceptingWindows: [])
                screenPictures[screen.displayID] = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
            }
        }
        for desktop in desktops { desktopPictures[desktop.id] = desktop.draw(windows, pictures: pictures, width: 480) }
        refreshCards()
    }

    private func picture(of window: SCWindow, width: CGFloat) async -> CGImage? {
        let filter = SCContentFilter(desktopIndependentWindow: window), configuration = SCStreamConfiguration()
        let zoom = min(CGFloat(filter.pointPixelScale), width / max(window.frame.width, 1))
        configuration.width = Int(window.frame.width * zoom)
        configuration.height = Int(window.frame.height * zoom)
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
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

    /// False for a minimized window, one on a desktop or in a full-screen Space that is not open now, and one that lies
    /// completely under another window.
    private func isInSight(_ id: CGWindowID) -> Bool {
        func bounds(_ window: [String: Any]) -> CGRect { (window["kCGWindowBounds"] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } ?? .zero }
        guard let window = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first,
              window["kCGWindowIsOnscreen"] as? Bool == true else { return false }
        let above = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow], id) as? [[String: Any]] ?? []
        return !above.contains {
            $0["kCGWindowLayer"] as? Int == 0 && $0["kCGWindowAlpha"] as? Double == 1
                && $0["kCGWindowOwnerPID"] as? pid_t != ProcessInfo.processInfo.processIdentifier && bounds($0).contains(bounds(window))
        }
    }

    /// Browsers stop drawing a window that nobody can see, unlike PowerPoint and Keynote.
    private func isBrowser(_ app: pid_t?) -> Bool {
        guard let id = app.flatMap(NSRunningApplication.init(processIdentifier:))?.bundleIdentifier else { return false }
        return browsers.contains(id)
    }
    private lazy var browsers = Set(NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!).compactMap { Bundle(url: $0)?.bundleIdentifier })

    private func name(_ window: SCWindow) -> String { "\(window.owningApplication?.applicationName ?? ""): \(window.title ?? "")" }

    /// Windows shown before come first, then slide shows, then the rest, and speaker notes last.
    private func rank(_ window: SCWindow) -> Int {
        history.firstIndex(of: window.windowID) ?? history.count + (isSlideShow(window) ? 0 : showsNotes(window) ? 2 : 1)
    }

    /// PowerPoint's Presenter View holds the speaker notes, which the audience should not see by accident.
    private func showsNotes(_ window: SCWindow) -> Bool { window.title?.contains("Presenter View") == true }

    /// Only PowerPoint's own, not a web page about slide shows. The test's window comes from a program without a bundle.
    private func isSlideShow(_ window: SCWindow) -> Bool {
        window.title?.contains("Slide Show") == true && ["com.microsoft.Powerpoint", ""].contains(window.owningApplication?.bundleIdentifier ?? "")
    }

    /// The cards of the chosen tab that match the search field.
    private var listed: [Source] {
        let all: [Source] = tabs.selectedSegment == 0 ? windows.map { .window($0.windowID) } : sources.map { .screen($0.displayID) } + desktops.map { .desktop($0) }
        let text = search.stringValue
        return text.isEmpty ? all : all.filter { name($0).localizedCaseInsensitiveContains(text) }
    }

    /// Every screen except the projector itself.
    private var sources: [NSScreen] { NSScreen.screens.filter { $0.displayID != target && $0.displayID != practice?.displayID } }

    private func name(_ source: Source) -> String {
        switch source {
        case .window(let id): window(id).map(name) ?? ""
        case .desktop(let desktop): desktop.name + (desktop.id == Desktop.current ? " (you are here)" : "")
        case .screen(let id): "Whole screen: " + (NSScreen.screens.first { $0.displayID == id }?.localizedName ?? "")
        }
    }

    private func window(_ id: CGWindowID) -> SCWindow? { windows.first { $0.windowID == id } }

    func controlTextDidChange(_ notification: Notification) { grid.reloadData() }

    @objc private func changeTab() {
        search.stringValue = ""
        search.placeholderString = tabs.selectedSegment == 0 ? "Search windows" : "Search screens"
        grid.reloadData()
        update()
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { listed.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt path: IndexPath) -> NSCollectionViewItem {
        let card = collectionView.makeItem(withIdentifier: Card.id, for: path) as! Card
        fill(card, listed[path.item], key: path.item + 1)
        return card
    }

    private func fill(_ card: Card, _ source: Source, key: Int) {
        let icon: NSImage?, picture: CGImage?
        switch source {
        case .window(let id):
            icon = window(id)?.owningApplication.flatMap { NSRunningApplication(processIdentifier: $0.processID)?.icon }
            picture = pictures[id]
        case .desktop(let desktop):
            icon = NSImage(systemSymbolName: "menubar.dock.rectangle", accessibilityDescription: nil)
            picture = desktopPictures[desktop.id]
        case .screen(let id):
            icon = NSImage(systemSymbolName: "display", accessibilityDescription: nil)
            picture = screenPictures[id]
        }
        card.fill(name: name(source), key: key, icon: icon, picture: picture, mark: source == shown ? .live : source == chosen && !presenting ? .chosen : .none)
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
        choose(listed[path.item])
    }

    /// A click never starts sharing by itself. Once the audience is watching, it switches at once.
    private func choose(_ source: Source) {
        if presenting { return present(source) }
        chosen = source
        update()
    }

    @objc private func presentChosen() { if !presenting, let chosen { present(chosen) } }

    // MARK: Picking on the screen itself

    @objc private func pickOnScreen() {
        guard !picker.isOpen else { return }
        picker.open()
        hideControl(true)
    }

    /// The window would cover what the presenter wants to point at, so it waits outside the screens. When it is closed or
    /// left out of the picker instead, another app gets the keyboard, and Esc no longer cancels.
    private func hideControl(_ hidden: Bool) {
        control.alphaValue = hidden ? 0 : 1 // macOS keeps a corner of it on the screen
        control.ignoresMouseEvents = hidden
        if hidden {
            home = control.frame
            control.setFrameOrigin(.init(x: -9000, y: -9000))
        } else {
            control.setFrame(home, display: true)
        }
    }
    private var home = NSRect.zero

    /// The click on "Share This Window" already was the "present now", so this shows it at once.
    private func picked(_ source: Source?) {
        hideControl(false)
        guard let source else { return openControl() }
        Task {
            await reload()
            guard isThere(source) else {
                NSSound.beep()
                return openControl()
            }
            present(source)
            if control.attachedSheet == nil { control.orderBack(nil) }
            showRemote()
        }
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
        watch = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
    }

    /// Shows something on the projector, opening the projector view first if needed.
    private func present(_ source: Source) {
        if case .window(let id) = source, id != confirmed, window(id).map(showsNotes) == true { return warn(id) }
        if source != confirmed.map({ .window($0) }) { confirmed = nil }
        control.attachedSheet.map { control.endSheet($0) } // the question is no longer about what is shown
        openProjector()
        guard source != shown else { return update() }
        shown = source
        shownApp = nil
        away = false
        switch source {
        case .window(let id):
            guard let window = window(id) else { return lost() }
            shownApp = window.owningApplication?.processID
            shownName = name(window)
            if !history.contains(id) { history.append(id) }
            // The pointer is already visible when the window itself is on the projector.
            let onTarget = target.map { CGDisplayBounds($0).intersects(window.frame) } ?? false
            stream { try await $0.start(window: window, cursor: !onTarget) }
        case .desktop(let desktop):
            shownName = desktop.name
            if desktop.id == Desktop.current { streamDesktop() } else { showStill(desktop) }
        case .screen(let id):
            shownName = NSScreen.screens.first { $0.displayID == id }?.localizedName ?? ""
            stream {
                let (content, screen) = try await self.display(id)
                try await $0.start(screen: screen, without: self.ownApp(content), framesPerSecond: 60)
            }
        }
        look()
        update()
    }

    private func warn(_ id: CGWindowID) {
        guard control.attachedSheet == nil else { return }
        openControl()
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Show your speaker notes?"
        alert.informativeText = "This is a Presenter View. The audience would see your notes and the next slide. To keep them private, share the full-screen slide show instead."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Show anyway")
        alert.beginSheetModal(for: control) { [weak self] answer in
            guard let self, answer == .alertSecondButtonReturn else { return }
            confirmed = id
            present(.window(id))
        }
    }
    /// The Presenter View that the presenter wants to show. Asked again after something else was shown.
    private var confirmed: CGWindowID?

    private func presentThisDesktop() {
        if let desktop = Desktop.all.first(where: { $0.id == Desktop.current }) { presentFresh(.desktop(desktop)) } else { NSSound.beep() }
    }

    /// The list may be old while the app is covered. A slide show in it that has been running for a while is not a new one.
    private func presentFresh(_ source: Source) {
        Task {
            await reload()
            present(source)
        }
    }

    private func display(_ id: CGDirectDisplayID?) async throws -> (SCShareableContent, SCDisplay) {
        let content = try await SCShareableContent.current
        guard let screen = content.displays.first(where: { $0.displayID == id }) else { throw CocoaError(.fileNoSuchFile) }
        return (content, screen)
    }

    private func ownApp(_ content: SCShareableContent) -> [SCRunningApplication] {
        content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
    }

    private func streamDesktop() {
        captured = Desktop.shareable
        let wanted = captured
        stream {
            let (content, screen) = try await self.display(NSScreen.own?.displayID)
            try await $0.start(screen: screen, only: content.windows.filter { wanted.contains($0.windowID) })
        }
    }

    /// A desktop that is not open cannot be streamed. The audience gets a picture of it until the presenter goes there.
    private func showStill(_ desktop: Desktop) {
        capture?.stop()
        capture = nil
        audience.picture.contents = nil
        away = true
        let here = windows.filter { desktop.has($0.windowID) }
        Task {
            var sharp: [CGWindowID: CGImage] = [:]
            for window in here { sharp[window.windowID] = await picture(of: window, width: 1920) }
            guard shown == .desktop(desktop), capture == nil else { return }
            audience.picture.contentsRect = .init(x: 0, y: 0, width: 1, height: 1)
            audience.picture.contents = desktop.draw(here, pictures: sharp, width: 1920)
        }
    }

    /// Ten times a second while presenting: moves the green frame, and keeps a shared desktop to itself.
    private func look() {
        switch shown {
        case .window(let id):
            outline.surround(id, projector: target)
            let asleep = isBrowser(shownApp) && !isInSight(id)
            if asleep != away {
                away = asleep
                update()
            }
        case .screen(let id): outline.surround(screen: id)
        case nil: outline.orderOut(nil)
        case .desktop(let desktop):
            let elsewhere = desktop.id != Desktop.current
            if elsewhere { outline.orderOut(nil) } else { outline.surround(screen: NSScreen.own?.displayID) }
            if elsewhere != away {
                away = elsewhere
                if capture == nil, !elsewhere { streamDesktop() }
                update()
            }
            let hidden = elsewhere || Desktop.missionControlIsOpen
            capture?.held = hidden
            guard !hidden, let capture else { return }
            let wanted = Desktop.shareable
            guard wanted != captured else { return }
            captured = wanted
            Task {
                guard let (content, screen) = try? await display(NSScreen.own?.displayID), captured == wanted else { return }
                await capture.change(screen: screen, only: content.windows.filter { wanted.contains($0.windowID) })
            }
        }
    }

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
                present(.window(window.windowID))
            } else {
                NSSound.beep()
            }
        }
    }

    @objc private func stop() {
        guard presenting else { return }
        presenting = false
        chosen = shown ?? chosen
        shown = nil
        confirmed = nil
        capture?.stop()
        capture = nil
        watch?.invalidate()
        outline.orderOut(nil)
        audience.orderOut(nil)
        awake.map(ProcessInfo.processInfo.endActivity)
        awake = nil
        screensChanged()
    }

    /// Stopping from the small panel brings the window back, which also shows that it has stopped.
    @objc private func stopFromPanel() {
        stop()
        picker.finish(nil)
        openControl()
    }

    @objc private func flipBlack() { if presenting { blackButton.performClick(nil) } }
    @objc private func flipFreeze() { if presenting { freezeButton.performClick(nil) } }

    @objc private func openControl() {
        if picker.isOpen { return picker.finish(nil) } // comes back here
        control.deminiaturize(nil)
        control.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowDidBecomeKey(_ notification: Notification) { remote.orderOut(nil) }
    func windowDidResignKey(_ notification: Notification) { showRemote() }

    private func showRemote() {
        if presenting, panelBox.state == .on, !control.isKeyWindow, !picker.isOpen { remote.appear(avoiding: target) } else { remote.orderOut(nil) }
    }

    @objc private func togglePanel() {
        UserDefaults.standard.set(panelBox.state == .off, forKey: "noPanel")
        showRemote()
    }

    private func stream(_ start: @escaping (Capture) async throws -> Void) {
        capture?.stop()
        freezeButton.state = .off
        let capture = Capture(layers: [audience.picture])
        self.capture = capture
        capture.onStop = { [weak self] byPresenter in
            if byPresenter { self?.stopFromPanel() } else { self?.lost() }
        }
        Task {
            do { try await start(capture) } catch { if self.capture === capture { lost() } }
        }
    }

    /// The capture does not always end when the window is closed.
    private func checkShown() {
        if case .window(let id) = shown, !isOpen(id, app: shownApp) {
            capture?.stop()
            lost()
        }
    }

    private func lost() {
        if case .window = shown { lostScreen = false } else { lostScreen = true }
        shown = nil
        capture = nil
        audience.picture.contents = nil
        outline.orderOut(nil)
        update()
    }

    @objc private func toggleBlack() {
        audience.picture.isHidden = blackButton.state == .on
        update()
    }
    @objc private func toggleFreeze() {
        capture?.frozen = freezeButton.state == .on
        update()
    }
    @objc private func toggleFlip() { audience.flipped = flipButton.state == .on }

    private func key(_ event: NSEvent) -> Bool {
        if picker.isOpen || event.timestamp < picker.closed { return true } // the Esc that closes the picker must not stop sharing
        guard event.window === control, event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
              !(control.firstResponder is NSText), let pressed = event.charactersIgnoringModifiers?.lowercased() else { return false }
        if let number = Int(pressed), number >= 1, number <= listed.count { choose(listed[number - 1]); return true }
        guard presenting else {
            if pressed == "\r", chosen != nil { presentChosen(); return true }
            return false
        }
        switch pressed {
        case "\u{1b}": stop()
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
    }

    @objc private func chooseScreen() {
        let id = CGDirectDisplayID(screenMenu.selectedTag())
        practiceChosen = id == 0 || id == practice?.displayID
        if id == 0 { usePractice() } else {
            target = id
            if id != practice?.displayID { practice = nil }
        }
        screensChanged()
    }

    @objc private func screensChanged() {
        let screens = NSScreen.external
        // Trying it out ends when a real projector is connected, but never in the middle of sharing.
        if !presenting, !practiceChosen, target == practice?.displayID, screens.contains(where: { $0.displayID != target }) {
            practice = nil
            target = nil
        }
        let connected = target.map { id in screens.contains { $0.displayID == id } } ?? false
        if !connected, target == nil || target != practice?.displayID { target = screens.first { $0.displayID != practice?.displayID }?.displayID ?? target }
        screenMenu.removeAllItems()
        for screen in screens where screen.displayID != practice?.displayID {
            screenMenu.addItem(withTitle: screen.localizedName)
            screenMenu.lastItem!.tag = Int(screen.displayID)
        }
        screenMenu.addItem(withTitle: "Try without a projector")
        screenMenu.lastItem!.tag = Int(practice?.displayID ?? 0)
        screenMenu.selectItem(withTag: Int(target ?? 0))
        place()
        grid.reloadData()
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
        capture.onStop = { [weak self] _ in self?.previewed = nil }
        preview = capture
        try? await capture.start(screen: display, without: [], framesPerSecond: 15)
    }

    // MARK: The control window

    private func isThere(_ source: Source) -> Bool {
        switch source {
        case .window(let id): window(id) != nil
        case .screen(let id): sources.contains { $0.displayID == id }
        case .desktop(let desktop): desktops.contains { $0.id == desktop.id }
        }
    }

    private func update() {
        if let it = chosen, !isThere(it) { chosen = nil }
        blackButton.isEnabled = presenting
        freezeButton.isEnabled = presenting && capture != nil
        stopButton.isHidden = !presenting
        presentButton.isHidden = presenting
        presentButton.isEnabled = chosen != nil && CGPreflightScreenCaptureAccess()
        idle.isHidden = presenting
        previewView.layer!.opacity = presenting ? 1 : 0.25
        refreshCards()
        showRemote()
        let (colour, title, detail) = state
        light.layer!.backgroundColor = colour.cgColor
        banner.layer!.backgroundColor = colour.withAlphaComponent(presenting || chosen != nil ? 0.22 : 0.12).cgColor
        headline.stringValue = title
        status.stringValue = detail
        status.toolTip = detail
    }

    /// One line that always tells whether the audience sees something, and one that tells what to do or expect.
    private var state: (NSColor, String, String) {
        let thing = tabs.selectedSegment == 0 ? "window" : "screen"
        if !CGPreflightScreenCaptureAccess() {
            return (.systemOrange, "Permission needed", "Allow Window Presenter in System Settings → Privacy & Security → Screen Recording, then open it again.")
        }
        guard presenting else {
            let place = target == nil ? " No projector is connected, so this is only a try." : ""
            guard let chosen else { return (.systemGray, "Not sharing", "Choose a \(thing), then press Present now." + place) }
            return (.systemBlue, "Ready: \(name(chosen))", "The audience sees nothing yet. Press Present now." + place)
        }
        if target == nil { return (.systemOrange, "No projector", "This macOS version cannot make a practice projector. Connect HDMI.") }
        if targetScreen == nil { return (.systemOrange, "The projector is disconnected", "The picture returns when you connect it.") }
        guard let shown else { return (.systemOrange, "That \(lostScreen ? "screen is gone" : "window was closed")", "The projector is black. Click another \(thing).") }
        if blackButton.state == .on { return (.systemOrange, "The projector is black", "Press Black again to go on with \(shownName).") }
        if freezeButton.state == .on { return (.systemOrange, "Frozen: \(shownName)", "The audience sees a still picture. Press Freeze again to go on.") }
        if case .window = shown, away {
            return (.systemOrange, "\(shownName) stands still", "A browser stops drawing a window that is covered or on another desktop. Drag it to the projector screen, and it goes on.")
        }
        if target == practice?.displayID {
            let real = NSScreen.external.contains { $0.displayID != target }
            return (.systemBlue, "Trying it out: \(shownName)", real ? "Your projector is not used. Choose it in the menu on the left." : "No projector is connected, so nobody sees this.")
        }
        switch shown {
        case .window: return (.systemGreen, "Sharing \(shownName)", "The audience sees only this window. Click another one to switch.")
        case .desktop where away: return (.systemOrange, "\(shownName) is paused", "You are on another desktop. The audience keeps a still picture of \(shownName).")
        case .desktop: return (.systemGreen, "Sharing \(shownName)", "Your other desktops, Mission Control and notifications stay hidden.")
        case .screen: return (.systemGreen, "Sharing the whole screen: \(shownName)", "Careful: the audience sees everything on it, also your notes and notifications.")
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

        for (button, action, help) in [(blackButton, #selector(toggleBlack), "Black screen for a moment (B)"),
                                       (freezeButton, #selector(toggleFreeze), "Hold the current picture (F)"),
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
        pickButton.controlSize = .large
        pickButton.bezelStyle = .rounded
        pickButton.target = self
        pickButton.action = #selector(pickOnScreen)
        pickButton.toolTip = "Point at it on the screen itself, like in Zoom or Teams"
        pickButton.isHidden = !Picker.works
        tabs.selectedSegment = 0
        tabs.controlSize = .large
        tabs.target = self
        tabs.action = #selector(changeTab)
        stopButton.toolTip = "Close the projector view (Esc)"
        presentButton.toolTip = "Show it to the audience (Return)"
        panelBox.state = UserDefaults.standard.bool(forKey: "noPanel") ? .off : .on
        panelBox.target = self
        panelBox.action = #selector(togglePanel)
        panelBox.toolTip = "Shows what the audience sees while you work in other apps. Drag it anywhere."
        for view in [banner, light] { view.wantsLayer = true }
        banner.layer!.cornerRadius = 10
        light.layer!.cornerRadius = 6
        headline.font = .boldSystemFont(ofSize: 15)
        status.textColor = .secondaryLabelColor
        for label in [headline, status] {
            label.lineBreakMode = .byTruncatingTail
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        idle.font = .boldSystemFont(ofSize: 17)
        let title = NSTextField(labelWithString: "What the audience sees")
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)

        control = NSWindow(contentRect: .init(x: 0, y: 0, width: 880, height: 560), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        control.title = "Window Presenter"
        control.isReleasedWhenClosed = false
        control.delegate = self
        control.contentMinSize = .init(width: 760, height: 420)
        let root = control.contentView!
        let buttons = NSStackView(views: [blackButton, freezeButton, flipButton])
        buttons.distribution = .fillEqually
        for part in [light, headline, status, stopButton, presentButton] {
            part.translatesAutoresizingMaskIntoConstraints = false
            banner.addSubview(part)
        }
        for part in [banner, title, previewView, idle, screenMenu, panelBox, buttons, tabs, pickButton, search, scroll] {
            part.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(part)
        }
        NSLayoutConstraint.activate([
            banner.topAnchor.constraint(equalTo: root.topAnchor, constant: 12),
            banner.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            banner.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            banner.heightAnchor.constraint(equalToConstant: 58),
            light.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 16),
            light.centerYAnchor.constraint(equalTo: headline.centerYAnchor),
            light.widthAnchor.constraint(equalToConstant: 12),
            light.heightAnchor.constraint(equalToConstant: 12),
            headline.leadingAnchor.constraint(equalTo: light.trailingAnchor, constant: 10),
            headline.topAnchor.constraint(equalTo: banner.topAnchor, constant: 10),
            headline.trailingAnchor.constraint(lessThanOrEqualTo: stopButton.leadingAnchor, constant: -12),
            presentButton.trailingAnchor.constraint(equalTo: stopButton.trailingAnchor),
            presentButton.centerYAnchor.constraint(equalTo: stopButton.centerYAnchor),
            status.leadingAnchor.constraint(equalTo: headline.leadingAnchor),
            status.topAnchor.constraint(equalTo: headline.bottomAnchor, constant: 3),
            status.trailingAnchor.constraint(lessThanOrEqualTo: stopButton.leadingAnchor, constant: -12),
            stopButton.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -14),
            stopButton.centerYAnchor.constraint(equalTo: banner.centerYAnchor),
            tabs.topAnchor.constraint(equalTo: banner.bottomAnchor, constant: 14),
            tabs.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: 8),
            search.centerYAnchor.constraint(equalTo: tabs.centerYAnchor),
            pickButton.centerYAnchor.constraint(equalTo: tabs.centerYAnchor),
            pickButton.leadingAnchor.constraint(equalTo: tabs.trailingAnchor, constant: 12),
            search.leadingAnchor.constraint(equalTo: pickButton.trailingAnchor, constant: 12),
            search.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -22),
            title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            title.centerYAnchor.constraint(equalTo: tabs.centerYAnchor),
            previewView.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 14),
            previewView.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            previewView.widthAnchor.constraint(equalToConstant: 272),
            previewView.heightAnchor.constraint(equalToConstant: 153),
            idle.centerXAnchor.constraint(equalTo: previewView.centerXAnchor),
            idle.centerYAnchor.constraint(equalTo: previewView.centerYAnchor),
            buttons.topAnchor.constraint(equalTo: previewView.bottomAnchor, constant: 12),
            buttons.leadingAnchor.constraint(equalTo: previewView.leadingAnchor),
            buttons.widthAnchor.constraint(equalTo: previewView.widthAnchor),
            screenMenu.topAnchor.constraint(equalTo: buttons.bottomAnchor, constant: 12),
            screenMenu.leadingAnchor.constraint(equalTo: previewView.leadingAnchor),
            screenMenu.widthAnchor.constraint(equalTo: previewView.widthAnchor),
            panelBox.topAnchor.constraint(equalTo: screenMenu.bottomAnchor, constant: 12),
            panelBox.leadingAnchor.constraint(equalTo: previewView.leadingAnchor),
            scroll.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: previewView.trailingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            scroll.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8),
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
