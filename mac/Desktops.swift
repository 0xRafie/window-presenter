import AppKit
import ScreenCaptureKit

/// One desktop (Space) on the Mac's own screen, numbered as in Mission Control.
struct Desktop: Equatable {
    let id: UInt64
    let number: Int
    var name: String { "Desktop \(number)" }

    private static var screen: CFString? {
        NSScreen.own.flatMap { CGDisplayCreateUUIDFromDisplayID($0.displayID)?.takeRetainedValue() }.flatMap { CFUUIDCreateString(nil, $0) }
    }

    /// Full-screen apps have a Space too, but those are ordinary windows here.
    static var all: [Desktop] {
        guard let screens = CGSCopyManagedDisplaySpaces(CGSMainConnectionID()) as? [[String: Any]] else { return [] }
        let own = screens.first { $0["Display Identifier"] as? String == screen as String? } ?? screens.first
        let desktops = (own?["Spaces"] as? [[String: Any]] ?? []).filter { $0["type"] as? Int == 0 }
        return desktops.enumerated().compactMap { i, space in (space["ManagedSpaceID"] as? UInt64).map { Desktop(id: $0, number: i + 1) } }
    }

    static var current: UInt64? { screen.map { CGSManagedDisplayGetCurrentSpace(CGSMainConnectionID(), $0) } }

    func has(_ window: CGWindowID) -> Bool {
        (CGSCopySpacesForWindows(CGSMainConnectionID(), 7, [window] as CFArray) as? [UInt64])?.contains(id) == true
    }

    static var missionControlIsOpen: Bool {
        guard let height = NSScreen.own?.frame.height else { return false }
        return onScreen.contains {
            $0["kCGWindowOwnerName"] as? String == "Dock" && (18...19).contains($0["kCGWindowLayer"] as? Int ?? 0)
                && ($0["kCGWindowBounds"] as? [String: Double])?["Height"] ?? 0 >= height
        }
    }

    private static var onScreen: [[String: Any]] {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    }

    /// What the audience may see of this desktop: the wallpaper and the windows of other apps, but no notifications,
    /// no menu bar icons and no speaker notes. A window that is not listed here cannot reach the projector.
    static var shareable: Set<CGWindowID> {
        let own = ProcessInfo.processInfo.processIdentifier
        return Set(onScreen.filter {
            let owner = $0["kCGWindowOwnerName"] as? String ?? ""
            return $0["kCGWindowOwnerPID"] as? pid_t != own && !["Notification Center", "Control Center"].contains(owner)
                && ($0["kCGWindowName"] as? String)?.contains("Presenter View") != true
        }.compactMap { $0["kCGWindowNumber"] as? CGWindowID })
    }

    /// Draws the desktop from pictures of its windows, because macOS only hands out the desktop that is on screen.
    func draw(_ windows: [SCWindow], pictures: [CGWindowID: CGImage], width: CGFloat) -> CGImage? {
        guard let screen = NSScreen.own else { return nil }
        let size = screen.frame.size, zoom = width / size.width, area = CGDisplayBounds(screen.displayID)
        guard let canvas = CGContext(data: nil, width: Int(width), height: Int(size.height * zoom), bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        canvas.scaleBy(x: zoom, y: zoom)
        canvas.interpolationQuality = .high
        canvas.setFillColor(CGColor(srgbRed: 0.2, green: 0.3, blue: 0.42, alpha: 1))
        canvas.fill(CGRect(origin: .zero, size: size))
        if let image = Self.wallpaper(screen) {
            let fill = max(size.width / CGFloat(image.width), size.height / CGFloat(image.height))
            let w = CGFloat(image.width) * fill, h = CGFloat(image.height) * fill
            canvas.draw(image, in: CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h))
        }
        let order = (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []).compactMap { $0["kCGWindowNumber"] as? CGWindowID }
        for id in order.reversed() {
            guard let picture = pictures[id], let window = windows.first(where: { $0.windowID == id }), has(id) else { continue }
            let f = window.frame
            canvas.draw(picture, in: CGRect(x: f.minX - area.minX, y: size.height - (f.minY - area.minY) - f.height, width: f.width, height: f.height))
        }
        return canvas.makeImage()
    }

    private static var cached: (URL, CGImage)?

    private static func wallpaper(_ screen: NSScreen) -> CGImage? {
        guard let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return nil }
        if let cached, cached.0 == url { return cached.1 }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 1920] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        cached = (url, image)
        return image
    }
}
