import AppKit

/// The green frame on the Mac around the thing that is shared, as in Zoom. The audience never sees it.
@MainActor
final class Outline: NSWindow {
    init() {
        super.init(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        title = "Shared"
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        animationBehavior = .none
        collectionBehavior = [.transient, .canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let view = NSView()
        view.wantsLayer = true
        view.layer!.borderColor = NSColor.systemGreen.cgColor
        view.layer!.borderWidth = 4
        contentView = view
    }

    /// Right in front of the shared window, so that windows covering it cover the frame too.
    func surround(_ id: CGWindowID, projector: CGDirectDisplayID?) {
        guard let window = (CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]])?.first,
              window["kCGWindowIsOnscreen"] as? Bool == true,
              let bounds = (window["kCGWindowBounds"] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) }),
              !(projector.map { CGDisplayBounds($0).intersects(bounds) } ?? false) else { return orderOut(nil) }
        level = .normal
        contentView!.layer!.cornerRadius = 14
        place(.init(x: bounds.minX - 4, y: NSScreen.screens[0].frame.maxY - bounds.maxY - 4, width: bounds.width + 8, height: bounds.height + 8))
        order(.above, relativeTo: Int(id))
    }

    func surround(screen id: CGDirectDisplayID?) {
        guard let screen = NSScreen.screens.first(where: { $0.displayID == id }) else { return orderOut(nil) }
        level = .statusBar
        contentView!.layer!.cornerRadius = 0
        place(screen.frame)
        orderFrontRegardless()
    }

    private func place(_ frame: NSRect) { if frame != self.frame { setFrame(frame, display: true) } }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
