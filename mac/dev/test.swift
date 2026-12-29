// Opens a red/blue test window, shows it with Window Presenter on a practice projector and checks what the audience sees.
// Run it with dev/test.sh. It takes about three minutes, presses a few shortcuts, opens Mission Control and switches desktops.
import AppKit

let presenter = CommandLine.arguments[1], pictures = CommandLine.arguments[2]
var window: NSWindow! = NSWindow(contentRect: .init(x: 80, y: 120, width: 640, height: 360), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
let counter = NSTextField(labelWithString: "0")
var failures = 0
let onGitHub = ProcessInfo.processInfo.environment["GITHUB_ACTIONS"] != nil

final class Halves: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).setFill()
        bounds.fill()
        NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1).setFill()
        NSRect(x: bounds.midX, y: 0, width: bounds.width / 2, height: bounds.height).fill()
    }
}

/// Opens the app the way a person does. Started from here, macOS would count its picker as the terminal's, and close it
/// whenever `screencapture` ends. GitHub's machines let only the terminal capture the screen, so there it has to be that way.
@MainActor func launch(_ arguments: [String]) async -> NSRunningApplication {
    if onGitHub {
        let process = run(presenter, arguments)
        await wait(2)
        return NSRunningApplication(processIdentifier: process.processIdentifier)!
    }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.arguments = arguments
    configuration.createsNewApplicationInstance = true
    let bundle = URL(fileURLWithPath: presenter).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return try! await NSWorkspace.shared.openApplication(at: bundle, configuration: configuration)
}

func run(_ path: String, _ arguments: [String]) -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    try! process.run()
    return process
}

func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }

/// Clicks the title bar, which makes this the front app the way a person does.
@MainActor func click(_ window: NSWindow) {
    let place = CGPoint(x: window.frame.midX, y: NSScreen.screens[0].frame.maxY - window.frame.maxY + 8)
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: place, mouseButton: .left)!.post(tap: .cghidEventTap)
    }
}

func press(_ key: CGKeyCode, _ flags: CGEventFlags = [.maskControl, .maskAlternate]) {
    // Esc in a terminal would stop whatever runs there.
    if key == 53, NSWorkspace.shared.frontmostApplication?.executableURL?.lastPathComponent != "WindowPresenter" {
        return check("Esc goes to Window Presenter", false, NSWorkspace.shared.frontmostApplication?.localizedName ?? "nothing in front")
    }
    for down in [true, false] {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down)!
        event.flags = key > 122 ? [flags, .maskSecondaryFn, .maskNumericPad] : flags // arrow keys carry two more
        event.post(tap: .cghidEventTap)
    }
    // Otherwise macOS goes on as if Control and Option were held, and a script app that starts now stops at a dialog.
    for modifier: CGKeyCode in [59, 58] {
        let release = CGEvent(keyboardEventSource: nil, virtualKey: modifier, keyDown: false)!
        release.flags = []
        release.post(tap: .cghidEventTap)
    }
}

func projector() -> NSScreen? { NSScreen.screens.first { $0.localizedName == "Practice projector" } }

func picture(_ name: String) async -> NSBitmapImageRep? {
    guard let screen = projector() else { return nil }
    let r = screen.frame, top = NSScreen.screens[0].frame.maxY - r.maxY
    let file = "\(pictures)/\(name).png"
    let main = run("/usr/sbin/screencapture", ["-x", "\(pictures)/\(name)-laptop.png"])
    run("/usr/sbin/screencapture", ["-x", "-R\(Int(r.minX)),\(Int(top)),\(Int(r.width)),\(Int(r.height))", file]).waitUntilExit()
    main.waitUntilExit()
    return NSBitmapImageRep(data: (try? Data(contentsOf: URL(fileURLWithPath: file))) ?? Data())
}

/// Colour at a place on the projector, given as a share of its width and height: r, b, k (black) or ? (anything else).
func colour(_ image: NSBitmapImageRep, _ x: Double, _ y: Double) -> Character {
    guard let c = image.colorAt(x: Int(x * Double(image.pixelsWide)), y: Int(y * Double(image.pixelsHigh)))?.usingColorSpace(.sRGB) else { return "?" }
    if c.redComponent > 0.8, c.blueComponent < 0.25 { return "r" }
    if c.blueComponent > 0.8, c.redComponent < 0.35 { return "b" }
    return max(c.redComponent, c.greenComponent, c.blueComponent) < 0.06 ? "k" : "?"
}

func check(_ name: String, _ good: Bool, _ detail: String = "") {
    if !good { failures += 1 }
    print(good ? "ok  " : "FAIL", name, detail)
    fflush(stdout)
}

func sees(_ name: String, _ expected: String, at points: [(Double, Double)]) async {
    let image = await picture(name)
    let got = image.map { i in String(points.map { colour(i, $0.0, $0.1) }) } ?? "no picture"
    check(name, got == expected, "expected \(expected), got \(got)")
}

func missionControlIsOpen() -> Bool {
    let height = NSScreen.screens[0].frame.height
    return (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]).contains {
        $0["kCGWindowOwnerName"] as? String == "Dock" && (18...19).contains($0["kCGWindowLayer"] as! Int)
            && ($0["kCGWindowBounds"] as! [String: Double])["Height"]! >= height
    }
}

func missionControl(_ open: Bool) async {
    if missionControlIsOpen() != open { run("/usr/bin/open", ["-a", "Mission Control"]).waitUntilExit() }
    await wait(2)
    check("Mission Control \(open ? "opens" : "closes")", missionControlIsOpen() == open)
}

func pickerIsOpen() -> Bool {
    (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]).contains {
        $0["kCGWindowOwnerName"] as? String == "Control Center" && $0["kCGWindowLayer"] as? Int == 499
    }
}

@MainActor func point(at window: NSWindow, click: Bool) async {
    let middle = CGPoint(x: window.frame.midX, y: NSScreen.screens[0].frame.maxY - window.frame.midY)
    for (type, pause) in [(CGEventType.mouseMoved, 1), (.leftMouseDown, 0.1), (.leftMouseUp, 2.5)] where click || type == .mouseMoved {
        CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: middle, mouseButton: .left)!.post(tap: .cghidEventTap)
        await wait(pause)
    }
}

/// macOS's own picker. It starts while the test window is shared, and ends that way.
@MainActor func picking(_ app: NSRunningApplication, _ whole: [(Double, Double)]) async {
    func shot(_ name: String) async -> Data? { await picture(name)?.representation(using: .png, properties: [:]) }
    func open(_ name: String) async {
        let button = "tell application \"System Events\" to tell (first process whose unix id is \(app.processIdentifier)) to click button \"Pick on screen…\" of window \"Window Presenter\""
        run("/usr/bin/osascript", ["-e", "tell application \"System Events\" to set frontmost of (first process whose unix id is \(app.processIdentifier)) to true", "-e", button]).waitUntilExit()
        await wait(1.5)
        check("the picker opens \(name)", pickerIsOpen())
    }
    let second = NSWindow(contentRect: .init(x: 300, y: 300, width: 640, height: 360), styleMask: [.titled], backing: .buffered, defer: false)
    second.title = "Blue window"
    second.isReleasedWhenClosed = false
    second.backgroundColor = .init(srgbRed: 0, green: 0, blue: 1, alpha: 1)

    await open("while sharing")
    press(53, [])
    await wait(1)
    check("Esc closes it", !pickerIsOpen())
    await sees("esc-in-the-picker-does-not-stop-sharing", "rbrbk", at: whole)
    press(53, []) // stop
    await wait(1)
    let stopped = await picture("stopped-again").map { i in String(whole.map { colour(i, $0.0, $0.1) }) }

    window.orderFrontRegardless() // another app may cover it
    await open("while not sharing")
    await point(at: window, click: false)
    let pointing = await picture("pointing").map { i in String(whole.map { colour(i, $0.0, $0.1) }) }
    check("pointing at a window does not show it yet", pointing == stopped, pointing ?? "no picture")
    press(53, [])
    await wait(1)
    await open("again after Esc")
    await point(at: window, click: true)
    await sees("a-click-on-the-window-shows-it", "rbrbk", at: whole)

    // Another desktop, if there is one: the shared window stays behind and goes on.
    press(124, .maskControl)
    await wait(2)
    let away = !window.isOnActiveSpace
    check("(went to another desktop: \(away))", true)
    NSApplication.shared.activate(ignoringOtherApps: true)
    second.makeKeyAndOrderFront(nil)
    await sees("shared-window-on-another-desktop", "rbrbk", at: whole)
    let before = await shot("far-1")
    await wait(0.5)
    let after = await shot("far-2")
    check("it is live from there", before != nil && before != after)
    if away {
        press(123, .maskControl)
        await wait(2)
    }
    await open("before changing desktops")
    if away {
        press(124, .maskControl)
        await wait(2)
        check("the picker stays open on the other desktop", pickerIsOpen() && second.isOnActiveSpace)
    }
    await point(at: second, click: true)
    check("a click closes it", !pickerIsOpen())
    await sees("picked-on-another-desktop", "bbbbk", at: whole)

    press(123, .maskControl)
    await wait(2)
    window.orderFrontRegardless()
    await open("on the first desktop")
    await point(at: window, click: false)
    await sees("the-audience-does-not-see-the-picker", "bbbbkkk", at: whole + [(0.02, 0.04), (0.98, 0.04)]) // its bar is at the top
    await point(at: window, click: true)
    await sees("picking-switches-back", "rbrbk", at: whole)
    second.close()
}

@MainActor func finish(_ app: NSRunningApplication) {
    app.terminate()
    print(failures == 0 ? "PASS" : "\(failures) FAILED")
    exit(failures == 0 ? 0 : 1)
}

@MainActor func steps() async {
    let whole = [(0.2, 0.5), (0.8, 0.5), (0.2, 0.9), (0.8, 0.9), (0.02, 0.5)] // the last one is the black edge beside the picture
    await wait(1)
    let app = await launch(["--practice", "--show", "Test window"])
    await wait(5)
    await sees("shown", "rbrbk", at: whole)
    if CommandLine.arguments.contains("picker") {
        await picking(app, whole)
        finish(app)
    }
    let front = "tell application \"System Events\" to set frontmost of (first process whose unix id is \(app.processIdentifier)) to true"
    run("/usr/bin/osascript", ["-e", front]).waitUntilExit()
    await wait(1)
    press(53, []) // Esc: stop
    await wait(1)
    let stopped = await picture("stopped").map { i in String(whole.map { colour(i, $0.0, $0.1) }) }
    let covered = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]).contains {
        $0["kCGWindowOwnerPID"] as? pid_t == app.processIdentifier && $0["kCGWindowLayer"] as? Int == Int(CGWindowLevelForKey(.screenSaverWindow))
    }
    check("Esc stops sharing", !covered && stopped != nil && stopped != "rbrbk", stopped ?? "no picture")
    press(18, []) // 1: choose the first window, which is the one shown before
    await wait(1.5)
    let chosen = await picture("chosen").map { i in String(whole.map { colour(i, $0.0, $0.1) }) }
    check("choosing a window does not show it yet", chosen == stopped, chosen ?? "no picture")
    press(36, []) // Return: Present now
    await wait(2.5)
    await sees("present-now-shows-it", "rbrbk", at: whole)

    if onGitHub { check("(macOS's picker is not checked on GitHub)", true) } else { await picking(app, whole) }
    await missionControl(true)
    await sees("mission-control", "rbrbk", at: whole)
    await missionControl(false)
    let before = await picture("live-1")?.representation(using: .png, properties: [:])
    await wait(1)
    let after = await picture("live-2")?.representation(using: .png, properties: [:])
    check("live again after Mission Control", before != nil && before != after)

    var second: NSWindow! = NSWindow(contentRect: .init(x: 300, y: 300, width: 640, height: 360), styleMask: [.titled], backing: .buffered, defer: false)
    second.title = "Second window"
    second.isReleasedWhenClosed = false
    second.backgroundColor = .init(srgbRed: 0, green: 0, blue: 1, alpha: 1)
    second.orderFrontRegardless()
    await wait(0.7)
    click(second)
    await wait(1)
    press(35) // Control-Option-P: show the front window
    await wait(2.5)
    await sees("shortcut-shows-the-front-window", "bbbbk", at: whole)
    second.title = "Presenter View"
    window.title = "Slide Show"
    await wait(4.5)
    await sees("a-slide-show-appears-by-itself", "rbrbk", at: whole)
    window.title = "Test window"
    await wait(2.5)
    click(second)
    await wait(1)
    press(35)
    await wait(2.5)
    await sees("the-presenter-view-asks-first", "rbrbk", at: whole)
    func answer(_ button: String) async {
        let question = "tell application \"System Events\" to tell (first process whose unix id is \(app.processIdentifier)) to click button \"\(button)\" of sheet 1 of window \"Window Presenter\""
        let click = run("/usr/bin/osascript", ["-e", question])
        click.waitUntilExit()
        check("the question has the button \(button)", click.terminationStatus == 0)
        await wait(2.5)
    }
    await answer("Cancel")
    await sees("cancel-keeps-the-notes-private", "rbrbk", at: whole)
    click(second)
    await wait(1)
    press(35)
    await wait(2.5)
    await answer("Show anyway")
    await sees("show-anyway-shows-the-presenter-view", "bbbbk", at: whole)
    await wait(2.5)
    await sees("and-it-stays", "bbbbk", at: whole)
    second.title = "Second window"
    second.close()
    second = nil
    await wait(4.5)
    await sees("front-window-closed", "kkkkk", at: whole)
    window.orderFrontRegardless()
    await wait(0.7)
    click(window)
    await wait(1)
    press(35)
    await wait(2.5)
    await sees("shortcut-shows-the-first-window-again", "rbrbk", at: whole)
    press(11) // Control-Option-B: black
    await wait(1)
    await sees("shortcut-black", "kkkkk", at: whole)
    press(11)
    await wait(1)

    press(1) // Control-Option-S: the whole screen
    await wait(2.5)
    let mac = NSScreen.screens[0].frame, p = projector()!.frame, zoom = min(p.width / mac.width, p.height / mac.height)
    func place(_ share: Double) -> (Double, Double) {
        let x = window.frame.minX + window.frame.width * share, y = mac.maxY - window.frame.midY
        return (0.5 + (x - mac.width / 2) * zoom / p.width, 0.5 + (y - mac.height / 2) * zoom / p.height)
    }
    await sees("shortcut-shows-the-whole-screen", "rb", at: [place(0.25), place(0.75)])
    press(35)
    await wait(2.5)
    await sees("and-one-window-again", "rbrbk", at: whole)

    press(2) // Control-Option-D: this desktop only
    await wait(3)
    let halves = [place(0.25), place(0.75)]
    await sees("shortcut-shows-this-desktop", "rb", at: halves)
    await missionControl(true)
    await sees("desktop-hides-mission-control", "rb", at: halves)
    await missionControl(false)
    press(124, .maskControl) // the desktop to the right, if there is one
    await wait(2.5)
    await sees("another-desktop-stays-hidden", "rb", at: halves)
    check("(went to another desktop: \(!window.isOnActiveSpace))", true)
    press(123, .maskControl)
    await wait(2.5)
    let still = await picture("desktop-1")?.representation(using: .png, properties: [:])
    await wait(1)
    let moving = await picture("desktop-2")?.representation(using: .png, properties: [:])
    check("the desktop is live again", still != nil && still != moving)
    press(35)
    await wait(2.5)
    await sees("one-window-after-a-desktop", "rbrbk", at: whole)

    window.setContentSize(.init(width: 900, height: 240))
    await wait(2)
    await sees("resized", "rbkk", at: [(0.02, 0.5), (0.98, 0.5), (0.2, 0.05), (0.8, 0.95)])
    window.setContentSize(.init(width: 640, height: 360))
    await wait(1.5)

    let home = window.frame.origin
    if let screen = projector() { window.setFrameOrigin(.init(x: screen.frame.minX + 40, y: screen.frame.minY + 40)) }
    await wait(1.5)
    await missionControl(true)
    await sees("source-on-the-projector", "rbrbk", at: whole)
    check("a covered window there goes on drawing", window.occlusionState.contains(.visible))
    await missionControl(false)
    window.setFrameOrigin(home)

    window.miniaturize(nil)
    await wait(5)
    await sees("minimized", "rbrbk", at: whole)
    window.deminiaturize(nil)
    await wait(1.5)
    NSApplication.shared.hide(nil)
    await wait(4)
    await sees("hidden-app", "rbrbk", at: whole)
    NSApplication.shared.unhide(nil)
    await wait(1.5)
    window.close()
    window = nil
    await wait(4.5)
    await sees("closed", "kkkkk", at: whole)
    app.terminate()
    await wait(3)
    check("practice projector is gone after quitting", projector() == nil)
    finish(app)
}

MainActor.assumeIsolated {
    NSApplication.shared.setActivationPolicy(.regular)
    window.title = "Test window"
    window.isReleasedWhenClosed = false
    let view = Halves()
    counter.font = .monospacedDigitSystemFont(ofSize: 60, weight: .bold)
    counter.textColor = .white
    counter.frame = .init(x: 20, y: 20, width: 200, height: 80)
    view.addSubview(counter)
    window.contentView = view
    window.orderFrontRegardless()
    var n = 0
    Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
        n += 1
        MainActor.assumeIsolated { counter.stringValue = "\(n)" }
    }
    Task { await steps() }
    NSApplication.shared.run()
}
