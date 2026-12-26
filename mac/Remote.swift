import AppKit

/// A picture that moves its window when it is dragged.
private final class Handle: NSView {
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
}

/// The small panel on the laptop while presenting: the audience's picture and the main buttons, above every other app.
@MainActor
final class Remote: NSPanel {
    let picture: NSView = Handle()
    private let onClose: () -> Void
    private let row: NSStackView
    private var placed = false
    private static let place = "small panel"

    init(buttons: [NSButton], onClose: @escaping () -> Void) {
        self.onClose = onClose
        for button in buttons { button.controlSize = .small }
        row = NSStackView(views: buttons)
        row.spacing = 6
        super.init(contentRect: .init(x: 0, y: 0, width: 264, height: 192), styleMask: [.titled, .nonactivatingPanel, .fullSizeContentView], backing: .buffered, defer: false)
        title = "Presenting"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        canHide = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        picture.wantsLayer = true
        picture.layer!.backgroundColor = NSColor.black.cgColor
        picture.layer!.contentsGravity = .resizeAspect
        picture.toolTip = "Drag to move"
        let hide = NSButton(image: NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Hide this panel")!, target: self, action: #selector(hidePanel))
        hide.isBordered = false
        hide.symbolConfiguration = .init(pointSize: 18, weight: .regular).applying(.init(paletteColors: [.white, .black.withAlphaComponent(0.65)]))
        hide.toolTip = "Hide this panel. Sharing goes on."
        for part in [picture, row, hide] {
            part.translatesAutoresizingMaskIntoConstraints = false
            contentView!.addSubview(part)
        }
        NSLayoutConstraint.activate([
            picture.topAnchor.constraint(equalTo: contentView!.topAnchor),
            picture.leadingAnchor.constraint(equalTo: contentView!.leadingAnchor),
            picture.trailingAnchor.constraint(equalTo: contentView!.trailingAnchor),
            picture.heightAnchor.constraint(equalTo: picture.widthAnchor, multiplier: 9.0 / 16),
            picture.widthAnchor.constraint(equalToConstant: 264),
            hide.topAnchor.constraint(equalTo: picture.topAnchor, constant: 6),
            hide.trailingAnchor.constraint(equalTo: picture.trailingAnchor, constant: -6),
            row.topAnchor.constraint(equalTo: picture.bottomAnchor, constant: 9),
            row.centerXAnchor.constraint(equalTo: contentView!.centerXAnchor),
            row.bottomAnchor.constraint(equalTo: contentView!.bottomAnchor, constant: -9),
        ])
    }

    @objc private func hidePanel() { onClose() }

    /// Where it was left, or bottom right of the laptop's screen the first time. Never on the projector.
    func appear(avoiding projector: CGDirectDisplayID?) {
        guard !isVisible else { return }
        layoutIfNeeded()
        if !placed { placed = setFrameUsingName(Self.place) }
        if let area = NSScreen.own?.visibleFrame, !placed || !NSScreen.screens.contains(where: { $0.displayID != projector && $0.visibleFrame.intersects(frame) }) {
            placed = true
            setFrameOrigin(.init(x: area.maxX - frame.width - 16, y: area.minY + 16))
        }
        setFrameAutosaveName(Self.place) // only now, or macOS would remember the corner where the panel was made
        orderFrontRegardless()
    }
}
