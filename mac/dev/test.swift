// Opens a red/blue test window, shows it with Window Presenter on a practice projector and checks what the audience sees.
// Run it with dev/test.sh. It takes about two minutes, presses a few shortcuts, opens Mission Control and switches desktops.
import AppKit

let presenter = CommandLine.arguments[1], pictures = CommandLine.arguments[2]
var window: NSWindow! = NSWindow(contentRect: .init(x: 80, y: 120, width: 640, height: 360), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
let counter = NSTextField(labelWithString: "0")
var failures = 0

final class Halves: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1).setFill()
        bounds.fill()
        NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1).setFill()
        NSRect(x: bounds.midX, y: 0, width: bounds.width / 2, height: bounds.height).fill()
    }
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

@MainActor func steps() async {
    let whole = [(0.2, 0.5), (0.8, 0.5), (0.2, 0.9), (0.8, 0.9), (0.02, 0.5)] // the last one is the black edge beside the picture
    await wait(1)
    let app = run(presenter, ["--practice", "--show", "Test window"])
    await wait(5)
    await sees("shown", "rbrbk", at: whole)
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

    press(53, []) // stop again, now pick the test window by pointing at it
    window.orderFrontRegardless() // another app may cover it
    await wait(1)
    let point = "tell application \"System Events\" to tell (first process whose unix id is \(app.processIdentifier)) to click button \"Pick on screen…\" of window \"Window Presenter\""
    let middle = CGPoint(x: window.frame.midX, y: NSScreen.screens[0].frame.maxY - window.frame.midY)
    func mouse(_ type: CGEventType) { CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: middle, mouseButton: .left)!.post(tap: .cghidEventTap) }
    run("/usr/bin/osascript", ["-e", point]).waitUntilExit()
    await wait(1.5)
    mouse(.mouseMoved)
    await wait(1)
    let pointing = await picture("pointing").map { i in String(whole.map { colour(i, $0.0, $0.1) }) }
    check("pointing at a window does not show it yet", pointing == stopped, pointing ?? "no picture")
    press(53, [])
    await wait(1)
    run("/usr/bin/osascript", ["-e", point]).waitUntilExit() // works only when Esc brought the app's window back
    await wait(1.5)
    mouse(.leftMouseDown)
    mouse(.leftMouseUp)
    await wait(2.5)
    await sees("a-click-on-the-window-shows-it", "rbrbk", at: whole)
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
    await sees("shortcut-never-shows-the-presenter-view", "rbrbk", at: whole)
    second.title = "Second window"
    press(35)
    await wait(2.5)
    await sees("shortcut-shows-the-front-window-again", "bbbbk", at: whole)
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
    app.waitUntilExit()
    await wait(2)
    check("practice projector is gone after quitting", projector() == nil)
    print(failures == 0 ? "PASS" : "\(failures) FAILED")
    exit(failures == 0 ? 0 : 1)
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
