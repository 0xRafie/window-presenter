import AppKit

extension NSScreen {
    var displayID: CGDirectDisplayID { deviceDescription[.init("NSScreenNumber")] as! CGDirectDisplayID }

    /// The laptop's own screen, or the main one on a desktop Mac.
    static var own: NSScreen? { screens.first { CGDisplayIsBuiltin($0.displayID) != 0 } ?? screens.first }

    static var external: [NSScreen] { screens.filter { $0 != own } }
}

/// A screen that exists only in software, for practising without a projector. It disappears with this object.
@MainActor
final class PracticeScreen {
    private let display: CGVirtualDisplay
    var displayID: CGDirectDisplayID { display.displayID }

    init?() {
        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.queue = .main
        descriptor.name = "Practice projector"
        descriptor.maxPixelsWide = 1920
        descriptor.maxPixelsHigh = 1080
        descriptor.sizeInMillimeters = CGSize(width: 530, height: 300)
        descriptor.vendorID = 0x5750
        descriptor.productID = 1
        descriptor.serialNum = UInt32(ProcessInfo.processInfo.processIdentifier)
        let settings = CGVirtualDisplaySettings()
        settings.modes = [CGVirtualDisplayMode(width: 1920, height: 1080, refreshRate: 60)]
        guard let display = CGVirtualDisplay(descriptor: descriptor), display.apply(settings) else { return nil }
        self.display = display
    }
}

/// The picture on the projector. Mission Control leaves it alone and nothing on that screen can cover it.
@MainActor
final class AudienceWindow: NSWindow {
    let picture = CALayer()
    var flipped = false {
        didSet { picture.setAffineTransform(.init(scaleX: flipped ? -1 : 1, y: 1)) }
    }

    init() {
        super.init(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        title = "Audience"
        canHide = false // Command-H must not uncover the projector
        backgroundColor = .black
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        level = .screenSaver
        // Not visible to the eye, but it makes macOS count the windows below as visible. Browsers stop drawing a window
        // that is covered, and a slide show on the projector (Canva, Google Slides) would stand still for the audience.
        alphaValue = 0.999
        collectionBehavior = [.stationary, .canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .none
        let view = NSView()
        view.wantsLayer = true
        picture.contentsGravity = .resizeAspect
        picture.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        view.layer!.addSublayer(picture)
        contentView = view
        picture.frame = view.bounds
    }

    func cover(_ screen: NSScreen) {
        setFrame(screen.frame, display: true)
        picture.contentsScale = screen.backingScaleFactor
        orderFrontRegardless()
        CGSAddWindowsToSpaces(CGSMainConnectionID(), [windowNumber] as CFArray, [space] as CFArray)
    }

    /// macOS's picker opens on every screen and hides all windows above level 8, except those in a Space of their own.
    private let space: UInt64 = {
        let connection = CGSMainConnectionID(), space = CGSSpaceCreate(connection, 1, nil)
        CGSSpaceSetAbsoluteLevel(connection, space, 100) // above the picker, below the lock screen
        CGSShowSpaces(connection, [space] as CFArray)
        return space
    }()

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
