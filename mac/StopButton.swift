import AppKit

/// Always red. An ordinary button turns grey as soon as another app is in front, which is when it matters most.
@MainActor
final class StopButton: NSButton {
    private let room: CGSize

    init(_ title: String, size: CGFloat, target: AnyObject?, action: Selector) {
        room = CGSize(width: size * 2, height: size)
        super.init(frame: .zero)
        isBordered = false
        wantsLayer = true
        layer!.backgroundColor = NSColor.systemRed.cgColor
        attributedTitle = NSAttributedString(string: title, attributes: [.foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: size, weight: .semibold)])
        self.target = target
        self.action = action
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize {
        let text = attributedTitle.size()
        return NSSize(width: ceil(text.width) + room.width, height: ceil(text.height) + room.height)
    }

    override func layout() {
        super.layout()
        layer!.cornerRadius = bounds.height / 2
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
