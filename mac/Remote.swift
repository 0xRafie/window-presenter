import AppKit

/// The small panel on the laptop while presenting: the audience's picture and the main buttons, above every other app.
@MainActor
final class Remote: NSPanel {
    let picture = NSView()
    private let row: NSStackView
    private var placed = false

    init(buttons: [NSButton]) {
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
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        picture.wantsLayer = true
        picture.layer!.backgroundColor = NSColor.black.cgColor
        picture.layer!.contentsGravity = .resizeAspect
        for part in [picture, row] {
            part.translatesAutoresizingMaskIntoConstraints = false
            contentView!.addSubview(part)
        }
        NSLayoutConstraint.activate([
            picture.topAnchor.constraint(equalTo: contentView!.topAnchor),
            picture.leadingAnchor.constraint(equalTo: contentView!.leadingAnchor),
            picture.trailingAnchor.constraint(equalTo: contentView!.trailingAnchor),
            picture.heightAnchor.constraint(equalTo: picture.widthAnchor, multiplier: 9.0 / 16),
            picture.widthAnchor.constraint(equalToConstant: 264),
            row.topAnchor.constraint(equalTo: picture.bottomAnchor, constant: 9),
            row.centerXAnchor.constraint(equalTo: contentView!.centerXAnchor),
            row.bottomAnchor.constraint(equalTo: contentView!.bottomAnchor, constant: -9),
        ])
    }

    /// Bottom right of the laptop's screen, unless it was moved.
    func appear() {
        guard !isVisible else { return }
        let own = NSScreen.screens.first { !NSScreen.external.contains($0) }
        if let area = own?.visibleFrame, !placed || !area.intersects(frame) {
            layoutIfNeeded()
            placed = true
            setFrameOrigin(.init(x: area.maxX - frame.width - 16, y: area.minY + 16))
        }
        orderFrontRegardless()
    }
}
